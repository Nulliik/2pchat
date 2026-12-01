import 'dart:convert';
import 'dart:typed_data';

import '../engine/engine_service.dart';
import '../peer/peer_attachment.dart';
import '../peer/peer_attachment_files.dart';
import '../peer/peer_attachments.dart';

/// File transfers with one peer through the engine.
class HubFiles implements AttachmentChannel {
  HubFiles(this._engine, this._peer, void Function() onError)
    : _transfers = PeerAttachments(onError);

  final EngineService _engine;
  final String _peer;
  final PeerAttachments _transfers;

  PeerAttachment? get incoming => _transfers.incoming;
  PeerAttachment? get outgoing => _transfers.outgoing;
  bool get canOffer =>
      outgoing?.phase != AttachmentPhase.offered &&
      outgoing?.phase != AttachmentPhase.active;

  void update(
    PeerAttachment? incoming,
    PeerAttachment? outgoing, {
    required bool online,
  }) => _transfers.update(this, incoming, outgoing, online: online);

  Future<void> choose({
    Future<({String name, Uint8List bytes})?> Function() pick =
        pickPeerAttachment,
  }) => _transfers.choose(
    offer: offerAttachment,
    stillSelected: () => true,
    pick: pick,
  );

  Future<void> accept(String id) => attachmentAction('accept', id);
  Future<void> cancel(String id) => _transfers.cancel(this, id);
  Future<void> discard(String id) => attachmentAction('discard', id);
  Future<void> save(PeerAttachment file) => _transfers.save(this, file);

  void reset() => _transfers.reset();

  @override
  Future<String> offerAttachment(String name, int size) async =>
      (await _engine.attachment(_peer, {
            'action': 'offer',
            'name': name,
            'size': size,
          }))['id']
          as String;

  @override
  Future<void> attachmentAction(String action, String id) =>
      _engine.attachment(_peer, {'action': action, 'id': id});

  @override
  Future<void> uploadAttachmentBlock(String id, int offset, Uint8List data) =>
      _engine.attachment(_peer, {
        'action': 'chunk',
        'id': id,
        'offset': offset,
        'data': base64Encode(data),
      });

  @override
  Future<Uint8List> readAttachmentBlock(String id, int offset) async =>
      base64Decode(
        (await _engine.attachment(_peer, {
              'action': 'read',
              'id': id,
              'offset': offset,
            }))['data']
            as String,
      );
}
