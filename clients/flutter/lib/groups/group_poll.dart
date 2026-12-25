import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../keyboard_privacy.dart';
import 'group_models.dart';

typedef GroupPollDraft = ({
  String question,
  List<String> options,
  bool anonymous,
});

Future<GroupPollDraft?> askForPoll(BuildContext context) =>
    showDialog<GroupPollDraft>(
      context: context,
      builder: (_) => const _PollDialog(),
    );

class _PollDialog extends StatefulWidget {
  const _PollDialog();

  @override
  State<_PollDialog> createState() => _PollDialogState();
}

class _PollDialogState extends State<_PollDialog> {
  static const _max = 10;
  final _question = TextEditingController();
  var _anonymous = false;
  final _options = [TextEditingController(), TextEditingController()];

  @override
  void dispose() {
    _question.dispose();
    for (final option in _options) {
      option.dispose();
    }
    super.dispose();
  }

  List<String> get _texts => [
    for (final option in _options)
      if (option.text.trim().isNotEmpty) option.text.trim(),
  ];

  bool get _ready =>
      _question.text.trim().isNotEmpty &&
      _texts.length >= 2 &&
      _texts.toSet().length == _texts.length;

  void _changed(String _) => setState(() {
    // There is always an empty one to write into.
    if (_options.last.text.isNotEmpty && _options.length < _max) {
      _options.add(TextEditingController());
    }
  });

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(strings.groupPoll),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
                .enabled,
            key: const ValueKey('poll-question'),
            controller: _question,
            autofocus: true,
            maxLength: 500,
            minLines: 1,
            maxLines: 3,
            onChanged: _changed,
            decoration: InputDecoration(labelText: strings.groupPollQuestion),
          ),
          for (final (index, option) in _options.indexed)
            TextField(
              enableIMEPersonalizedLearning: !KeyboardPrivacyScope.of(context)
                  .enabled,
              key: ValueKey('poll-option-$index'),
              controller: option,
              maxLength: 200,
              onChanged: _changed,
              decoration: InputDecoration(
                labelText: strings.groupPollOption(index + 1),
                counterText: '',
              ),
            ),
          const SizedBox(height: 12),
          SwitchListTile(
            key: const ValueKey('poll-anonymous'),
            contentPadding: EdgeInsets.zero,
            value: _anonymous,
            title: Text(strings.groupPollAnonymous),
            onChanged: (on) => setState(() => _anonymous = on),
          ),
          Text(
            _anonymous ? strings.groupPollHidden : strings.groupPollOpen,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.cancel),
        ),
        FilledButton(
          key: const ValueKey('poll-create'),
          onPressed: _ready
              ? () => Navigator.pop(context, (
                  question: _question.text.trim(),
                  options: _texts,
                  anonymous: _anonymous,
                ))
              : null,
          child: Text(strings.create),
        ),
      ],
    );
  }
}

/// A poll inside a message.
class GroupPollView extends StatelessWidget {
  const GroupPollView({super.key, required this.post, required this.onVote});

  final GroupPost post;

  /// Null if this user may not vote.
  final ValueChanged<int>? onVote;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final total = post.options.fold(0, (sum, o) => sum + o.votes);
    final vote = onVote;
    final voted = post.options.any((o) => o.mine);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          post.text,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 4),
        for (final (index, option) in post.options.indexed)
          Semantics(
            button: vote != null && !voted,
            selected: option.mine,
            child: InkWell(
              key: ValueKey('vote-$index'),
              borderRadius: BorderRadius.circular(8),
              onTap: vote == null || voted ? null : () => vote(index),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          option.mine
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_unchecked_rounded,
                          size: 18,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(child: Text(option.text)),
                        Text('${option.votes}'),
                      ],
                    ),
                    const SizedBox(height: 4),
                    LinearProgressIndicator(
                      value: total == 0 ? 0 : option.votes / total,
                    ),
                  ],
                ),
              ),
            ),
          ),
        Text(
          [
            strings.groupVotes(total),
            if (post.anonymous) strings.groupPollAnonymous,
          ].join(' · '),
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }
}
