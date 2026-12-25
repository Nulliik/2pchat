import 'dart:typed_data';

enum AttachmentPhase { offered, active, ready, done, ended }

const maxPeerAttachmentBytes = 8 * 1024 * 1024;
const peerAttachmentBlockBytes = 32 * 1024;

typedef PeerAttachment = ({
  String id,
  String name,
  int size,
  int transferred,
  AttachmentPhase phase,
});

/// Runs the file commands of one peer.
abstract interface class AttachmentChannel {
  Future<String> offerAttachment(String name, int size);
  Future<void> attachmentAction(String action, String id);
  Future<void> uploadAttachmentBlock(String id, int offset, Uint8List data);
  Future<Uint8List> readAttachmentBlock(String id, int offset);
}

PeerAttachment? decodePeerAttachment(Object? value) {
  if (value is! Map) return null;
  final phase = switch (value['state']) {
    'offered' => AttachmentPhase.offered,
    'active' => AttachmentPhase.active,
    'ready' => AttachmentPhase.ready,
    'done' => AttachmentPhase.done,
    'ended' => AttachmentPhase.ended,
    _ => null,
  };
  if (phase == null) return null;
  return (
    id: value['id'] as String,
    name: value['name'] as String,
    size: value['size'] as int,
    transferred: value['transferred'] as int,
    phase: phase,
  );
}
