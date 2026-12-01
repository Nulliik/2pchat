import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../l10n/app_localizations.dart';
import '../profile/peer_invite.dart';
import 'peer_route_labels.dart';

Future<bool> confirmPeerFingerprint(
  BuildContext context,
  PeerInvite invite,
) async {
  final strings = AppLocalizations.of(context);
  final address = invite.address;
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(strings.peerRemoteFingerprint),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(strings.verifyFingerprintHint),
              const SizedBox(height: 12),
              SelectableText(invite.fingerprint),
              if (address != null) ...[
                const SizedBox(height: 16),
                Text(peerRouteLabel(strings, address.route)),
                SelectableText(address.endpoint),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(strings.peerTrust),
            ),
          ],
        ),
      ) ??
      false;
}

class SharePeerInvite extends StatelessWidget {
  const SharePeerInvite({super.key, required this.fingerprint, this.address});

  final String fingerprint;
  final PeerInviteAddress? address;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        icon: const Icon(Icons.qr_code_rounded),
        label: Text(strings.shareInvite),
        onPressed: () => _share(context, strings),
      ),
    );
  }

  Future<void> _share(BuildContext context, AppLocalizations strings) async {
    final link = peerInviteLink(fingerprint, address: address);
    final copy = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings.shareInvite),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox.square(
              dimension: 240,
              child: QrImageView(
                data: link,
                backgroundColor: Colors.white,
                semanticsLabel: strings.shareInvite,
              ),
            ),
            if (address case final destination?) ...[
              const SizedBox(height: 12),
              Text(peerRouteLabel(strings, destination.route)),
              Text(strings.inviteAddressLifetime, textAlign: TextAlign.center),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(strings.copyPeerInvite),
          ),
        ],
      ),
    );
    if (copy != true || !context.mounted) return;
    await Clipboard.setData(ClipboardData(text: link));
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(strings.copiedPeerInvite)));
    }
  }
}
