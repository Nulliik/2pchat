import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'group_models.dart';
import 'groups.dart';

/// An empty [peer] is nobody.
typedef SuccessorChoice = ({String peer, int days});

/// Asks the owner who may take the group over, and after how many days.
Future<SuccessorChoice?> chooseSuccessor(
  BuildContext context,
  Groups groups,
  GroupDetails details,
) => showDialog<SuccessorChoice>(
  context: context,
  builder: (_) => _SuccessorDialog(groups: groups, details: details),
);

class _SuccessorDialog extends StatefulWidget {
  const _SuccessorDialog({required this.groups, required this.details});

  final Groups groups;
  final GroupDetails details;

  @override
  State<_SuccessorDialog> createState() => _SuccessorDialogState();
}

class _SuccessorDialogState extends State<_SuccessorDialog> {
  static const _choices = [7, 30, 90, 180];

  late String _peer = widget.details.successor?.fingerprint ?? '';
  late int _days = widget.details.successor?.days ?? 30;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final was = widget.details.successor;
    return AlertDialog(
      title: Text(strings.groupSuccessor),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          RadioGroup<String>(
            groupValue: _peer,
            onChanged: (peer) => setState(() => _peer = peer ?? ''),
            child: Column(
              children: [
                RadioListTile(
                  key: const ValueKey('successor-none'),
                  contentPadding: EdgeInsets.zero,
                  value: '',
                  title: Text(strings.groupSuccessorNone),
                ),
                for (final person in widget.details.people)
                  if (!person.me && !person.invited && !person.restricted)
                    RadioListTile(
                      key: ValueKey('successor-${person.fingerprint}'),
                      contentPadding: EdgeInsets.zero,
                      value: person.fingerprint,
                      title: Text(
                        widget.groups.nameOf(person.fingerprint, person.name),
                      ),
                    ),
              ],
            ),
          ),
          if (_peer.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final days in {..._choices, _days}.toList()..sort())
                  ChoiceChip(
                    key: ValueKey('successor-days-$days'),
                    label: Text(strings.groupSuccessorDays(days)),
                    selected: days == _days,
                    onSelected: (_) => setState(() => _days = days),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              strings.groupSuccessorHint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.cancel),
        ),
        FilledButton(
          key: const ValueKey('successor-save'),
          onPressed:
              _peer == (was?.fingerprint ?? '') &&
                  (_peer.isEmpty || _days == was?.days)
              ? null
              : () => Navigator.pop(context, (peer: _peer, days: _days)),
          child: Text(strings.profileSave),
        ),
      ],
    );
  }
}

/// Says that the owner is long gone, and lets the successor take over.
class SuccessorNote extends StatelessWidget {
  const SuccessorNote({
    super.key,
    required this.successor,
    required this.name,
    required this.onClaim,
  });

  final GroupSuccessor successor;
  final String name;
  final VoidCallback? onClaim;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    if (!successor.soon(DateTime.now())) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: successor.ready
          ? FilledButton.icon(
              key: const ValueKey('group-claim'),
              onPressed: onClaim,
              icon: const Icon(Icons.verified_user_outlined),
              label: Text(strings.groupClaim),
            )
          : Text(
              key: const ValueKey('group-successor-soon'),
              strings.groupSuccessorSoon(
                name,
                MaterialLocalizations.of(context)
                    .formatShortDate(successor.from),
              ),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
    );
  }
}
