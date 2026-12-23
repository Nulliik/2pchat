import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';

import 'haptics.dart';

/// One reaction under a message: how many put it there, and whether this user
/// is one of them.
typedef ReactionChip = ({String emoji, int count, bool mine});

/// [reactions] counted by emoji, in the order they first came.
List<ReactionChip> reactionChips(Iterable<({String emoji, bool mine})> all) {
  final chips = <String, ReactionChip>{};
  for (final reaction in all) {
    final known = chips[reaction.emoji];
    chips[reaction.emoji] = (
      emoji: reaction.emoji,
      count: (known?.count ?? 0) + 1,
      mine: (known?.mine ?? false) || reaction.mine,
    );
  }
  return [...chips.values];
}

class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.text,
    required this.outgoing,
    this.time,
    this.status,
    this.quote,
    this.reactions = const [],
    this.chips = const [],
    this.onReaction,
    this.onActions,
    this.body,
    this.below,
    this.plain = false,
    this.author,
    this.onAuthor,
    this.onQuote,
    this.marks = const [],
    this.groupStart = false,
    this.groupEnd = false,
  });

  final String text;

  /// Parts of [text] that stand out.
  final List<TextRange> marks;

  /// Whether this message continues a same-author run on either side.
  final bool groupStart;
  final bool groupEnd;

  final bool outgoing;
  final DateTime? time;
  final String? status;

  /// The text this message answers.
  final String? quote;
  final List<String> reactions;

  /// Reactions to show as chips instead of [reactions]; a tap on one gives
  /// [onReaction] its emoji, to put it there too or take it back.
  final List<ReactionChip> chips;
  final ValueChanged<String>? onReaction;

  /// Opens message actions on a long press or a secondary click.
  final VoidCallback? onActions;

  /// Shown instead of [text], for example a file.
  final Widget? body;

  /// Shown under the text, for example what a link leads to.
  final Widget? below;

  /// Who wrote it, in a conversation of several people.
  final String? author;
  final VoidCallback? onAuthor;
  final VoidCallback? onQuote;

  /// Without a background, for example for a sticker.
  final bool plain;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accented = outgoing && !plain && body == null;
    final foreground = accented
        ? colors.onPrimary
        : outgoing && !plain
        ? colors.onPrimaryContainer
        : colors.onSurface;
    final messageStyle = theme.textTheme.bodyMedium?.copyWith(
      color: foreground,
      fontSize: 15,
      height: 1.35,
    );
    final footer = [
      if (time case final timestamp?)
        MaterialLocalizations.of(context).formatTimeOfDay(
          TimeOfDay.fromDateTime(timestamp.toLocal()),
          alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
        ),
      ?status,
    ].join(' · ');
    // Only a message that has just come appears with a motion; one that is
    // scrolled into view stands still, or the list would ripple as it moves.
    final still =
        MediaQuery.disableAnimationsOf(context) ||
        time == null ||
        DateTime.now().difference(time!).abs() > const Duration(seconds: 2);
    return Align(
      alignment: outgoing
          ? AlignmentDirectional.centerEnd
          : AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Semantics(
          customSemanticsActions: onActions == null
              ? const {}
              : {
                  CustomSemanticsAction(
                    label: MaterialLocalizations.of(context).moreButtonTooltip,
                  ): onActions!,
                },
          child: GestureDetector(
            onLongPress: onActions == null
                ? null
                : () {
                    Haptics.press();
                    onActions!();
                  },
            onSecondaryTap: onActions,
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: still ? 1 : 0.97, end: 1),
              duration: still
                  ? Duration.zero
                  : const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              builder: (context, scale, child) => Transform.scale(
                scale: scale,
                alignment: outgoing
                    ? AlignmentDirectional.bottomEnd
                    : AlignmentDirectional.bottomStart,
                child: child,
              ),
              child: Container(
                margin: EdgeInsetsDirectional.only(
                  bottom: groupStart || groupEnd ? 1 : 4,
                  start: outgoing ? 24 : 0,
                  end: outgoing ? 0 : 24,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: plain || accented
                      ? null
                      : outgoing
                      ? colors.primaryContainer
                      : colors.surface,
                  gradient: accented
                      ? LinearGradient(
                          begin: AlignmentDirectional.topStart,
                          end: AlignmentDirectional.bottomEnd,
                          colors: [
                            colors.primary,
                            Color.alphaBlend(
                              colors.primary.withValues(alpha: 0.94),
                              colors.surface,
                            ),
                          ],
                        )
                      : null,
                  borderRadius: BorderRadiusDirectional.only(
                    topStart: Radius.circular(outgoing || !groupStart ? 18 : 6),
                    topEnd: Radius.circular(!outgoing || !groupStart ? 18 : 6),
                    bottomStart: Radius.circular(
                      outgoing ? 18 : (groupEnd ? 6 : 2),
                    ),
                    bottomEnd: Radius.circular(
                      outgoing ? (groupEnd ? 6 : 2) : 18,
                    ),
                  ),
                  border: !plain && !outgoing
                      ? Border.all(color: colors.outlineVariant)
                      : null,
                ),
                child: Column(
                  crossAxisAlignment: outgoing
                      ? CrossAxisAlignment.end
                      : CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (author case final author?) ...[
                      InkWell(
                        onTap: onAuthor,
                        child: Text(
                          author,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: plain ? colors.onSurface : colors.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(height: 2),
                    ],
                    if (quote case final quoted?) ...[
                      GestureDetector(
                        onTap: onQuote,
                        child: Container(
                          padding: const EdgeInsetsDirectional.only(start: 8),
                          decoration: BoxDecoration(
                            border: BorderDirectional(
                              start: BorderSide(
                                color: accented ? foreground : colors.primary,
                                width: 3,
                              ),
                            ),
                          ),
                          child: Text(
                            quoted,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: foreground,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                    ],
                    // Selection and the actions menu both use a long press.
                    if (body case final content?)
                      content
                    else if (onActions == null)
                      SelectableText(text, style: messageStyle)
                    else
                      Text.rich(markedText(text, marks), style: messageStyle),
                    ?below,
                    if (chips.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          for (final chip in chips)
                            _Reaction(
                              chip: chip,
                              foreground: foreground,
                              onTap: onReaction == null
                                  ? null
                                  : () {
                                      Haptics.select();
                                      onReaction!(chip.emoji);
                                    },
                            ),
                        ],
                      ),
                    ] else if (reactions.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        reactions.join(' '),
                        style: TextStyle(color: foreground),
                      ),
                    ],
                    if (footer.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      _Footer(footer, color: foreground, backed: plain),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [text] with [marks], which are in order, in bold.
TextSpan markedText(String text, List<TextRange> marks) {
  if (marks.isEmpty) return TextSpan(text: text);
  var at = 0;
  return TextSpan(
    children: [
      for (final mark in marks) ...[
        TextSpan(text: text.substring(at, mark.start)),
        TextSpan(
          text: text.substring(mark.start, at = mark.end),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ],
      TextSpan(text: text.substring(at)),
    ],
  );
}

class _Footer extends StatelessWidget {
  const _Footer(this.text, {required this.color, required this.backed});

  final String text;
  final Color color;

  /// Readable over a wallpaper.
  final bool backed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = Text(
      text,
      style: theme.textTheme.labelSmall?.copyWith(
        color: backed ? theme.colorScheme.onSurface : color,
      ),
    );
    if (!backed) return label;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: label,
      ),
    );
  }
}

class _Reaction extends StatelessWidget {
  const _Reaction({
    required this.chip,
    required this.foreground,
    required this.onTap,
  });

  final ReactionChip chip;
  final Color foreground;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      key: ValueKey('reaction-chip-${chip.emoji}'),
      color: chip.mine
          ? colors.primary.withValues(alpha: .22)
          : foreground.withValues(alpha: .08),
      shape: StadiumBorder(
        side: BorderSide(
          color: chip.mine ? colors.primary : Colors.transparent,
        ),
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: Text(
            chip.count > 1 ? '${chip.emoji} ${chip.count}' : chip.emoji,
            style: TextStyle(color: foreground, fontSize: 15),
          ),
        ),
      ),
    );
  }
}
