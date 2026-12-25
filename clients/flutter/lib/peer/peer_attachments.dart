import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import 'peer_attachment.dart';
import 'native_peer_api.dart';
import 'peer_attachment_files.dart';

class PeerAttachments {
  PeerAttachments(this._onError);

  final void Function() _onError;
  PeerAttachment? incoming;
  PeerAttachment? outgoing;
  Uint8List? _source;
  String? _sourceId;
  Future<void>? _upload;
  int _generation = 0;

  bool update(
    AttachmentChannel runtime,
    PeerAttachment? nextIncoming,
    PeerAttachment? nextOutgoing, {
    required bool online,
  }) {
    final changed = incoming != nextIncoming || outgoing != nextOutgoing;
    final replaced = outgoing?.id == _sourceId && nextOutgoing?.id != _sourceId;
    incoming = nextIncoming;
    outgoing = nextOutgoing;
    if (!online || replaced) {
      _clearSource();
    } else if (nextOutgoing != null && nextOutgoing.id == _sourceId) {
      switch (nextOutgoing.phase) {
        case AttachmentPhase.active:
          if (_source case final bytes?
              when _upload == null && nextOutgoing.transferred < bytes.length) {
            _upload = _uploadBlocks(runtime, nextOutgoing, bytes);
          }
        case AttachmentPhase.done || AttachmentPhase.ended:
          _clearSource();
        case AttachmentPhase.offered || AttachmentPhase.ready:
          break;
      }
    }
    return changed;
  }

  Future<void> choose({
    required Future<String> Function(String name, int size) offer,
    required bool Function() stillSelected,
    Future<({String name, Uint8List bytes})?> Function() pick =
        pickPeerAttachment,
  }) async {
    final file = await pick();
    if (file == null) return;
    // Android's channel hands out a read-only view; this copy can be erased.
    final bytes = Uint8List.fromList(file.bytes);
    try {
      if (!stillSelected()) return;
      final id = await offer(file.name, bytes.length);
      if (!stillSelected()) return;
      _clearSource();
      _sourceId = id;
      _source = bytes;
    } finally {
      if (!identical(bytes, _source)) bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<void> cancel(AttachmentChannel runtime, String id) async {
    if (id == _sourceId) {
      _clearSource();
      await _upload;
    }
    await runtime.attachmentAction('cancel', id);
  }

  Future<void> save(AttachmentChannel runtime, PeerAttachment file) async {
    final generation = _generation;
    final bytes = Uint8List(file.size);
    try {
      for (var offset = 0; offset < bytes.length;) {
        final block = await runtime.readAttachmentBlock(file.id, offset);
        try {
          final expected = min(peerAttachmentBlockBytes, bytes.length - offset);
          if (block.length != expected) throw const PeerFailure('attachment');
          if (generation != _generation) return;
          bytes.setRange(offset, offset + block.length, block);
          offset += block.length;
        } finally {
          block.fillRange(0, block.length, 0);
        }
      }
      final saved = await FilePicker.saveFile(
        fileName: file.name,
        bytes: bytes,
      );
      if (saved != null && generation == _generation) {
        await runtime.attachmentAction('discard', file.id);
      }
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<void> _uploadBlocks(
    AttachmentChannel runtime,
    PeerAttachment file,
    Uint8List bytes,
  ) async {
    try {
      for (
        var offset = file.transferred;
        offset < bytes.length && identical(bytes, _source);
      ) {
        final end = min(offset + peerAttachmentBlockBytes, bytes.length);
        await runtime.uploadAttachmentBlock(
          file.id,
          offset,
          Uint8List.sublistView(bytes, offset, end),
        );
        offset = end;
      }
      if (identical(bytes, _source)) _clearSource();
    } on PeerFailure catch (failure) {
      if (failure.code != 'busy' && identical(bytes, _source)) {
        _clearSource();
        _onError();
      }
    } catch (_) {
      if (identical(bytes, _source)) {
        _clearSource();
        _onError();
      }
    } finally {
      _upload = null;
    }
  }

  void reset() {
    _generation++;
    incoming = outgoing = null;
    _clearSource();
  }

  void _clearSource() {
    if (_source case final bytes?) bytes.fillRange(0, bytes.length, 0);
    _source = null;
    _sourceId = null;
  }
}
