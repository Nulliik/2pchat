import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../messenger/file_message.dart' show fileSizeText;
import 'media_controller.dart';

/// Several languages can share one immutable model file.
class SpeechPack {
  SpeechPack.fromMap(Map data)
    : name = data['name'] as String,
      languages = data['languages'] as String,
      codes = (data['codes'] as List).cast<String>(),
      bundled = data['bundled'] == true,
      installed = data['installed'] == true,
      bytes = data['bytes'] as int? ?? 0,
      raw = data['raw'] as int,
      path = data['path'] as String? ?? '';

  final String name;
  final String languages;
  final List<String> codes;
  final bool bundled;
  final bool installed;
  final int bytes;
  final int raw;
  final String path;

  static Future<List<SpeechPack>> list(String locale) async {
    final rows = await mediaChannel.invokeListMethod<Map>('speechPacks', {
      'locale': locale,
    });
    return rows!.map(SpeechPack.fromMap).toList()
      ..sort((a, b) => a.languages.compareTo(b.languages));
  }

  Future<bool> confirm(
    BuildContext context, {
    required bool remove,
    String? detected,
  }) async {
    final strings = AppLocalizations.of(context);
    final detail = [
      if (detected != null) '${strings.voiceLanguage} — $detected',
      '$languages · ${fileSizeText(remove ? raw : bytes)}',
      remove ? strings.speechRemoveHint : strings.voicePackPrivacy,
    ].join('\n\n');
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(remove ? strings.speechRemove : strings.voicePack),
            content: SingleChildScrollView(child: Text(detail)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(strings.cancel),
              ),
              FilledButton(
                key: ValueKey(remove ? 'speech-remove' : 'speech-download'),
                onPressed: () => Navigator.pop(context, true),
                child: Text(
                  remove ? strings.storageRemove : strings.groupDownload,
                ),
              ),
            ],
          ),
        ) ??
        false;
  }
}
