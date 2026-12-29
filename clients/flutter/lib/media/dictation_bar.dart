import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'media_controller.dart';
import 'voice_composer.dart';

/// The languages that speech can be recognized in: names by code.
Future<Map<String, String>> speechLanguages() async =>
    await mediaChannel.invokeMapMethod<String, String>('speechLanguages') ??
    const {};

/// The language to dictate in before one was chosen.
String defaultSpeechLanguage(Iterable<String> codes, Locale locale) {
  final code = locale.languageCode;
  return codes.where((it) => it == code).firstOrNull ??
      codes.where((it) => it.startsWith('$code-')).firstOrNull ??
      'en';
}

/// Null if none was chosen.
Future<String?> chooseSpeechLanguage(
  BuildContext context,
  Map<String, String> languages,
  String current,
) {
  final strings = AppLocalizations.of(context);
  final codes = languages.keys.toList()
    ..sort((a, b) => languages[a]!.compareTo(languages[b]!));
  // The current one first, without searching for it.
  if (codes.remove(current)) codes.insert(0, current);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(strings.dictationLanguage),
      content: SizedBox(
        width: 320,
        height: 400,
        child: ListView.builder(
          itemCount: codes.length,
          itemBuilder: (context, i) => ListTile(
            key: ValueKey('dictation-${codes[i]}'),
            title: Text(languages[codes[i]]!),
            selected: codes[i] == current,
            onTap: () => Navigator.pop(context, codes[i]),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.cancel),
        ),
      ],
    ),
  );
}

/// Asks before a language model is downloaded.
Future<bool> confirmSpeechPack(
  BuildContext context,
  Map<Object?, Object?> pack,
) async {
  final strings = AppLocalizations.of(context);
  final size = ((pack['bytes'] as int) / 1000000).toStringAsFixed(1);
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(strings.voicePack),
          content: SingleChildScrollView(
            child: Text(
              '${strings.dictationLanguage}: ${pack['title']}\n\n'
              '${pack['languages']} · $size MB\n\n'
              '${strings.dictationPackKept}\n\n${strings.voicePackPrivacy}\n\n'
              '${strings.voicePackLicense}',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              key: const ValueKey('dictation-download'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(strings.groupDownload),
            ),
          ],
        ),
      ) ??
      false;
}

/// Above the message field while speech becomes text in it.
class DictationBar extends StatelessWidget {
  const DictationBar({
    super.key,
    required this.composer,
    required this.language,
    required this.onLanguage,
    required this.onDone,
    required this.onDownload,
    this.downloading,
  });

  final VoiceComposer composer;
  final String language;
  final VoidCallback onLanguage;
  final VoidCallback onDone;

  /// Offers the missing model again.
  final VoidCallback onDownload;

  /// The model that arrives now.
  final Map<Object?, Object?>? downloading;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: composer.hub.voice,
    builder: (context, _) => _bar(context),
  );

  Widget _bar(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final pack = downloading;
    final settling = composer.phase == VoicePhase.settling;
    final waiting = composer.phase == VoicePhase.waiting;
    return Padding(
      key: const ValueKey('dictation-bar'),
      padding: const EdgeInsets.only(left: 12, bottom: 4),
      child: Row(
        children: [
          if (waiting && pack == null)
            const Icon(Icons.mic_off_outlined, size: 14)
          else if (settling || waiting)
            const SizedBox.square(
              dimension: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            const RecordingPulse(),
          const SizedBox(width: 8),
          Text(
            waiting && pack != null
                ? '${100 * composer.hub.voice.packDone(pack['name'] as String) ~/ (pack['bytes'] as int)}%'
                : clockText(composer.recorder.length),
            style: theme.textTheme.labelLarge?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const ValueKey('dictation-language'),
                onPressed: settling ? null : onLanguage,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        language,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        semanticsLabel:
                            '${strings.dictationLanguage}: $language',
                      ),
                    ),
                    const Icon(Icons.arrow_drop_down_rounded),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('dictation-cancel'),
            tooltip: strings.voiceDiscard,
            onPressed: composer.cancel,
            icon: Icon(
              Icons.delete_outline_rounded,
              color: theme.colorScheme.error,
            ),
          ),
          if (waiting)
            IconButton(
              key: const ValueKey('dictation-get'),
              tooltip: strings.groupDownload,
              onPressed: pack != null ? null : onDownload,
              icon: const Icon(Icons.download_rounded),
            )
          else
            IconButton(
              key: const ValueKey('dictation-done'),
              tooltip: strings.dictationDone,
              onPressed: settling ? null : onDone,
              icon: const Icon(Icons.check_rounded),
            ),
        ],
      ),
    );
  }
}
