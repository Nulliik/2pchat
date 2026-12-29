import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../network/traffic.dart';
import '../peer/peer_attachment.dart';
import '../peer/peer_routes.dart';
import '../pictures/outgoing_photo.dart';
import '../update/update_service.dart';
import '../profile/user_profile.dart';
import 'engine_native.dart';

export 'engine_native.dart' show EngineFailure;

enum PeerPresence { offline, connecting, online }

/// Presence of one peer as last reported by the engine.
@immutable
class PeerState {
  const PeerState({
    required this.fingerprint,
    required this.presence,
    this.contact = false,
    this.typing = false,
    this.stalled = false,
    this.keyMismatch = false,
    this.route,
    this.lastSeen,
    this.endpoints = const [],
  });

  final String fingerprint;
  final PeerPresence presence;
  final bool contact;
  final bool typing;

  /// Online, but a frame waits for an overdue acknowledgement while the peer
  /// is silent: it is likely out of reach although the session is open.
  final bool stalled;
  final bool keyMismatch;
  final PeerRoute? route;
  final DateTime? lastSeen;
  final List<String> endpoints;

  PeerState copyWith({
    PeerPresence? presence,
    bool? typing,
    bool? stalled,
    bool? keyMismatch,
    PeerRoute? route,
    DateTime? lastSeen,
    List<String>? endpoints,
  }) => PeerState(
    fingerprint: fingerprint,
    presence: presence ?? this.presence,
    contact: contact,
    typing: typing ?? this.typing,
    stalled: stalled ?? this.stalled,
    keyMismatch: keyMismatch ?? this.keyMismatch,
    route: route ?? this.route,
    lastSeen: lastSeen ?? this.lastSeen,
    endpoints: endpoints ?? this.endpoints,
  );
}

/// A saved contact handed to the engine for inbound trust and redials.
/// What the page of a link says about itself, with a small JPEG.
typedef LinkPreview = ({
  String site,
  String title,
  String text,
  Uint8List? picture,
});

typedef EngineContact = ({
  String fingerprint,
  PeerRoute route,
  List<String> endpoints,

  /// The one route the user allows, or null for any.
  PeerRoute? only,
});

enum PortMappingState {
  off,
  searching,
  open,
  failed,

  /// The router itself has no public address.
  private,
}

typedef PortMapping = ({PortMappingState state, String endpoint});

sealed class EngineEvent {
  const EngineEvent(this.peer);
  final String peer;
}

/// A delivery v1 message; [id] is null for a legacy message without one.
class IncomingMessage extends EngineEvent {
  const IncomingMessage(
    super.peer,
    this.id,
    this.text, {
    this.replyTo,
    this.replyText = '',
    this.oneTime = false,
  });
  final String? id;
  final String text;
  final String? replyTo;
  final String replyText;
  final bool oneTime;
}

class IncomingReceipt extends EngineEvent {
  const IncomingReceipt(super.peer, this.id);
  final String id;
}

/// How an attempt to connect ended.
enum DialOutcome {
  running,
  connected,

  /// No answer in time.
  silent,

  /// The host answered that the port is closed.
  refused,
  unreachable,

  /// Someone answered, but no session with the contact came of it.
  rejected,

  /// Broken off, mostly as another address was first.
  stopped,
}

typedef DialAttempt = ({String endpoint, DateTime at, DialOutcome outcome});

enum ControlKind {
  read,
  edit,
  delete,
  reaction,

  /// Takes a reaction back; the Kotlin client is never sent one.
  unreact,
  ack,
  pin,
  unpin,
  pinAck,
}

/// The peer's action on a message, or its confirmation of this device's one.
/// [text] is the new text or the emoji.
class IncomingControl extends EngineEvent {
  const IncomingControl(
    super.peer,
    this.kind,
    this.id,
    this.text,
    this.control,
  );
  final ControlKind kind;
  final String id;
  final String text;
  final String control;
}

/// The peer pinned message [id], or unpinned with null. [theirs] is true for a
/// message the peer wrote.
class IncomingPin extends EngineEvent {
  const IncomingPin(
    super.peer,
    this.id,
    this.version,
    this.control, {
    required this.theirs,
  });
  final String? id;
  final int version;
  final String control;
  final bool theirs;
}

enum GroupEventKind { changed, message, typing, invite, gone, failed }

/// Something happened in group [group]; [peer] wrote or types.
class GroupEvent extends EngineEvent {
  const GroupEvent(
    super.peer,
    this.kind,
    this.group, {
    this.id = '',
    this.typing = false,
  });
  final GroupEventKind kind;
  final String group;
  final String id;
  final bool typing;
}

/// A contact asks not to forward messages, or no longer does.
class ForwardingChanged extends EngineEvent {
  const ForwardingChanged(super.peer, {required this.restricted});
  final bool restricted;
}

/// A contact's profile changed.
class ProfileChanged extends EngineEvent {
  const ProfileChanged(super.peer, this.profile);
  final UserProfile profile;
}

/// A contact set a wallpaper for both, or removed it.
class WallpaperChanged extends EngineEvent {
  const WallpaperChanged(
    super.peer, {
    required this.meta,
    required this.dim,
    required this.blur,
  });

  /// The sealed picture, empty when removed.
  final String meta;
  final int dim;
  final bool blur;
}

/// A contact asks for a sticker pack.
class StickerPackAsked extends EngineEvent {
  const StickerPackAsked(super.peer, this.pack);
  final String pack;
}

/// What the engine makes of a drawn PNG.
/// What [EngineService.encodePicture] makes. A preview is a small JPEG that
/// the offer of a file carries; its PNG is at most 320 pixels a side.
enum PictureFormat { photo, wallpaper, sticker, preview }

enum VerificationState { request, yes, no }

/// A contact asks to compare fingerprints, or answered. It says nothing about
/// whether the contact is who it claims to be.
class VerificationReceived extends EngineEvent {
  const VerificationReceived(super.peer, this.state);
  final VerificationState state;
}

/// Which files belong together, and the place of this one.
typedef FileAlbum = ({String id, int index, int count});

enum FileEventKind { offer, progress, done, wanted, ended }

/// A file of the Kotlin format. [meta] is set for an offer; [incoming] is null
/// when the peer cancelled something this device has no transfer for.
class FileEvent extends EngineEvent {
  const FileEvent(
    super.peer,
    this.kind,
    this.id, {
    this.incoming,
    this.consent = false,
    this.meta = '',
    this.done = 0,
    this.total = 0,
  });
  final FileEventKind kind;
  final String id;
  final bool? incoming;
  final bool consent;
  final String meta;
  final int done;
  final int total;
}

/// A file transfer of the earlier preview format changed.
class FilesChanged extends EngineEvent {
  const FilesChanged(super.peer, this.incoming, this.outgoing);
  final PeerAttachment? incoming;
  final PeerAttachment? outgoing;
}

/// The peer's known addresses changed; [endpoints] is the full list, best first.
/// A stranger who found the search address opened or closed a session.
class RequestChanged extends EngineEvent {
  const RequestChanged(super.peer, {required this.open, this.route});
  final bool open;

  /// The route it came over; null when it closed.
  final PeerRoute? route;
}

class EndpointsChanged extends EngineEvent {
  const EndpointsChanged(super.peer, this.route, this.endpoints);
  final PeerRoute route;
  final List<String> endpoints;
}

/// The application-wide owner of the Go engine. Screens read [peers] and
/// [messages]; they never open or close network sessions.
/// An attachment of a group message, where a peer and the metadata of its file
/// are expected.
class GroupFileRef {
  const GroupFileRef(this.group, this.event, this.index);

  static GroupFileRef? of(String peer, String meta) {
    if (!peer.startsWith(_prefix)) return null;
    final parts = meta.split('/');
    return GroupFileRef(
      peer.substring(_prefix.length),
      parts.first,
      int.parse(parts.last),
    );
  }

  static const _prefix = 'group:';
  static String peerOf(String group) => '$_prefix$group';
  static String? groupOf(String peer) =>
      peer.startsWith(_prefix) ? peer.substring(_prefix.length) : null;

  final String group;
  final String event;
  final int index;

  String get peer => peerOf(group);
  String get meta => '$event/$index';
  Map<String, Object?> get args => {
    'group': group,
    'event': event,
    'index': index,
  };
}

class EngineService extends ChangeNotifier {
  EngineService._(
    this._commands,
    this._token,
    this.fingerprint,
    this.searchCode,
  );

  final EngineCommands _commands;
  final int _token;
  final String fingerprint;

  /// The code after the name in this profile's search address.
  final String searchCode;
  final _peers = <String, PeerState>{};
  final _messages = StreamController<EngineEvent>.broadcast();
  EngineEventPump? _pump;
  Future<EngineCommands>? _fileCommands;
  bool _closed = false;

  Map<String, PeerState> get peers => Map.unmodifiable(_peers);
  PeerState? peer(String fingerprint) => _peers[fingerprint];

  /// Messages, receipts and learned endpoints. Presence and typing changes are
  /// reported through [notifyListeners] and [peers].
  Stream<EngineEvent> get messages => _messages.stream;

  static const _android = MethodChannel('2pchat/engine');

  /// Opens the engine for this profile. Windows unwraps the identity with
  /// DPAPI from [profileDirectory]; Android unwraps it with the Keystore in
  /// the platform code and passes it to Go through JNI.
  static Future<EngineService> open(String profileDirectory) async {
    final commands = await EngineCommands.start();
    try {
      final Map<String, Object?> reply;
      if (Platform.isAndroid) {
        final json = await _android.invokeMethod<String>('open');
        if (json == null) throw const EngineFailure('profile');
        reply = decodeEngineReply(json);
      } else {
        reply = await commands.call({
          'command': 'open',
          'profile': profileDirectory,
        });
      }
      final service = EngineService._(
        commands,
        (reply['token'] as num).toInt(),
        reply['fingerprint'] as String,
        reply['code'] as String? ?? '',
      );
      await service._resync();
      return service;
    } catch (_) {
      commands.stop();
      rethrow;
    }
  }

  Future<Map<String, Object?>> _call(
    String command, [
    Map<String, Object?> args = const {},
  ]) {
    if (_closed) throw const EngineFailure('closed');
    return _commands.call({'command': command, 'token': _token, ...args});
  }

  /// Runs a command without a result. Handing out the future of [_call] as a
  /// `Future<void>` would make `catchError((_) {})` throw an [ArgumentError]:
  /// it still expects the reply.
  Future<void> _run(
    String command, [
    Map<String, Object?> args = const {},
  ]) async {
    await _call(command, args);
  }

  /// The same for [_fileCall].
  Future<void> _runFile(String command, Map<String, Object?> args) async {
    await _fileCall(command, args);
  }

  /// Asks the page at [address] about itself. With [tor] only Tor is used.
  Future<LinkPreview> linkPreview(String address, {required bool tor}) async {
    final link =
        (await _call('linkPreview', {'text': address, 'tor': tor}))['link']
            as Map;
    final picture = link['picture'] as String?;
    return (
      site: link['site'] as String,
      title: link['title'] as String? ?? '',
      text: link['text'] as String? ?? '',
      picture: picture == null ? null : base64Decode(picture),
    );
  }

  /// Whether this build knows the key that signs versions.
  Future<bool> get updateReady async =>
      (await _call('updateReady'))['more'] == true;

  /// A verified version after [current], or null. With [tor] only Tor is used.
  Future<AppUpdate?> checkUpdate(
    String current,
    String platform, {
    required bool tor,
  }) async {
    final reply = await _call('updateCheck', {
      'text': current,
      'kind': platform,
      'tor': tor,
    });
    final update = reply['update'] as Map?;
    return update == null ? null : AppUpdate(update.cast<String, Object?>());
  }

  /// Fetches the version that was found and returns the path of its package.
  Future<String> downloadUpdate(String folder, {required bool tor}) async =>
      (await _call('updateDownload', {'path': folder, 'tor': tor}))['meta']
          as String;

  Future<int> updateProgress() async =>
      ((await _call('updateProgress'))['size'] as num? ?? 0).toInt();

  Future<void> downloadSpeechPack(
    String name,
    String path, {
    required bool tor,
  }) => _run('speechDownload', {'name': name, 'path': path, 'tor': tor});

  Future<int> speechPackProgress(String name) async =>
      ((await _call('speechProgress', {'name': name}))['size'] as num? ?? 0)
          .toInt();

  Future<void> cancelSpeechPack(String name) =>
      _run('speechCancel', {'name': name});

  Future<void> cancelUpdate() => _run('updateCancel');

  Future<void> unpackUpdate(String package, String folder) =>
      _run('updateUnpack', {'path': package, 'meta': folder});

  /// Runs a command of groups.
  Future<Map<String, Object?>> group(
    String command, [
    Map<String, Object?> args = const {},
  ]) => _call(command, args);

  /// Runs one that reads or writes files.
  Future<Map<String, Object?>> groupFile(
    String command,
    Map<String, Object?> args,
  ) => _fileCall(command, args);

  Future<int> startRoute(PeerRoute route, {String proxy = ''}) async =>
      ((await _call('startRoute', {
                'route': route.name,
                'proxy': proxy,
              }))['port']
              as num)
          .toInt();

  Future<void> stopRoute(PeerRoute route) =>
      _run('stopRoute', {'route': route.name});

  /// Windows: ends the route's child process together with the engine.
  Future<void> superviseRoute(PeerRoute route, int pid) =>
      _run('superviseRoute', {'route': route.name, 'pid': pid});

  /// Requests of [blocked] are refused; they must not be among [contacts].
  Future<void> setContacts(
    Iterable<EngineContact> contacts, {
    Iterable<String> blocked = const [],
  }) => _run('contacts', {
    'blocked': [...blocked],
    'contacts': [
      for (final c in contacts)
        {
          'fingerprint': c.fingerprint,
          'route': c.route.name,
          'endpoints': c.endpoints,
          'only': ?c.only?.name,
        },
    ],
  });

  /// Allows only these routes. The others stop and cannot start.
  Future<void> setRoutes(Iterable<PeerRoute> routes) => _run('setRoutes', {
    'routes': [for (final route in routes) route.name],
  });

  /// Lets a fingerprint the user verified connect before it is saved.
  Future<void> allowPairing(String peer) => _run('pair', {'peer': peer});

  Future<void> connect(String peer, PeerRoute route, String endpoint) => _run(
    'connect',
    {'peer': peer, 'route': route.name, 'endpoint': endpoint},
  );

  Future<void> sendMessage(
    String peer,
    String id,
    String text, {
    String? replyTo,
    String? replyText,
    bool oneTime = false,
  }) => _run('send', {
    'peer': peer,
    'id': id,
    'text': text,
    if (oneTime) 'oneTime': true,
    'replyTo': ?replyTo,
    'replyText': ?replyText,
  });

  Future<void> sendControl(
    String peer,
    ControlKind kind, {
    String id = '',
    String text = '',
    String control = '',
    int version = 0,
    bool own = false,
  }) => _run('control', {
    'peer': peer,
    'kind': kind.name,
    'id': id,
    'text': text,
    'control': control,
    'version': version,
    'outgoing': own,
  });

  Future<Map<String, Object?>> attachment(
    String peer,
    Map<String, Object?> file,
  ) => _fileCall('attachment', {'peer': peer, 'file': file});

  /// Encrypts [source] into the engine's store and returns its metadata.
  Future<String> prepareFile(
    String source,
    String name,
    String id, {
    String caption = '',
    FileAlbum? album,
    bool oneTime = false,
  }) async {
    final photo = await outgoingPhoto(source, name);
    if (photo != null) {
      return prepareData(
        photo.bytes,
        photo.name,
        id,
        caption: caption,
        album: album,
        oneTime: oneTime,
      );
    }
    return (await _fileCall('filePrepare', {
          'path': source,
          'name': name,
          'caption': caption,
          'album': ?_album(album),
          'id': id,
          'oneTime': oneTime,
        }))['meta']
        as String;
  }

  /// Prepares a copy of a stored file for another contact.
  Future<String> forwardFile(
    String peer,
    String meta,
    String name,
    String id, {
    required bool outgoing,
  }) async =>
      (await _fileCall('fileForward', {
            'peer': peer,
            'meta': meta,
            'name': name,
            'id': id,
            'outgoing': outgoing,
          }))['meta']
          as String;

  /// Prepares a copy of an attachment of a group for a contact.
  Future<String> forwardGroupFile(
    GroupFileRef file,
    String id, {
    String caption = '',
    FileAlbum? album,
  }) async =>
      (await _fileCall('fileForward', {
            ...file.args,
            'id': id,
            'caption': caption,
            'album': ?_album(album),
          }))['meta']
          as String;

  Future<void> sendFile(String peer, String meta) =>
      _runFile('fileSend', {'peer': peer, 'meta': meta});

  Future<void> acceptFile(String peer, String meta) =>
      _runFile('fileAccept', {'peer': peer, 'meta': meta});

  Future<void> refuseFile(String peer, String id) =>
      _runFile('fileRefuse', {'peer': peer, 'id': id});

  /// Ends a transfer on both sides and removes the stored file.
  Future<void> cancelFile(String peer, String meta, {required bool outgoing}) =>
      _runFile('fileCancel', {
        'peer': peer,
        'meta': meta,
        'outgoing': outgoing,
      });

  Future<void> deleteFile(String peer, String meta, {required bool outgoing}) =>
      _runFile('fileDelete', {
        'peer': peer,
        'meta': meta,
        'outgoing': outgoing,
      });

  /// The content of a small complete file, for display.
  /// Gives the offers of the prepared file [meta] a preview made with
  /// [PictureFormat.preview].
  Future<void> setFilePreview(String meta, Uint8List preview) =>
      _runFile('filePreviewSet', {'meta': meta, 'data': preview});

  /// The preview of a file, or null if it has none.
  Future<Uint8List?> filePreview(
    String peer,
    String meta, {
    required bool outgoing,
  }) async {
    try {
      return engineBytes(
        (await _fileCall('filePreview', {
          'peer': peer,
          'meta': meta,
          'outgoing': outgoing,
        }))['data'],
      );
    } on EngineFailure {
      return null;
    }
  }

  Future<Uint8List> readFile(
    String peer,
    String meta, {
    required bool outgoing,
  }) async => engineBytes(
    (await _fileCall('fileRead', {
      'peer': peer,
      'meta': meta,
      'outgoing': outgoing,
    }))['data'],
  );

  Future<Uint8List> readOneTimeFile(
    String peer,
    String meta, {
    bool outgoing = false,
  }) async => engineBytes(
    (await _fileCall('fileReadOneTime', {
      'peer': peer,
      'meta': meta,
      'outgoing': outgoing,
    }))['data'],
  );

  /// Writes a complete file in the clear to [destination] after checking it.
  Future<void> exportFile(
    String peer,
    String meta,
    String destination, {
    required bool outgoing,
  }) => _runFile('fileExport', {
    'peer': peer,
    'meta': meta,
    'path': destination,
    'outgoing': outgoing,
  });

  /// Converts a PNG this application drew.
  Future<Uint8List> encodePicture(Uint8List png, PictureFormat format) async =>
      engineBytes(
        (await _fileCall('encodePicture', {
          'data': png,
          'kind': format.name,
        }))['data'],
      );

  /// Seals [data] like [prepareFile], without a clear copy on the disk.
  Future<String> prepareData(
    Uint8List data,
    String name,
    String id, {
    String caption = '',
    String emoji = '',
    FileAlbum? album,
    bool oneTime = false,
  }) async =>
      (await _fileCall('filePrepareData', {
            'data': data,
            'name': name,
            'caption': caption,
            'emoji': emoji,
            'album': ?_album(album),
            'id': id,
            'oneTime': oneTime,
          }))['meta']
          as String;

  /// Seals a file that was made in the engine's memory; see [closeMedia].
  Future<String> prepareDraft(
    int draft,
    String name,
    String id, {
    String caption = '',
    bool oneTime = false,
  }) async =>
      (await _fileCall('filePrepareDraft', {
            'handle': draft,
            'name': name,
            'caption': caption,
            'id': id,
            'oneTime': oneTime,
          }))['meta']
          as String;

  /// Begins an animated sticker; frames follow one by one.
  Future<void> startAnimation() => _runFile('animationStart', const {});

  /// Whether another frame may follow. The pixels are straight RGBA.
  Future<bool> addAnimationFrame(
    Uint8List pixels, {
    required int width,
    required int height,
    required int millis,
  }) async =>
      (await _fileCall('animationFrame', {
        'data': pixels,
        'width': width,
        'height': height,
        'millis': millis,
      }))['more'] ==
      true;

  /// The animated WebP of the frames.
  Future<Uint8List> endAnimation() async =>
      engineBytes((await _fileCall('animationEnd', const {}))['data']);

  /// Gives an online contact a wallpaper; empty [meta] removes it.
  Future<void> sendWallpaper(
    String peer,
    String meta, {
    required int dim,
    required bool blur,
  }) => _runFile('wallpaperSend', {
    'peer': peer,
    'meta': meta,
    'dim': dim,
    'blur': blur,
  });

  /// Reads a stored file that is a sticker.
  Future<Uint8List> readSticker(
    String peer,
    String meta, {
    required bool outgoing,
  }) async => engineBytes(
    (await _fileCall('stickerRead', {
      'peer': peer,
      'meta': meta,
      'outgoing': outgoing,
    }))['data'],
  );

  Future<String> storeSticker(Uint8List webp) async =>
      (await _fileCall('stickerStore', {'data': webp}))['meta'] as String;

  Future<String> prepareSticker(
    String peer,
    String meta, {
    required String pack,
    required String sticker,
    required String emoji,
    required String id,
    required bool outgoing,
  }) async =>
      (await _fileCall('stickerPrepare', {
            'peer': peer,
            'meta': meta,
            'name': pack,
            'text': sticker,
            'emoji': emoji,
            'id': id,
            'outgoing': outgoing,
          }))['meta']
          as String;

  /// Opens a pack of a stored file, or of the file at [path].
  Future<Map<String, Object?>> importStickers({
    String peer = '',
    String meta = '',
    bool outgoing = false,
    String path = '',
  }) async =>
      ((await _fileCall('stickerImport', {
                'peer': peer,
                'meta': meta,
                'outgoing': outgoing,
                'path': path,
              }))['pack']
              as Map)
          .cast<String, Object?>();

  Future<String> exportStickers(Map<String, Object?> pack, String id) async =>
      (await _fileCall('stickerExport', {'pack': pack, 'id': id}))['meta']
          as String;

  static Map<String, Object?>? _album(FileAlbum? album) => album == null
      ? null
      : {'id': album.id, 'index': album.index, 'count': album.count};

  /// Opens a complete stored file for a player and returns its handle.
  Future<int> openMedia(
    String peer,
    String meta, {
    required bool outgoing,
  }) async {
    if (GroupFileRef.of(peer, meta) case final file?) {
      return ((await _fileCall('groupFileOpen', file.args))['handle'] as num)
          .toInt();
    }
    return await _openStored(peer, meta, outgoing: outgoing);
  }

  Future<int> openOneTimeMedia(
    String peer,
    String meta, {
    bool outgoing = false,
  }) async =>
      ((await _fileCall('mediaOpenOneTime', {
                'peer': peer,
                'meta': meta,
                'outgoing': outgoing,
              }))['handle']
              as num)
          .toInt();

  Future<int> _openStored(
    String peer,
    String meta, {
    required bool outgoing,
  }) async =>
      ((await _fileCall('mediaOpen', {
                'peer': peer,
                'meta': meta,
                'outgoing': outgoing,
              }))['handle']
              as num)
          .toInt();

  Future<void> closeMedia(int handle) async {
    try {
      await _fileCall('mediaClose', {'handle': handle});
    } on EngineFailure {
      // The engine closed, and the file with it.
    }
  }

  /// An M4A file of recorded AAC frames.
  Future<Uint8List> muxVoice({
    required Uint8List config,
    required int rate,
    required Uint8List data,
    required List<int> sizes,
  }) async => engineBytes(
    (await _fileCall('muxVoice', {
      'config': base64Encode(config),
      'width': rate,
      'data': data,
      'sizes': sizes,
    }))['data'],
  );

  /// Asks an online contact to compare fingerprints, or answers.
  Future<void> sendVerification(String peer, VerificationState state) =>
      _run('verification', {'peer': peer, 'kind': state.name});

  Future<void> askStickers(String peer, String pack) =>
      _runFile('stickerAsk', {'peer': peer, 'id': pack});

  Future<Map<String, Object?>> _fileCall(
    String command,
    Map<String, Object?> args,
  ) async {
    if (_closed) throw const EngineFailure('closed');
    // Pictures and files are large to encode.
    final commands = await (_fileCommands ??= EngineCommands.start());
    return commands.call({'command': command, 'token': _token, ...args});
  }

  /// Begins a backup at [path] with the identity. What follows goes to [run].
  Future<void> startBackup(
    String path,
    String password,
    Future<void> Function(EngineCommands commands) run,
  ) async {
    if (_closed) throw const EngineFailure('closed');
    final commands = await EngineCommands.start();
    try {
      await commands.call({
        'command': 'backupStart',
        'token': _token,
        'path': path,
        'text': password,
      });
      try {
        await run(commands);
        await commands.call({'command': 'backupState', 'token': _token});
        await commands.call({'command': 'backupEnd'});
      } catch (_) {
        // Also removes the unfinished file.
        await commands
            .call({'command': 'backupCancel'})
            .then<void>((_) {}, onError: (_) {});
        rethrow;
      }
    } finally {
      commands.stop();
    }
  }

  Future<void> sendReceipt(String peer, String id) =>
      _run('send', {'peer': peer, 'id': id, 'receipt': true});

  Future<void> setTyping(String peer, bool typing) =>
      _run('typing', {'peer': peer, 'typing': typing});

  Future<Map<String, Object?>> findTrackers(
    PeerRoute route,
    List<String> trackers,
    String name,
    String code, {
    required String local,
    required String udpRelay,
    required int searchId,
  }) async =>
      ((await _call('findTrackers', {
                'route': route.name,
                'trackers': trackers,
                'name': name,
                'code': code,
                'endpoint': local,
                'udpRelay': udpRelay,
                'searchId': searchId,
              }))['trackerResults']
              as Map)
          .cast<String, Object?>();

  Future<Map<String, Object?>> findDht(
    String bootstrap,
    String name,
    String code, {
    required String local,
    required int searchId,
  }) async =>
      ((await _call('findDht', {
                'bootstrap': bootstrap,
                'name': name,
                'code': code,
                'endpoint': local,
                'searchId': searchId,
              }))['dhtResults']
              as Map)
          .cast<String, Object?>();

  /// Announces this device under [name] and its search code on [route]'s
  /// trackers and lets strangers who found it send requests. An empty [name]
  /// or no trackers stop it.
  Future<void> setDiscoverable(
    PeerRoute route,
    String name,
    List<String> trackers, {
    String local = '',
    String udpRelay = '',
  }) => _run('discoverable', {
    'route': route.name,
    'name': name,
    'trackers': trackers,
    'endpoint': local,
    'udpRelay': udpRelay,
  });

  /// Finds name#code on [route]'s trackers and connects to the device that has
  /// the code. Returns its fingerprint, which may then pair.
  Future<String> findAddress(
    PeerRoute route,
    List<String> trackers,
    String name,
    String code, {
    required String local,
    required String udpRelay,
    required int searchId,
  }) async =>
      (await _call('findAddress', {
            'route': route.name,
            'trackers': trackers,
            'name': name,
            'code': code,
            'endpoint': local,
            'udpRelay': udpRelay,
            'searchId': searchId,
          }))['fingerprint']
          as String;

  /// Strangers whose requests are open.
  Future<List<String>> requests() async =>
      ((await _call('requests'))['requests'] as List?)?.cast<String>() ??
      const [];

  /// The name and picture an open request gave of itself. Nothing proves
  /// them: anyone who found the search address may claim any name.
  Future<UserProfile> statedProfile(String peer) async {
    final reply = await _call('statedProfile', {'peer': peer});
    final value = (reply['profile'] as Map?)?.cast<String, Object?>() ?? {};
    final avatar = value['avatar'] as String?;
    return UserProfile(
      name: value['name'] as String? ?? '',
      avatar: avatar == null ? null : base64Decode(avatar),
    );
  }

  /// Ends a request and refuses the stranger for a day.
  Future<void> declineRequest(String peer) =>
      _run('declineRequest', {'peer': peer});

  /// The SOCKS5 proxy of Direct connections outside the local network, or
  /// empty.
  Future<void> setProxy(String address) => _run('setProxy', {'proxy': address});

  /// What sessions carried since the engine started, by "route/purpose".
  Future<Map<String, TrafficCount>> traffic() async => {
    for (final entry
        in ((await _call('traffic', const {}))['traffic'] as List? ?? const [])
            .cast<Map<String, Object?>>())
      '${entry['route']}/${entry['kind']}': TrafficCount(
        sent: (entry['sent'] as num).toInt(),
        received: (entry['received'] as num).toInt(),
        sentItems: (entry['sentItems'] as num).toInt(),
        receivedItems: (entry['receivedItems'] as num).toInt(),
      ),
  };

  /// The last attempt to connect to [peer] at each address since the engine
  /// started, the newest first.
  Future<List<DialAttempt>> attempts(String peer) async => [
    for (final entry
        in ((await _call('attempts', {'peer': peer}))['attempts'] as List? ??
                const [])
            .cast<Map<String, Object?>>())
      (
        endpoint: entry['endpoint'] as String,
        at: DateTime.fromMillisecondsSinceEpoch((entry['at'] as num).toInt()),
        outcome:
            DialOutcome.values.asNameMap()[entry['state']] ??
            DialOutcome.unreachable,
      ),
  ];

  /// Asks the router to forward the Direct port, or no longer does.
  Future<void> setPortMapping(bool on) =>
      _run('setPortMapping', {'enabled': on});

  Future<PortMapping> portMapping() async {
    final reply = await _call('portMapping');
    return (
      state:
          PortMappingState.values.asNameMap()[reply['state']] ??
          PortMappingState.off,
      endpoint: reply['endpoint'] as String? ?? '',
    );
  }

  /// Asks public STUN servers for the internet address of this device from time
  /// to time, or no longer does.
  Future<void> setPublicLookup(bool on) =>
      _run('setPublicLookup', {'enabled': on});

  /// The internet address with the Direct port, or empty while unknown.
  Future<String> publicEndpoint() async =>
      (await _call('publicEndpoint'))['endpoint'] as String? ?? '';

  /// Whether a Yggdrasil session may take direct addresses and move to them.
  Future<void> setUpgrades(bool allowed) =>
      _run('setUpgrades', {'enabled': allowed});

  /// Group messages whose files are each under [limitMiB] arrive by
  /// themselves; 0 leaves voice and stickers only.
  Future<void> setGroupAutoReceive(int limitMiB) =>
      _run('setGroupAutoReceive', {'limit': limitMiB});

  /// Asks a contact for the profile this device does not have.
  Future<void> requestProfile(String peer) =>
      _run('requestProfile', {'peer': peer});

  Future<void> stopFind(PeerRoute route, int searchId) =>
      _run('stopFind', {'route': route.name, 'searchId': searchId});

  Future<void> _loadProfile(String peer) async {
    try {
      final reply = await _call('peerProfile', {'peer': peer});
      final value = (reply['profile'] as Map).cast<String, Object?>();
      final avatar = value['avatar'] as String?;
      if (_closed) return;
      _messages.add(
        ProfileChanged(
          peer,
          UserProfile(
            name: value['name'] as String? ?? '',
            about: value['about'] as String? ?? '',
            avatar: avatar == null ? null : base64Decode(avatar),
          ),
        ),
      );
    } on EngineFailure {
      // The contact sends it again with the next session.
    }
  }

  /// Tells a contact whether it may forward.
  Future<void> setForwarding(String peer, {required bool restricted}) =>
      _run('setForwarding', {'peer': peer, 'restricted': restricted});

  /// Shows [profile] to contacts.
  Future<void> setProfile(UserProfile profile) => _run('setProfile', {
    'name': profile.name,
    'text': profile.about,
    'data': ?profile.avatar,
  });

  /// Own addresses to exchange with connected peers. A session on an overlay
  /// route carries only that route's address.
  Future<void> setLocalEndpoints(List<String> endpoints) =>
      _run('localEndpoints', {'endpoints': endpoints});

  /// The overlay key of [route] for a stored seed, or a new one without it.
  Future<RouteKeyMaterial> routeKey(PeerRoute route, String? seed) async {
    final reply = await _call('routeKey', {'route': route.name, 'seed': ?seed});
    final key = (reply['routeKey'] as Map).cast<String, Object?>();
    return (
      seed: key['seed'] as String,
      key: key['key'] as String,
      host: key['host'] as String? ?? '',
    );
  }

  /// Retries disconnected contacts now, for example on return to foreground.
  Future<void> nudge() => _run('nudge');

  Future<void> _resync() async {
    _pump?.stop();
    final snapshot = await _call('snapshot');
    _peers.clear();
    for (final row in snapshot['peers'] as List? ?? const []) {
      final status = (row as Map).cast<String, Object?>();
      final peer = PeerState(
        fingerprint: status['fingerprint'] as String,
        presence: _presence(status['state']),
        contact: status['contact'] == true,
        typing: status['typing'] == true,
        stalled: status['stalled'] == true,
        keyMismatch: status['keyMismatch'] == true,
        route: _route(status['route']),
        lastSeen: _time(status['lastSeen']),
        endpoints: (status['endpoints'] as List?)?.cast<String>() ?? const [],
      );
      _peers[peer.fingerprint] = peer;
      _messages.add(
        FilesChanged(
          peer.fingerprint,
          decodePeerAttachment(status['incoming']),
          decodePeerAttachment(status['outgoing']),
        ),
      );
    }
    notifyListeners();
    if (_closed) return;
    _pump = await EngineEventPump.start(
      _token,
      (snapshot['cursor'] as num?)?.toInt() ?? 0,
      _onBatch,
    );
  }

  void _onBatch(List<Map<String, Object?>>? batch) {
    if (_closed) return;
    if (batch == null) {
      // The engine closed underneath; the owner reopens it.
      _closed = true;
      notifyListeners();
      return;
    }
    var changed = false;
    for (final event in batch) {
      final peer = event['peer'] as String? ?? '';
      switch (event['kind']) {
        case 'resync':
          _messages.add(const GroupEvent('', GroupEventKind.changed, ''));
          unawaited(_resync().catchError((Object _) {}));
          return;
        case 'presence':
          final current =
              _peers[peer] ??
              PeerState(fingerprint: peer, presence: PeerPresence.offline);
          final presence = _presence(event['state']);
          _peers[peer] = current.copyWith(
            presence: presence,
            route: _route(event['route']),
            lastSeen: _time(event['lastSeen']),
            typing: presence == PeerPresence.online ? null : false,
            stalled: event['stalled'] == true,
            keyMismatch: current.keyMismatch || event['keyMismatch'] == true,
          );
          changed = true;
        case 'typing':
          if (_peers[peer] case final current?) {
            _peers[peer] = current.copyWith(typing: event['typing'] == true);
            changed = true;
          }
        case 'message':
          final id = event['id'] as String?;
          _messages.add(
            IncomingMessage(
              peer,
              id == null || id.isEmpty ? null : id,
              event['text'] as String? ?? '',
              replyTo: event['replyTo'] as String?,
              replyText: event['replyText'] as String? ?? '',
              oneTime: event['oneTime'] == true,
            ),
          );
        case 'read' || 'edit' || 'delete' || 'reaction' || 'unreact' || 'ack':
          _messages.add(
            IncomingControl(
              peer,
              ControlKind.values.byName(event['kind'] as String),
              event['id'] as String? ?? '',
              event['text'] as String? ?? '',
              event['control'] as String? ?? '',
            ),
          );
        case 'fileOffer' ||
            'fileProgress' ||
            'fileDone' ||
            'fileWanted' ||
            'fileEnded':
          final state = event['state'] as String? ?? '';
          _messages.add(
            FileEvent(
              peer,
              switch (event['kind']) {
                'fileOffer' => FileEventKind.offer,
                'fileProgress' => FileEventKind.progress,
                'fileDone' => FileEventKind.done,
                'fileWanted' => FileEventKind.wanted,
                _ => FileEventKind.ended,
              },
              event['id'] as String? ?? '',
              incoming: switch (state) {
                'in' => true,
                'out' => false,
                _ => null,
              },
              consent: state == 'consent',
              meta: event['text'] as String? ?? '',
              done: (event['done'] as num?)?.toInt() ?? 0,
              total: (event['total'] as num?)?.toInt() ?? 0,
            ),
          );
        case 'pin':
          _messages.add(
            IncomingPin(
              peer,
              event['state'] == 'pin' ? event['id'] as String? : null,
              (event['version'] as num?)?.toInt() ?? 0,
              event['control'] as String? ?? '',
              theirs: event['own'] == true,
            ),
          );
        case 'forwarding':
          _messages.add(
            ForwardingChanged(peer, restricted: event['state'] == 'restricted'),
          );
        case 'verification':
          if (VerificationState.values.asNameMap()[event['state']]
              case final state?) {
            _messages.add(VerificationReceived(peer, state));
          }
        case 'wallpaper':
          _messages.add(
            WallpaperChanged(
              peer,
              meta: event['text'] as String? ?? '',
              dim: (event['done'] as num?)?.toInt() ?? 0,
              blur: event['own'] == true,
            ),
          );
        case 'stickerPack':
          _messages.add(StickerPackAsked(peer, event['id'] as String? ?? ''));
        case 'profile':
          unawaited(_loadProfile(peer));
        case 'file':
          _messages.add(
            FilesChanged(
              peer,
              decodePeerAttachment(event['incoming']),
              decodePeerAttachment(event['outgoing']),
            ),
          );
        case 'group':
          if (GroupEventKind.values.asNameMap()[event['reason']]
              case final kind?) {
            _messages.add(
              GroupEvent(
                peer,
                kind,
                event['id'] as String? ?? '',
                id: event['control'] as String? ?? '',
                typing: event['typing'] == true,
              ),
            );
          }
        case 'receipt':
          _messages.add(IncomingReceipt(peer, event['id'] as String));
        case 'request':
          _messages.add(
            RequestChanged(
              peer,
              open: event['state'] == 'open',
              route: _route(event['route']),
            ),
          );
        case 'endpoint':
          if (_route(event['route']) case final route?) {
            final endpoints =
                (event['endpoints'] as List?)?.cast<String>() ?? const [];
            final current =
                _peers[peer] ??
                PeerState(fingerprint: peer, presence: PeerPresence.offline);
            _peers[peer] = current.copyWith(endpoints: endpoints);
            _messages.add(EndpointsChanged(peer, route, endpoints));
          }
      }
    }
    if (changed) notifyListeners();
  }

  static PeerPresence _presence(Object? state) => switch (state) {
    'online' => PeerPresence.online,
    'connecting' => PeerPresence.connecting,
    _ => PeerPresence.offline,
  };

  static PeerRoute? _route(Object? name) =>
      PeerRoute.values.where((route) => route.name == name).firstOrNull;

  static DateTime? _time(Object? millis) => millis is num && millis > 0
      ? DateTime.fromMillisecondsSinceEpoch(millis.toInt())
      : null;

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _pump?.stop();
    try {
      await _commands.call({'command': 'close', 'token': _token});
    } finally {
      _commands.stop();
      (await _fileCommands)?.stop();
      await _messages.close();
    }
  }

  @override
  void dispose() {
    unawaited(close());
    super.dispose();
  }
}
