import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../messenger/file_message.dart';
import 'update_service.dart';

/// The version, the choice to look for new ones, and what was found.
class UpdatePage extends StatelessWidget {
  const UpdatePage({super.key, required this.updates});

  final UpdateService updates;

  static Future<void> open(BuildContext context, UpdateService updates) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => UpdatePage(updates: updates)),
      );

  static String problemText(AppLocalizations strings, UpdateProblem problem) =>
      switch (problem) {
        UpdateProblem.route => strings.updateNoRoute,
        UpdateProblem.signature => strings.updateSignature,
        UpdateProblem.folder => strings.updateFolder,
        UpdateProblem.failed => strings.updateFailed,
      };

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(strings.updates)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListenableBuilder(
              listenable: updates,
              builder: (context, _) {
                final found = updates.found;
                final problem = updates.problem;
                final idle = updates.stage == UpdateStage.idle;
                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    ListTile(
                      title: Text(strings.updateVersion(appVersion)),
                      subtitle: updates.upToDate
                          ? Text(strings.updateNone)
                          : null,
                    ),
                    if (problem != null)
                      ListTile(
                        leading: const Icon(Icons.error_outline_rounded),
                        textColor: Theme.of(context).colorScheme.error,
                        iconColor: Theme.of(context).colorScheme.error,
                        title: Text(problemText(strings, problem)),
                      ),
                    if (found != null) ...[
                      const Divider(),
                      ListTile(
                        title: Text(strings.updateFound(found.version)),
                        subtitle: Text(fileSizeText(found.size)),
                      ),
                      if (found.notes.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: SelectableText(found.notes),
                        ),
                      ListTile(
                        dense: true,
                        title: Text(found.page),
                        trailing: IconButton(
                          tooltip: MaterialLocalizations.of(context)
                              .copyButtonLabel,
                          onPressed: () => Clipboard.setData(
                            ClipboardData(text: found.page),
                          ),
                          icon: const Icon(Icons.copy_rounded),
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    if (updates.stage == UpdateStage.downloading) ...[
                      LinearProgressIndicator(
                        value: found == null ? null : updates.done / found.size,
                        semanticsLabel: strings.updateDownloading,
                      ),
                      TextButton(
                        key: const ValueKey('update-cancel'),
                        onPressed: updates.cancel,
                        child: Text(strings.cancel),
                      ),
                    ] else if (!idle)
                      const Center(child: CircularProgressIndicator()),
                    if (found != null)
                      FilledButton(
                        key: const ValueKey('update-install'),
                        onPressed: idle ? updates.install : null,
                        child: Text(
                          Platform.isAndroid
                              ? strings.updateOpenPage
                              : strings.updateInstall,
                        ),
                      ),
                    OutlinedButton(
                      key: const ValueKey('update-check'),
                      onPressed: idle ? updates.check : null,
                      child: Text(strings.updateCheck),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      key: const ValueKey('update-automatic'),
                      value: updates.automatic,
                      title: Text(strings.updateAutomatic),
                      subtitle: Text(strings.updateAutomaticHint),
                      onChanged: updates.setAutomatic,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
