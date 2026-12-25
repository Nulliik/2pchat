import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import '../peer/peer_message_store.dart';
import 'messenger_hub.dart';

Future<PeerMessage?> showMessageSearch(
  BuildContext context, {
  required MessengerHub hub,
  required String peer,
}) => Navigator.of(context).push<PeerMessage>(
  MaterialPageRoute(
    builder: (_) => _MessageSearch(hub: hub, peer: peer),
  ),
);

class _MessageSearch extends StatefulWidget {
  const _MessageSearch({required this.hub, required this.peer});

  final MessengerHub hub;
  final String peer;

  @override
  State<_MessageSearch> createState() => _MessageSearchState();
}

class _MessageSearchState extends State<_MessageSearch> {
  Timer? _pause;
  int _run = 0;
  bool _searching = false;
  bool _failed = false;
  List<PeerMessage>? _found;

  @override
  void dispose() {
    _run++;
    _pause?.cancel();
    super.dispose();
  }

  void _changed(String text) {
    _run++;
    _pause?.cancel();
    _pause = Timer(const Duration(milliseconds: 300), () => _search(text));
  }

  Future<void> _search(String text) async {
    _pause?.cancel();
    final run = ++_run;
    if (text.trim().isEmpty) {
      setState(() {
        _found = null;
        _searching = _failed = false;
      });
      return;
    }
    setState(() => _searching = true);
    List<PeerMessage> found;
    try {
      found = await widget.hub.store.search(
        widget.peer,
        text,
        cancelled: () => run != _run,
      );
    } catch (_) {
      if (mounted && run == _run) {
        setState(() {
          _searching = false;
          _failed = true;
        });
      }
      return;
    }
    if (!mounted || run != _run) return;
    setState(() {
      _searching = false;
      _failed = false;
      _found = found;
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final found = _found;
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
              .enabled,
          key: const ValueKey('message-search'),
          autofocus: true,
          decoration: InputDecoration(hintText: strings.messageSearch),
          onChanged: _changed,
          onSubmitted: _search,
        ),
      ),
      body: _searching
          ? const Center(child: CircularProgressIndicator())
          : _failed
          ? Center(child: Text(strings.peerHistoryError))
          : found == null
          ? const SizedBox.shrink()
          : found.isEmpty
          ? Center(child: Text(strings.messageSearchEmpty))
          : ListView.builder(
              itemCount: found.length,
              itemBuilder: (context, index) {
                final message = found[index];
                final dates = MaterialLocalizations.of(context);
                return ListTile(
                  leading: Icon(
                    message.outgoing
                        ? Icons.call_made_rounded
                        : Icons.call_received_rounded,
                  ),
                  title: Text(
                    message.text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${dates.formatShortDate(message.time)} '
                    '${dates.formatTimeOfDay(TimeOfDay.fromDateTime(message.time))}',
                  ),
                  onTap: () => Navigator.pop(context, message),
                );
              },
            ),
    );
  }
}
