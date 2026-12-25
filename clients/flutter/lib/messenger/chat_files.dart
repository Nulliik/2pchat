import 'package:path/path.dart' as path;

import '../media/media_files.dart';
import '../peer/peer_message_store.dart';
import '../stickers/sticker_packs.dart';

/// What a file of a chat is, for freeing space.
enum ChatFileKind { media, files, voice }

/// How many files of a kind there are, and how big they are together.
typedef ChatFileCount = ({int count, int bytes});

const _pictures = ['.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp', '.heic'];

/// The kind of [file]; null for stickers and sticker packs, which stay.
ChatFileKind? chatFileKind(PeerFile file) =>
    chatFileKindByName(file.name, file.size);

/// Classifies an attachment for shared lists and storage cleanup.
ChatFileKind? chatFileKindByName(String name, int size) {
  if (isSticker(name, size) || isStickerPack(name)) return null;
  if (isVoice(name, size)) return ChatFileKind.voice;
  final extension = path.extension(name).toLowerCase();
  if (isVideoName(name) || _pictures.contains(extension)) {
    return ChatFileKind.media;
  }
  return ChatFileKind.files;
}
