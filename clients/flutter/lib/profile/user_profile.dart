import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import 'picture_limits.dart';
import 'preview_profile.dart';
import 'sealed_text.dart';

/// What a user shows to contacts.
@immutable
class UserProfile {
  const UserProfile({this.name = '', this.about = '', this.avatar});

  final String name;
  final String about;

  /// JPEG or PNG.
  final Uint8List? avatar;

  bool get isEmpty => name.isEmpty && about.isEmpty && avatar == null;

  UserProfile copyWith({
    String? name,
    String? about,
    Uint8List? Function()? avatar,
  }) => UserProfile(
    name: name ?? this.name,
    about: about ?? this.about,
    avatar: avatar == null ? this.avatar : avatar(),
  );
}

/// Profiles of this user and of contacts, sealed with DPAPI or Keystore.
class UserProfileStore {
  const UserProfileStore(this._profile);

  final PreviewProfile _profile;

  /// [peer] is null for this user.
  Future<UserProfile> load(String? peer) async {
    try {
      final text = await (await _file(peer)).load();
      if (text == null) return const UserProfile();
      final value = jsonDecode(text) as Map;
      final avatar = value['avatar'] as String?;
      return UserProfile(
        name: value['name'] as String,
        about: value['about'] as String,
        avatar: avatar == null ? null : base64Decode(avatar),
      );
    } catch (_) {
      // A decoration: the fingerprint and the saved name remain.
      return const UserProfile();
    }
  }

  Future<void> save(String? peer, UserProfile profile) async {
    final file = await _file(peer);
    if (profile.isEmpty) return file.delete();
    await file.save(
      jsonEncode({
        'name': profile.name,
        'about': profile.about,
        if (profile.avatar case final avatar?) 'avatar': base64Encode(avatar),
      }),
    );
  }

  Future<SealedText> _file(String? peer) async => SealedText(
    File(
      path.join(
        (await _profile.directory()).path,
        'profiles-shown',
        peer == null ? 'self' : fingerprintFileName(peer),
      ),
    ),
    'profile/${peer ?? 'self'}',
  );
}

/// Decodes a picture and returns a small square PNG for a profile, or null if
/// it is not a picture of a reasonable size.
Future<Uint8List?> shrinkAvatar(Uint8List source, {int side = 192}) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(source);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final width = descriptor.width;
    final height = descriptor.height;
    if (!await pictureFits(source)) return null;
    final wide = width > height;
    final codec = await descriptor.instantiateCodec(
      targetWidth: wide ? null : side,
      targetHeight: wide ? side : null,
    );
    final image = (await codec.getNextFrame()).image;
    final recorder = ui.PictureRecorder();
    final short = image.width < image.height ? image.width : image.height;
    ui.Canvas(recorder).drawImageRect(
      image,
      ui.Rect.fromLTWH(
        (image.width - short) / 2,
        (image.height - short) / 2,
        short.toDouble(),
        short.toDouble(),
      ),
      ui.Rect.fromLTWH(0, 0, side.toDouble(), side.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
    final square = await recorder.endRecording().toImage(side, side);
    final png = await square.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    square.dispose();
    codec.dispose();
    return png?.buffer.asUint8List();
  } catch (_) {
    return null;
  } finally {
    descriptor?.dispose();
    buffer?.dispose();
  }
}
