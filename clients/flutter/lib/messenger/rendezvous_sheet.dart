import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../engine/engine_service.dart';
import '../l10n/app_localizations.dart';
import 'messenger_hub.dart';

/// Rendezvous search for one saved contact on its overlay route (plan 007).
/// The server address is entered here and not saved with the contact.
Future<void> showRendezvousSheet(
  BuildContext context, {
  required MessengerHub hub,
  required String peer,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  builder: (_) => _RendezvousSheet(hub: hub, peer: peer),
);

class _RendezvousSheet extends StatefulWidget {
  const _RendezvousSheet({required this.hub, required this.peer});

  final MessengerHub hub;
  final String peer;

  @override
  State<_RendezvousSheet> createState() => _RendezvousSheetState();
}

class _RendezvousSheetState extends State<_RendezvousSheet> {
  final _board = TextEditingController();
  bool _failed = false;

  @override
  void dispose() {
    _board.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() => _failed = false);
    try {
      await widget.hub.findContact(widget.peer, _board.text.trim());
    } on EngineFailure {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: widget.hub.engine,
      builder: (context, _) {
        final state = widget.hub.engine.contactSearches[widget.peer];
        final online =
            widget.hub.engine.peer(widget.peer)?.presence == PeerPresence.online;
        final searching = state == 'searching';
        return Padding(
          padding: EdgeInsets.fromLTRB(
            24,
            16,
            24,
            24 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(strings.contactSearchHint),
              const SizedBox(height: 12),
              TextField(
                controller: _board,
                readOnly: searching,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: strings.contactSearchServer,
                ),
              ),
              const SizedBox(height: 12),
              if (online)
                Text(strings.presenceOnline)
              else if (searching)
                Text(strings.contactSearchWaiting)
              else if (state == 'timeout')
                Text(strings.contactSearchTimeout),
              if (_failed) Text(strings.contactSearchError),
              const SizedBox(height: 12),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: searching
                    ? OutlinedButton(
                        onPressed: () => unawaited(
                          widget.hub
                              .stopFindContact(widget.peer)
                              .catchError((Object _) {}),
                        ),
                        child: Text(strings.stopSearch),
                      )
                    : FilledButton(
                        onPressed: online ? null : _start,
                        child: Text(strings.contactSearchStart),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}
