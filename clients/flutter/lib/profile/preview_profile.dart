import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

class PreviewProfile {
  const PreviewProfile({this.name});

  final String? name;

  Future<Directory> directory() async {
    if (!Platform.isWindows) return getApplicationSupportDirectory();
    final localAppData = Platform.environment['LOCALAPPDATA'];
    if (localAppData == null || localAppData.isEmpty) {
      throw const FileSystemException('Missing local app data directory');
    }
    final profileName = name;
    if (profileName != null &&
        !RegExp(r'^[a-z0-9][a-z0-9-]{0,31}$').hasMatch(profileName)) {
      throw const FileSystemException('Invalid preview profile name');
    }
    return Directory(
      path.joinAll([
        localAppData,
        '2PChat',
        'Preview',
        if (profileName != null) ...['profiles', 'profile-$profileName'],
      ]),
    ).create(recursive: true);
  }
}
