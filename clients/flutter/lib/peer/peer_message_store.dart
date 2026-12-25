import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show Database, ConflictAlgorithm, DatabaseExecutor;

import '../engine/engine_service.dart' show FileAlbum;
import '../profile/peer_invite.dart';
import '../profile/preview_profile.dart';
import 'history_cipher.dart';
import 'native_peer_api.dart';
import 'peer_history_database.dart';

typedef PeerMessage = ({
  int sequence,
  String id,
  String text,
  bool outgoing,
  bool delivered,
  bool read,
  bool edited,
  PeerReply? reply,
  List<PeerReaction> reactions,
  PeerFile? file,
  bool notice,
  bool oneTime,
  DateTime time,
});

/// waiting: not received by the peer yet; offered: the user has not accepted;
/// ready: complete on this device; ended: cancelled, declined or damaged;
/// removed: deleted from this device to free space, the message stays.
enum FileState { waiting, offered, receiving, ready, ended, removed, viewed }

/// A file message. [meta] is the engine's metadata with the key. [label] is
/// the caption, or the emoji of a sticker.
typedef PeerFile = ({
  String meta,
  String name,
  String label,
  int size,
  bool oneTime,
  FileAlbum? album,
  FileState state,
});

/// The message an answer quotes, as its author saw it.
typedef PeerReply = ({String id, String text});
typedef PeerReaction = ({String emoji, bool mine});

/// An action to repeat until the peer applies it.
typedef PeerControl = ({
  String id,
  String kind,
  String messageId,
  bool outgoing,
  int tries,
});

/// A conversation in the list; [last] is its newest message.
typedef PeerThread = ({
  String peer,
  DateTime time,
  int unread,
  PeerMessage? last,
});
typedef PeerPage = ({List<PeerMessage> messages, bool hasMore});

class PeerMessageStore {
  PeerMessageStore._(
    this._history,
    this._cipher,
    this._owner,
    this._hasMessages,
    Map<String, ({String peer, Uint8List sealed})> index,
  ) {
    for (final MapEntry(key: id, value: entry) in index.entries) {
      _peers[id] = entry.peer;
      _index[entry.peer] = (id: id, sealed: entry.sealed);
    }
  }

  static const _pageSize = 40;

  /// `is_read` of a one-time message shown sealed in an open conversation.
  static const _seen = 2;
  static const _maxText = 16000;
  static final _random = Random.secure();
  static const _maxReactions = 8;
  // This client uses 32 hex digits, the Kotlin client UUIDs.
  static final _messageId = RegExp(r'^[A-Za-z0-9_:-]{1,64}$');
  final PeerHistoryDatabase _history;
  final HistoryCipher _cipher;
  String? _owner;
  bool _hasMessages;

  /// For a backup, which copies the rows.
  Database get database => _history.database;

  /// Whether the file that [meta] describes is to be seen once.
  static bool isOneTimeFile(String meta) => _fileInfo(meta).oneTime;

  /// The rows name peers by random IDs; who they are is sealed.
  final _peers = <String, String>{};
  final _index = <String, ({String id, Uint8List sealed})>{};
  final _adding = <String, Future<void>>{};

  /// The ID of a peer in the database; one that matches nothing if it has none.
  String _id(String peer) => _index[peer]?.id ?? '';

  Future<String> _idFor(DatabaseExecutor db, String peer) async {
    if (_index[peer] == null) {
      await (_adding[peer] ??= _add(peer).whenComplete(() {
        // Not returned: it would wait for itself.
        unawaited(_adding.remove(peer));
      }));
    }
    final entry = _index[peer]!;
    // Each time: the first transaction with it may have been undone.
    await db.insert('peer_index', {
      'id': entry.id,
      'sealed': entry.sealed,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    return entry.id;
  }

  Future<void> _add(String peer) async {
    final id = newId();
    final sealed = await _cipher.seal(
      peerIndexScope(id),
      peer,
      create: !_hasMessages,
    );
    _peers[id] = peer;
    _index[peer] = (id: id, sealed: sealed);
  }

  static Future<PeerMessageStore> open(
    PreviewProfile profile, {
    @visibleForTesting HistoryCipher cipher = const HistoryCipher(),
  }) async {
    final history = await PeerHistoryDatabase.open(profile, cipher: cipher);
    try {
      final db = history.database;
      final rows = await db.query('profile_owner', limit: 1);
      final owner = switch (rows.firstOrNull?['sealed']) {
        final Uint8List sealed => await cipher.open(profileOwnerScope, sealed),
        _ => null,
      };
      final hasMessages = (await db.query(
        'peer_message',
        columns: ['sequence'],
        limit: 1,
      )).isNotEmpty;
      if (owner != null && !isPeerFingerprint(owner) ||
          hasMessages && owner == null) {
        throw const PeerFailure('history');
      }
      final index = <String, ({String peer, Uint8List sealed})>{};
      for (final row in await db.query('peer_index')) {
        final id = row['id'] as String;
        final sealed = row['sealed'] as Uint8List;
        final peer = await cipher.open(peerIndexScope(id), sealed);
        index[id] = (peer: peer, sealed: sealed);
      }
      return PeerMessageStore._(history, cipher, owner, hasMessages, index);
    } catch (_) {
      await history.close();
      rethrow;
    }
  }

  Future<void> bindIdentity(String fingerprint) async {
    if (_owner == fingerprint) return;
    if (_owner != null || !isPeerFingerprint(fingerprint)) {
      throw const PeerFailure('historyIdentity');
    }
    await _history.database.insert('profile_owner', {
      'singleton': 1,
      'sealed': await _cipher.seal(
        profileOwnerScope,
        fingerprint,
        create: !_hasMessages,
      ),
    });
    _owner = fingerprint;
  }

  Future<PeerPage> page(String peer, {int? before}) async {
    final rows = await _history.database.query(
      'peer_message',
      where: before == null
          ? 'peer = ? AND (deleted = 0 OR one_time = 1)'
          : 'peer = ? AND (deleted = 0 OR one_time = 1) AND sequence < ?',
      whereArgs: [_id(peer), ?before],
      orderBy: 'sequence DESC',
      limit: _pageSize + 1,
    );
    return (
      messages: [for (final row in rows.take(_pageSize)) await _decode(row)],
      hasMore: rows.length > _pageSize,
    );
  }

  static String newId() => List.generate(
    16,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  Future<PeerMessage> enqueue(
    String peer,
    String text, {
    PeerReply? reply,
    bool oneTime = false,
  }) => _insert(
    _history.database,
    peer,
    newId(),
    text,
    outgoing: true,
    reply: reply,
    oneTime: oneTime,
  );

  /// Records something that happened in the conversation. A notice stays on
  /// this device and is never unread.
  Future<void> addNotice(String peer, String text, {required bool outgoing}) =>
      _insert(
        _history.database,
        peer,
        newId(),
        text,
        outgoing: outgoing,
        notice: true,
      );

  /// Queues a prepared file. The message text is its label or its name.
  Future<PeerMessage> enqueueFile(String peer, String id, String meta) =>
      _insert(
        _history.database,
        peer,
        id,
        _fileInfo(meta).text,
        outgoing: true,
        file: (meta, FileState.waiting),
      );

  /// Records a file the peer offers and returns it, or the known message if
  /// the same file was offered before. Null means that the ID is taken by
  /// something else.
  Future<({PeerMessage? message, bool fresh})> receiveFile(
    String peer,
    String id,
    String meta,
    FileState state,
  ) => _history.database.transaction((db) async {
    final row = await _find(db, peer, id, outgoing: false);
    if (row == null) {
      return (
        message: await _insert(
          db,
          peer,
          id,
          _fileInfo(meta).text,
          outgoing: false,
          file: (meta, state),
        ),
        fresh: true,
      );
    }
    if (row['deleted'] == 1) return (message: null, fresh: false);
    final known = await _decode(row);
    return (message: known.file?.meta == meta ? known : null, fresh: false);
  });

  /// Files complete on this device, of every peer, oldest first.
  Future<List<({String peer, PeerMessage message})>> readyFiles() async {
    final peers = {for (final e in _index.entries) e.value.id: e.key};
    return [
      for (final row in await _history.database.query(
        'peer_message',
        where: "deleted = 0 AND file_state = 'ready'",
        orderBy: 'sequence',
      ))
        if (peers[row['peer']] case final peer?)
          (peer: peer, message: await _decode(row)),
    ];
  }

  /// Moves a file to [state] if it is in one of [from].
  Future<bool> setFileState(
    String peer,
    String id,
    FileState state, {
    required bool outgoing,
    required List<FileState> from,
  }) async =>
      await _history.database.update(
        'peer_message',
        {'file_state': state.name, if (outgoing) 'delivered': 1},
        where:
            'peer = ? AND outgoing = ? AND message_id = ? AND deleted = 0 '
            'AND file_state IN (${from.map((s) => "'${s.name}'").join(', ')})',
        whereArgs: [_id(peer), outgoing ? 1 : 0, id],
      ) !=
      0;

  /// Starts the view-once window on first open and removes the text once due.
  Future<DateTime?> openOneTimeText(String peer, String id) =>
      _history.database.transaction((db) async {
        final rows = await db.query(
          'peer_message',
          columns: [
            'one_time',
            'sealed_expiry',
            'deleted',
            'file_state',
            'sealed_file',
            'is_read',
          ],
          where: 'peer = ? AND message_id = ? AND outgoing = 0',
          whereArgs: [_id(peer), id],
          limit: 1,
        );
        if (rows.isEmpty ||
            rows.first['one_time'] != 1 ||
            rows.first['deleted'] == 1 ||
            rows.first['file_state'] != null ||
            rows.first['sealed_file'] != null) {
          return null;
        }
        final now = DateTime.now();
        final storedExpiry = await _expiryMilliseconds(peer, id, rows.first);
        final expiry =
            storedExpiry ??
            now.add(const Duration(seconds: 10)).millisecondsSinceEpoch;
        if (rows.first['sealed_expiry'] is! Uint8List) {
          await db.update(
            'peer_message',
            {
              'expires_at_ms': 0,
              'sealed_expiry': await _cipher.seal(
                peerMessageExpiryScope(peer, id),
                expiry.toString(),
                create: false,
              ),
            },
            where:
                'peer = ? AND message_id = ? AND outgoing = 0 '
                'AND sealed_expiry IS NULL AND deleted = 0',
            whereArgs: [_id(peer), id],
          );
        }
        if (now.millisecondsSinceEpoch >= expiry) {
          final row = await _find(db, peer, id, outgoing: false);
          if (row != null) {
            await _eraseRow(db, peer, id, row, outgoing: false, keepRead: true);
            await _queue(db, peer, 'expire', id, outgoing: false);
          }
          return null;
        }
        if (rows.first['is_read'] != 1) {
          await _queue(db, peer, 'read', id, outgoing: false);
          await db.update(
            'peer_message',
            {'is_read': 1},
            where: 'peer = ? AND message_id = ? AND outgoing = 0',
            whereArgs: [_id(peer), id],
          );
        }
        return DateTime.fromMillisecondsSinceEpoch(expiry);
      });

  Future<DateTime?> oneTimeTextDeadline(String peer, String id) async {
    final rows = await _history.database.query(
      'peer_message',
      columns: [
        'one_time',
        'sealed_expiry',
        'deleted',
        'file_state',
        'sealed_file',
      ],
      where: 'peer = ? AND message_id = ? AND outgoing = 0',
      whereArgs: [_id(peer), id],
      limit: 1,
    );
    if (rows.isEmpty ||
        rows.first['one_time'] != 1 ||
        rows.first['deleted'] == 1 ||
        rows.first['file_state'] != null ||
        rows.first['sealed_file'] != null) {
      return null;
    }
    final deadline = await _expiryMilliseconds(peer, id, rows.first);
    return deadline == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(deadline);
  }

  Future<List<({String peer, String id})>> unopenedTexts() async {
    final peers = {for (final e in _index.entries) e.value.id: e.key};
    final result = <({String peer, String id})>[];
    for (final row in await _oneTimeTextRows()) {
      if (peers[row['peer']] case final peer?) {
        final id = row['message_id'] as String;
        if (await _expiryMilliseconds(peer, id, row) == null) {
          result.add((peer: peer, id: id));
        }
      }
    }
    return result;
  }

  Future<List<({String peer, String id, DateTime expiresAt})>>
  expiringTexts() async {
    final peers = {for (final e in _index.entries) e.value.id: e.key};
    final result = <({String peer, String id, DateTime expiresAt})>[];
    for (final row in await _oneTimeTextRows()) {
      if (peers[row['peer']] case final peer?) {
        final id = row['message_id'] as String;
        final expiry = await _expiryMilliseconds(peer, id, row);
        if (expiry != null) {
          result.add((
            peer: peer,
            id: id,
            expiresAt: DateTime.fromMillisecondsSinceEpoch(expiry),
          ));
        }
      }
    }
    return result;
  }

  Future<List<Map<String, Object?>>> _oneTimeTextRows() =>
      _history.database.query(
        'peer_message',
        columns: ['peer', 'message_id', 'sealed_expiry'],
        where:
            'outgoing = 0 AND one_time = 1 AND file_state IS NULL '
            'AND sealed_file IS NULL AND deleted = 0',
      );

  Future<int?> _expiryMilliseconds(
    String peer,
    String id,
    Map<String, Object?> row,
  ) async {
    final sealed = row['sealed_expiry'];
    if (sealed is Uint8List) {
      return int.parse(
        await _cipher.open(peerMessageExpiryScope(peer, id), sealed),
      );
    }
    return null;
  }

  Future<bool> expireOneTimeText(
    String peer,
    String id,
    DateTime deadline,
  ) async {
    if (DateTime.now().isBefore(deadline)) return false;
    return _history.database.transaction((db) async {
      final row = await _find(db, peer, id, outgoing: false);
      if (row == null ||
          row['deleted'] == 1 ||
          row['one_time'] != 1 ||
          row['file_state'] != null ||
          row['sealed_file'] != null) {
        return false;
      }
      await db.update(
        'peer_message',
        {'is_read': 1},
        where: 'sequence = ?',
        whereArgs: [row['sequence']],
      );
      await _eraseRow(db, peer, id, row, outgoing: false, keepRead: true);
      await _queue(db, peer, 'expire', id, outgoing: false);
      return true;
    });
  }

  Future<bool> expirePeerText(String peer, String id) =>
      _history.database.transaction((db) async {
        final row = await _find(db, peer, id, outgoing: true);
        if (row == null ||
            row['one_time'] != 1 ||
            row['file_state'] != null ||
            row['sealed_file'] != null ||
            row['deleted'] == 1) {
          return false;
        }
        await db.update(
          'peer_message',
          {'is_read': 1},
          where: 'sequence = ?',
          whereArgs: [row['sequence']],
        );
        await _eraseRow(db, peer, id, row, outgoing: true);
        return true;
      });

  Future<void> queueViewedMedia(String peer, String id) =>
      _history.database.transaction((db) async {
        await _queue(db, peer, 'expire', id, outgoing: false);
      });

  Future<bool> peerViewedMedia(String peer, String id) async {
    final row = await message(peer, id, outgoing: true);
    if (row?.file?.oneTime != true) return false;
    return _history.database.transaction((db) async {
      final changed = await db.update(
        'peer_message',
        {'file_state': FileState.viewed.name, 'is_read': 1},
        where:
            'peer = ? AND outgoing = 1 AND message_id = ? AND deleted = 0 '
            'AND file_state IN (\'ready\', \'waiting\')',
        whereArgs: [_id(peer), id],
      );
      return changed != 0;
    });
  }

  /// Consumes a one-time attachment before opening it. Only one caller can
  /// change a complete attachment from ready to viewed.
  Future<bool> consumeOneTime(String peer, String id) async {
    final row = await message(peer, id, outgoing: false);
    if (row?.file?.oneTime != true) return false;
    return await _history.database.update(
          'peer_message',
          {'file_state': FileState.viewed.name},
          where:
              'peer = ? AND outgoing = 0 AND message_id = ? AND deleted = 0 '
              "AND file_state = 'ready' AND sealed_file IS NOT NULL",
          whereArgs: [_id(peer), id],
        ) !=
        0;
  }

  Future<bool> isViewed(String peer, String id) async =>
      (await message(peer, id, outgoing: false))?.file?.state ==
      FileState.viewed;

  Future<bool> isOneTime(String peer, String id) async =>
      (await message(peer, id, outgoing: false))?.file?.oneTime == true;

  /// Files consumed just before their viewer was closed, for crash cleanup.
  Future<List<({String peer, PeerMessage message})>> viewedFiles() async {
    final peers = {for (final e in _index.entries) e.value.id: e.key};
    return [
      for (final row in await _history.database.query(
        'peer_message',
        where: "deleted = 0 AND file_state = 'viewed'",
      ))
        if (peers[row['peer']] case final peer?)
          (peer: peer, message: await _decode(row)),
    ];
  }

  /// Outgoing files the peer has not received, oldest first. Most only wait
  /// to be accepted; one must not hold up the others.
  Future<List<PeerMessage>> pendingFiles(String peer, {int limit = 64}) async =>
      [
        for (final row in await _history.database.query(
          'peer_message',
          where:
              'peer = ? AND outgoing = 1 AND delivered = 0 AND deleted = 0 '
              'AND file_state IS NOT NULL',
          whereArgs: [_id(peer)],
          orderBy: 'sequence',
          limit: limit,
        ))
          await _decode(row),
      ];

  /// Accepted files of the peer that are not complete.
  Future<List<PeerMessage>> receivingFiles(String peer) async => [
    for (final row in await _history.database.query(
      'peer_message',
      where: "peer = ? AND outgoing = 0 AND deleted = 0 AND file_state = 'receiving'",
      whereArgs: [_id(peer)],
      orderBy: 'sequence',
    ))
      await _decode(row),
  ];

  /// Every file of a conversation, for removal from the store.
  Future<List<PeerMessage>> files(String peer) async => [
    for (final row in await _history.database.query(
      'peer_message',
      where: 'peer = ? AND deleted = 0 AND sealed_file IS NOT NULL',
      whereArgs: [_id(peer)],
    ))
      await _decode(row),
  ];

  static ({
    String name,
    String label,
    String text,
    int size,
    bool oneTime,
    FileAlbum? album,
  })
  _fileInfo(String meta) {
    final value = jsonDecode(meta) as Map;
    final name = value['file_name'] as String? ?? 'file';
    final label = [
      value['caption'],
      value['emoji'],
    ].whereType<String>().where((text) => text.trim().isNotEmpty).firstOrNull;
    return (
      name: name,
      label: label ?? '',
      text: label ?? name,
      size: (value['file_size'] as num).toInt(),
      oneTime: value['view_once'] == true,
      album: switch (value['album_id']) {
        final String id when id.isNotEmpty => (
          id: id,
          index: (value['album_index'] as num).toInt(),
          count: (value['album_count'] as num).toInt(),
        ),
        _ => null,
      },
    );
  }

  // A repeated ID is acknowledged only when the committed body matches. A
  // message deleted or edited since then was already received once.
  Future<PeerMessage?> receive(
    String peer,
    String id,
    String text, {
    PeerReply? reply,
    bool oneTime = false,
  }) {
    return _history.database.transaction((db) async {
      final row = await _find(db, peer, id, outgoing: false);
      if (row != null) {
        if (row['deleted'] == 0 &&
            row['edited'] == 0 &&
            ((await _decode(row)).text != text ||
                row['one_time'] != (oneTime ? 1 : 0))) {
          throw const PeerFailure('conflictingMessage');
        }
        return null;
      }
      return _insert(
        db,
        peer,
        id,
        text,
        outgoing: false,
        reply: reply,
        oneTime: oneTime,
      );
    });
  }

  Future<Map<String, Object?>?> _find(
    DatabaseExecutor db,
    String peer,
    String id, {
    required bool outgoing,
  }) async => (await db.query(
    'peer_message',
    where: 'peer = ? AND outgoing = ? AND message_id = ?',
    whereArgs: [_id(peer), outgoing ? 1 : 0, id],
  )).firstOrNull;

  /// The peer read this device's message.
  Future<bool> markRead(String peer, String id) async =>
      // Seeing the offer of a file is not receiving it.
      await _history.database.rawUpdate(
        'UPDATE peer_message SET is_read = 1, delivered = '
        "CASE file_state WHEN 'waiting' THEN delivered ELSE 1 END "
        'WHERE peer = ? AND outgoing = 1 AND is_read = 0 AND message_id = ? '
        'AND one_time = 0',
        [_id(peer), id],
      ) !=
      0;

  /// Erases a one-time text once its author receives the opening receipt.
  Future<bool> peerReadOneTimeText(String peer, String id) =>
      _history.database.transaction((db) async {
        final row = await _find(db, peer, id, outgoing: true);
        if (row == null ||
            row['deleted'] == 1 ||
            row['one_time'] != 1 ||
            row['file_state'] != null ||
            row['sealed_file'] != null) {
          return false;
        }
        await db.update(
          'peer_message',
          {'is_read': 1},
          where: 'sequence = ?',
          whereArgs: [row['sequence']],
        );
        await _eraseRow(db, peer, id, row, outgoing: true);
        return true;
      });

  /// Marks the peer's messages read and queues a receipt for each. One-time
  /// messages are only marked seen: they no longer count as unread, but are
  /// read, with a receipt, when they are opened.
  Future<bool> readAll(String peer) =>
      _history.database.transaction((db) async {
        final rows = await db.query(
          'peer_message',
          columns: ['message_id'],
          where:
              'peer = ? AND outgoing = 0 AND is_read = 0 AND deleted = 0 '
              'AND one_time = 0',
          whereArgs: [_id(peer)],
        );
        for (final row in rows) {
          await _queue(
            db,
            peer,
            'read',
            row['message_id'] as String,
            outgoing: false,
          );
        }
        final marked = await db.rawUpdate(
          'UPDATE peer_message '
          'SET is_read = CASE one_time WHEN 1 THEN $_seen ELSE 1 END '
          'WHERE peer = ? AND outgoing = 0 AND is_read = 0',
          [_id(peer)],
        );
        return marked != 0;
      });

  /// Replaces the text of a message. [outgoing] names its author, so a peer
  /// can change only its own messages.
  Future<bool> edit(
    String peer,
    String id,
    String text, {
    required bool outgoing,
  }) => _history.database.transaction((db) async {
    _checkText(text);
    final row = await _find(db, peer, id, outgoing: outgoing);
    if (row == null || row['deleted'] == 1 || row['sealed_file'] != null) {
      return false;
    }
    // An undelivered message is still sent under its ID with its first text.
    if (outgoing && row['delivered'] == 0) return false;
    final cipher = await _cipher.seal(
      _scope(peer, id, outgoing),
      text,
      create: false,
    );
    await db.update(
      'peer_message',
      {'encrypted_body': cipher, 'edited': 1},
      where: 'sequence = ?',
      whereArgs: [row['sequence']],
    );
    if (outgoing) await _queue(db, peer, 'edit', id, outgoing: true);
    return true;
  });

  /// Erases a message and keeps its ID, so a repeated copy does not return.
  /// With [forPeer] the peer is asked to erase its copy too.
  Future<bool> delete(
    String peer,
    String id, {
    required bool outgoing,
    bool forPeer = false,
  }) => _history.database.transaction((db) async {
    final row = await _find(db, peer, id, outgoing: outgoing);
    if (row == null || row['deleted'] == 1) return false;
    await _eraseRow(db, peer, id, row, outgoing: outgoing, forPeer: forPeer);
    return true;
  });

  Future<void> _eraseRow(
    DatabaseExecutor db,
    String peer,
    String id,
    Map<String, Object?> row, {
    required bool outgoing,
    bool forPeer = false,
    bool keepRead = false,
  }) async {
    _opened.remove(row['sequence']);
    await db.update(
      'peer_message',
      {
        'encrypted_body': Uint8List(0),
        'sealed_reply': null,
        'sealed_reactions': null,
        'sealed_file': null,
        'file_state': null,
        'deleted': 1,
        if (outgoing) 'delivered': 1,
      },
      where: 'sequence = ?',
      whereArgs: [row['sequence']],
    );
    await db.delete(
      'peer_control',
      where: keepRead
          ? "peer = ? AND message_id = ? AND outgoing = ? AND kind != 'read'"
          : 'peer = ? AND message_id = ? AND outgoing = ?',
      whereArgs: [_id(peer), id, outgoing ? 1 : 0],
    );
    if (forPeer && outgoing) {
      await _queue(db, peer, 'delete', id, outgoing: true);
    }
  }

  /// Takes a reaction back: one of this device, which the peer is told, or
  /// one of the peer.
  Future<bool> unreact(
    String peer,
    String id,
    String emoji, {
    required bool mine,
    bool? outgoing,
  }) => _history.database.transaction((db) async {
    for (final side in outgoing == null ? [true, false] : [outgoing]) {
      final row = await _find(db, peer, id, outgoing: side);
      if (row == null || row['deleted'] == 1) continue;
      final message = await _decode(row);
      if (message.oneTime || message.file?.oneTime == true) return false;
      final reaction = (emoji: emoji, mine: mine);
      if (!message.reactions.contains(reaction)) return false;
      await _sealReactions(db, peer, id, side, row, [
        for (final r in message.reactions)
          if (r != reaction) r,
      ]);
      if (mine) {
        // A reaction the peer was not sent yet need not be taken back.
        final waiting = await _dropControl(db, peer, 'reaction', id, emoji);
        if (!waiting) {
          await _queue(db, peer, 'unreact', id, outgoing: side, suffix: emoji);
        }
      }
      return true;
    }
    return false;
  });

  Future<void> _sealReactions(
    DatabaseExecutor db,
    String peer,
    String id,
    bool side,
    Map<String, Object?> row,
    List<PeerReaction> reactions,
  ) async {
    final sealed = await _cipher.seal(
      '${_scope(peer, id, side)}/reactions',
      jsonEncode([
        for (final r in reactions) {'emoji': r.emoji, 'mine': r.mine},
      ]),
      create: false,
    );
    await db.update(
      'peer_message',
      {'sealed_reactions': sealed},
      where: 'sequence = ?',
      whereArgs: [row['sequence']],
    );
  }

  /// Removes a waiting action on a reaction; whether there was one.
  Future<bool> _dropControl(
    DatabaseExecutor db,
    String peer,
    String kind,
    String id,
    String emoji,
  ) async =>
      await db.delete(
        'peer_control',
        where: 'peer = ? AND control_id = ?',
        whereArgs: [_id(peer), '$kind:$id:$emoji'],
      ) >
      0;

  /// Adds a reaction. The peer's reactions apply to messages of either side.
  Future<bool> react(
    String peer,
    String id,
    String emoji, {
    required bool mine,
    bool? outgoing,
  }) => _history.database.transaction((db) async {
    for (final side in outgoing == null ? [true, false] : [outgoing]) {
      final row = await _find(db, peer, id, outgoing: side);
      if (row == null || row['deleted'] == 1) continue;
      final message = await _decode(row);
      if (message.oneTime || message.file?.oneTime == true) return false;
      final reaction = (emoji: emoji, mine: mine);
      if (message.reactions.contains(reaction) ||
          message.reactions.where((r) => r.mine == mine).length >=
              _maxReactions) {
        return false;
      }
      await _sealReactions(db, peer, id, side, row, [
        ...message.reactions,
        reaction,
      ]);
      if (mine) {
        // Taken back and given again before the peer heard: nothing to say.
        final waiting = await _dropControl(db, peer, 'unreact', id, emoji);
        if (!waiting) {
          await _queue(db, peer, 'reaction', id, outgoing: side, suffix: emoji);
        }
      }
      return true;
    }
    return false;
  });

  /// Pins a message here, or unpins with null, and tells the peer.
  Future<void> pin(String peer, PeerMessage? message) =>
      _history.database.transaction((db) async {
        final current = await _pin(db, peer);
        final version = (current?['version'] as int? ?? 0) + 1;
        await _setPin(
          db,
          peer,
          message?.id,
          outgoing: message?.outgoing ?? false,
          version: version,
          actor: _owner!,
        );
        await db.delete(
          'peer_control',
          where: "peer = ? AND kind = 'pin'",
          whereArgs: [_id(peer)],
        );
        await _queue(
          db,
          peer,
          'pin',
          message?.id ?? '',
          outgoing: message?.outgoing ?? false,
          suffix: '$version',
        );
      });

  /// Applies the peer's pin if it is newer. Version 0 means after the current
  /// one. [id] is null for an unpin; [outgoing] is true for a message of this
  /// device.
  Future<bool> peerPinned(
    String peer,
    String? id, {
    required bool outgoing,
    required int version,
  }) => _history.database.transaction((db) async {
    final current = await _pin(db, peer);
    final currentVersion = current?['version'] as int? ?? 0;
    final next = version == 0 ? currentVersion + 1 : version;
    final actor = switch (current?['actor']) {
      'me' => _owner!,
      'peer' => peer,
      _ => '',
    };
    if (next < currentVersion ||
        next == currentVersion && peer.compareTo(actor) <= 0) {
      return false;
    }
    await _setPin(db, peer, id, outgoing: outgoing, version: next, actor: peer);
    await db.delete(
      'peer_control',
      where: "peer = ? AND kind = 'pin'",
      whereArgs: [_id(peer)],
    );
    return true;
  });

  /// The pinned message, or null if there is none or it is gone.
  Future<({PeerMessage? message, int version})> pinned(String peer) async {
    final row = await _pin(_history.database, peer);
    final id = row?['message_id'] as String?;
    return (
      message: id == null
          ? null
          : await message(peer, id, outgoing: row!['outgoing'] == 1),
      version: row?['version'] as int? ?? 0,
    );
  }

  Future<Map<String, Object?>?> _pin(DatabaseExecutor db, String peer) async =>
      (await db.query(
        'peer_pin',
        where: 'peer = ?',
        whereArgs: [_id(peer)],
      )).firstOrNull;

  Future<void> _setPin(
    DatabaseExecutor db,
    String peer,
    String? id, {
    required bool outgoing,
    required int version,
    required String actor,
  }) async => db.insert('peer_pin', {
    'peer': await _idFor(db, peer),
    'message_id': id,
    'outgoing': outgoing ? 1 : 0,
    'version': version,
    'actor': actor == peer ? 'peer' : 'me',
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  /// Messages containing [text], newest first. Bodies are sealed, so each is
  /// opened to look; [limit] bounds the results and [scan] the work.
  Future<List<PeerMessage>> search(
    String peer,
    String text, {
    int limit = 50,
    int scan = 5000,
    bool Function()? cancelled,
  }) async {
    final wanted = text.trim().toLowerCase();
    final found = <PeerMessage>[];
    int? before;
    var seen = 0;
    while (wanted.isNotEmpty && seen < scan && found.length < limit) {
      if (cancelled?.call() ?? false) return const [];
      final batch = await page(peer, before: before);
      for (final message in batch.messages) {
        if (message.notice ||
            message.oneTime ||
            message.file?.oneTime == true) {
          continue;
        }
        if (message.text.toLowerCase().contains(wanted)) found.add(message);
      }
      seen += batch.messages.length;
      if (!batch.hasMore) break;
      before = batch.messages.last.sequence;
    }
    return found.take(limit).toList();
  }

  Future<void> _queue(
    DatabaseExecutor db,
    String peer,
    String kind,
    String messageId, {
    required bool outgoing,
    String suffix = '',
  }) async {
    if (kind == 'edit') {
      // A new ID per edit: a late confirmation of an earlier one must not
      // cancel this one.
      await db.delete(
        'peer_control',
        where: 'peer = ? AND message_id = ? AND kind = ?',
        whereArgs: [_id(peer), messageId, kind],
      );
      suffix = _random.nextInt(1 << 32).toRadixString(16);
    }
    await db.insert('peer_control', {
      'peer': await _idFor(db, peer),
      // Reactions keep their emoji here, so several can wait for one message.
      'control_id': suffix.isEmpty
          ? '$kind:$messageId'
          : '$kind:$messageId:$suffix',
      'kind': kind,
      'message_id': messageId,
      'outgoing': outgoing ? 1 : 0,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Actions the peer has not applied yet, oldest first.
  Future<List<PeerControl>> controls(String peer, {int limit = 32}) async => [
    for (final row in await _history.database.query(
      'peer_control',
      where: 'peer = ?',
      whereArgs: [_id(peer)],
      orderBy: 'rowid',
      limit: limit,
    ))
      (
        id: row['control_id'] as String,
        kind: row['kind'] as String,
        messageId: row['message_id'] as String,
        outgoing: row['outgoing'] == 1,
        tries: row['tries'] as int,
      ),
  ];

  Future<void> controlSent(String peer, String id) =>
      _history.database.rawUpdate(
        'UPDATE peer_control SET tries = tries + 1 '
        'WHERE peer = ? AND control_id = ?',
        [_id(peer), id],
      );

  Future<void> removeControl(String peer, String id) =>
      _history.database.delete(
        'peer_control',
        where: 'peer = ? AND control_id = ?',
        whereArgs: [_id(peer), id],
      );

  Future<PeerMessage?> message(
    String peer,
    String id, {
    required bool outgoing,
  }) async {
    final row = await _find(_history.database, peer, id, outgoing: outgoing);
    return row == null || row['deleted'] == 1 ? null : _decode(row);
  }

  /// Erases the conversation with [peer] on this device.
  Future<void> clear(String peer) => _history.database.transaction((db) async {
    // The version stays: an older pin of the peer must not come back.
    await db.update(
      'peer_pin',
      {'message_id': null},
      where: 'peer = ?',
      whereArgs: [_id(peer)],
    );
    await db.delete('peer_message', where: 'peer = ?', whereArgs: [_id(peer)]);
    await db.delete('peer_control', where: 'peer = ?', whereArgs: [_id(peer)]);
    final id = _id(peer);
    _opened.removeWhere((_, opened) => opened.$1['peer'] == id);
  });

  Future<bool> markDelivered(String peer, String id) async {
    return await _history.database.rawUpdate(
          "UPDATE peer_message SET delivered = 1, file_state = "
          "CASE file_state WHEN 'waiting' THEN 'ready' ELSE file_state END "
          'WHERE peer = ? AND outgoing = 1 AND delivered = 0 '
          'AND message_id = ?',
          [_id(peer), id],
        ) !=
        0;
  }

  /// Undelivered outgoing messages, oldest first.
  Future<List<PeerMessage>> pending(String peer, {int limit = 16}) async {
    final rows = await _history.database.query(
      'peer_message',
      where:
          'peer = ? AND outgoing = 1 AND delivered = 0 AND deleted = 0 '
          'AND file_state IS NULL',
      whereArgs: [_id(peer)],
      orderBy: 'sequence',
      limit: limit,
    );
    return [for (final row in rows) await _decode(row)];
  }

  /// The newest message time and unread count of each peer, newest first.
  Future<List<PeerThread>> threads() async {
    final rows = await _history.database.rawQuery('''
      SELECT peer,
        max(sequence) AS activity,
        max(CASE WHEN deleted = 0 OR one_time = 1 THEN sequence END) AS last,
        sum(outgoing = 0 AND is_read = 0 AND deleted = 0) AS unread
      FROM peer_message GROUP BY peer ORDER BY max(sequence) DESC
    ''');
    return [for (final row in rows) await _thread(row)];
  }

  Future<PeerThread> _thread(Map<String, Object?> row) async {
    final peerId = row['peer'] as String;
    final peer = _peers[peerId] ?? (throw const PeerFailure('history'));
    final activity = await _last(row['activity'] as int?);
    return (
      peer: peer,
      time: activity?.time ?? DateTime.fromMillisecondsSinceEpoch(0),
      unread: row['unread'] as int,
      last: await _last(row['last'] as int?),
    );
  }

  Future<PeerMessage?> _last(int? sequence) async {
    if (sequence == null) return null;
    final row = (await _history.database.query(
      'peer_message',
      where: 'sequence = ?',
      whereArgs: [sequence],
    )).firstOrNull;
    if (row == null) return null;
    return _decode(row);
  }

  static void _checkText(String text) {
    if (text.trim().isEmpty || utf8.encode(text).length > _maxText) {
      throw const PeerFailure('text');
    }
  }

  Future<PeerMessage> _insert(
    DatabaseExecutor db,
    String peer,
    String id,
    String text, {
    required bool outgoing,
    PeerReply? reply,
    (String, FileState)? file,
    bool notice = false,
    bool oneTime = false,
  }) async {
    _checkText(text);
    final scope = _scope(peer, id, outgoing);
    final cipher = await _cipher.seal(scope, text, create: !_hasMessages);
    final time = DateTime.now();
    final sealedTime = await _cipher.seal(
      peerMessageTimeScope(peer, id, outgoing),
      time.millisecondsSinceEpoch.toString(),
      create: !_hasMessages,
    );
    final sequence = await db.insert('peer_message', {
      'peer': await _idFor(db, peer),
      'message_id': id,
      'outgoing': outgoing ? 1 : 0,
      'delivered': notice && outgoing ? 1 : 0,
      if (notice) ...{'notice': 1, 'is_read': 1},
      'one_time': oneTime ? 1 : 0,
      'time_ms': 0,
      'sealed_time': sealedTime,
      'encrypted_body': cipher,
      if (reply != null)
        'sealed_reply': await _cipher.seal(
          '$scope/reply',
          jsonEncode({'id': reply.id, 'text': reply.text}),
          create: false,
        ),
      if (file case (final meta, final state)) ...{
        'sealed_file': await _cipher.seal('$scope/file', meta, create: false),
        'file_state': state.name,
      },
    });
    _hasMessages = true;
    return (
      sequence: sequence,
      id: id,
      text: text,
      outgoing: outgoing,
      delivered: false,
      read: false,
      edited: false,
      reply: reply,
      reactions: const <PeerReaction>[],
      file: switch (file) {
        (final meta, final state) => (
          meta: meta,
          name: _fileInfo(meta).name,
          label: _fileInfo(meta).label,
          album: _fileInfo(meta).album,
          size: _fileInfo(meta).size,
          oneTime: _fileInfo(meta).oneTime,
          state: state,
        ),
        null => null,
      },
      notice: notice,
      oneTime: oneTime,
      time: time,
    );
  }

  final _opened = <int, (Map<String, Object?>, PeerMessage)>{};

  /// Opens a message again only when its row changed: unsealing is slow, and a
  /// conversation is read again after every change.
  Future<PeerMessage> _decode(Map<String, Object?> row) async {
    final sequence = row['sequence'] as int;
    if (_opened[sequence] case (final old, final message)
        when _sameRow(old, row)) {
      return message;
    }
    final message = await _unseal(row);
    if (_opened.length > 500) _opened.clear();
    _opened[sequence] = (row, message);
    return message;
  }

  static bool _sameRow(Map<String, Object?> a, Map<String, Object?> b) =>
      a.length == b.length &&
      a.entries.every((entry) {
        final other = b[entry.key];
        return entry.value is Uint8List && other is Uint8List
            ? listEquals(entry.value as Uint8List, other)
            : entry.value == other;
      });

  Future<PeerMessage> _unseal(Map<String, Object?> row) async {
    final peer = _peers[row['peer']] ?? (throw const PeerFailure('history'));
    final id = row['message_id'] as String;
    final outgoing = row['outgoing'] == 1;
    final scope = _scope(peer, id, outgoing);
    final sealedTime = row['sealed_time'];
    final timeMs = sealedTime is Uint8List
        ? int.parse(
            await _cipher.open(
              peerMessageTimeScope(peer, id, outgoing),
              sealedTime,
            ),
          )
        : row['time_ms'] as int;
    return (
      sequence: row['sequence'] as int,
      id: id,
      text: row['deleted'] == 1
          ? ''
          : await _cipher.open(scope, row['encrypted_body'] as Uint8List),
      outgoing: outgoing,
      delivered: row['delivered'] == 1,
      read: row['is_read'] == 1,
      edited: row['edited'] == 1,
      reply: switch (row['sealed_reply']) {
        final Uint8List sealed => _reply(
          await _cipher.open('$scope/reply', sealed),
        ),
        _ => null,
      },
      reactions: switch (row['sealed_reactions']) {
        final Uint8List sealed => _reactions(
          await _cipher.open('$scope/reactions', sealed),
        ),
        _ => const <PeerReaction>[],
      },
      file: switch (row['sealed_file']) {
        final Uint8List sealed => _file(
          await _cipher.open('$scope/file', sealed),
          row['file_state'] as String?,
        ),
        _ => null,
      },
      notice: row['notice'] == 1,
      oneTime: row['one_time'] == 1,
      time: DateTime.fromMillisecondsSinceEpoch(timeMs),
    );
  }

  static PeerFile _file(String meta, String? state) {
    final info = _fileInfo(meta);
    return (
      meta: meta,
      name: info.name,
      label: info.label,
      album: info.album,
      size: info.size,
      oneTime: info.oneTime,
      state: FileState.values.asNameMap()[state] ?? FileState.ended,
    );
  }

  static PeerReply _reply(String json) {
    final value = jsonDecode(json) as Map;
    return (id: value['id'] as String, text: value['text'] as String);
  }

  static List<PeerReaction> _reactions(String json) => [
    for (final value in (jsonDecode(json) as List).cast<Map>())
      (emoji: value['emoji'] as String, mine: value['mine'] as bool),
  ];

  String _scope(String peer, String id, bool outgoing) {
    final owner = _owner;
    if (owner == null ||
        owner == peer ||
        !isPeerFingerprint(peer) ||
        !_messageId.hasMatch(id)) {
      throw const PeerFailure('history');
    }
    return '$owner/$peer/${outgoing ? 'out' : 'in'}/$id';
  }

  Future<void> close() {
    _opened.clear();
    return _history.close();
  }
}
