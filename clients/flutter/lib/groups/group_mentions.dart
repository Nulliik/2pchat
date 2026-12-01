import 'package:material_ui/material_ui.dart';

import '../messenger/messenger_hub.dart';
import '../messenger/profile_dialog.dart';
import 'group_models.dart';

/// Finds "@name" of members in texts, as the engine does.
class GroupMentions {
  GroupMentions(Iterable<String> names) : _pattern = _of(names);

  final RegExp? _pattern;

  static RegExp? _of(Iterable<String> names) {
    final known = {
      for (final name in names)
        if (name.isNotEmpty) RegExp.escape(name),
    }.toList()..sort((a, b) => b.length.compareTo(a.length));
    if (known.isEmpty) return null;
    return RegExp(
      '(?<![\\p{L}\\p{N}_])@(?:${known.join('|')})(?![\\p{L}\\p{N}_])',
      caseSensitive: false,
      unicode: true,
    );
  }

  List<TextRange> of(String text) => [
    if (_pattern case final pattern? when text.contains('@'))
      for (final match in pattern.allMatches(text))
        TextRange(start: match.start, end: match.end),
  ];
}

/// The "@…" that is being typed before the caret.
({int start, String query})? mentionQuery(TextEditingValue value) {
  final caret = value.selection;
  if (!caret.isValid || !caret.isCollapsed) return null;
  final before = value.text.substring(0, caret.start);
  final at = before.lastIndexOf('@');
  if (at < 0 || before.length - at > 49) return null;
  if (at > 0 && _word.hasMatch(before.substring(0, at))) return null;
  final query = before.substring(at + 1);
  return query.contains('\n') ? null : (start: at, query: query);
}

final _word = RegExp(r'[\p{L}\p{N}_]$', unicode: true);

/// [value] with the name of a member instead of what was typed of it.
TextEditingValue withMention(TextEditingValue value, String name) {
  final found = mentionQuery(value);
  if (found == null) return value;
  final text = '@$name ';
  var rest = value.text.substring(value.selection.end);
  if (rest.startsWith(' ')) rest = rest.substring(1);
  return TextEditingValue(
    text: value.text.substring(0, found.start) + text + rest,
    selection: TextSelection.collapsed(offset: found.start + text.length),
  );
}

/// Members whose name begins with what is typed after "@".
class MentionSuggestions extends StatelessWidget {
  const MentionSuggestions({
    super.key,
    required this.hub,
    required this.draft,
    required this.people,
    required this.onChosen,
  });

  final MessengerHub hub;
  final TextEditingController draft;
  final List<GroupPerson> people;
  final VoidCallback onChosen;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: draft,
    builder: (context, _) {
      final query = mentionQuery(draft.value)?.query.toLowerCase();
      if (query == null) return const SizedBox.shrink();
      final found = [
        for (final person in people)
          if (!person.me && !person.invited && person.name.isNotEmpty)
            (
              person: person,
              shown: hub.groups.nameOf(person.fingerprint, person.name),
            ),
      ].where(
        (p) =>
            p.person.name.toLowerCase().startsWith(query) ||
            p.shown.toLowerCase().startsWith(query),
      );
      if (found.isEmpty) return const SizedBox.shrink();
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            children: [
              for (final (:person, :shown) in found.take(20))
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: ActionChip(
                    key: ValueKey('mention-${person.fingerprint}'),
                    avatar: ProfileAvatar(
                      name: shown,
                      avatar: switch (hub.thread(person.fingerprint)) {
                        final thread? when thread.saved =>
                          thread.profile.avatar,
                        _ => null,
                      },
                      radius: 12,
                    ),
                    label: Text(
                      shown == person.name ? shown : '$shown (${person.name})',
                    ),
                    onPressed: () {
                      draft.value = withMention(draft.value, person.name);
                      onChosen();
                    },
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}
