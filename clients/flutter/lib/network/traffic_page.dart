import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../messenger/file_message.dart' show fileSizeText;
import '../peer/peer_route_labels.dart';
import '../peer/peer_routes.dart';
import 'traffic.dart';

/// Colors that are told apart with any color vision, on both backgrounds.
({Color received, Color sent}) _colors(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? (received: const Color(0xff3987e5), sent: const Color(0xffd95926))
    : (received: const Color(0xff2a78d6), sent: const Color(0xffeb6834));

enum _Period {
  today(1),
  week(7),
  month(30),
  all(null);

  const _Period(this.days);

  final int? days;
}

/// How much the application sent and received, by day, purpose and route.
class TrafficPage extends StatefulWidget {
  const TrafficPage({super.key, required this.usage});

  final TrafficUsage usage;

  static Future<void> open(BuildContext context, TrafficUsage usage) =>
      Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => TrafficPage(usage: usage)),
      );

  @override
  State<TrafficPage> createState() => _TrafficPageState();
}

class _TrafficPageState extends State<TrafficPage> {
  late final Timer _timer;
  _Period _period = _Period.week;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  void _refresh() =>
      unawaited(widget.usage.refresh().catchError((Object _) {}));

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  Future<void> _reset() async {
    final strings = AppLocalizations.of(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(strings.trafficReset),
        content: Text(strings.trafficResetHint),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(strings.trafficReset),
          ),
        ],
      ),
    );
    if (sure == true) await widget.usage.reset();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(strings.traffic),
        actions: [
          IconButton(
            key: const ValueKey('traffic-reset'),
            tooltip: strings.trafficReset,
            onPressed: _reset,
            icon: const Icon(Icons.restart_alt_rounded),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: widget.usage,
        builder: (context, _) => _body(context, strings),
      ),
    );
  }

  Widget _body(BuildContext context, AppLocalizations strings) {
    final theme = Theme.of(context);
    final table = widget.usage.table(_period.days);
    final total = TrafficUsage.sumOf(table.values);
    final days = _period.days;
    final periods = [
      (_Period.today, strings.trafficToday),
      (_Period.week, strings.trafficDays(7)),
      (_Period.month, strings.trafficDays(30)),
      (_Period.all, strings.trafficAll),
    ];
    TrafficCount of(bool Function(TrafficKey key) test) => TrafficUsage.sumOf([
      for (final MapEntry(:key, :value) in table.entries)
        if (test(key)) value,
    ]);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 660),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (MediaQuery.sizeOf(context).width < 380 ||
                MediaQuery.textScalerOf(context).scale(16) > 19)
              Wrap(
                key: const ValueKey('traffic-period'),
                spacing: 8,
                children: [
                  for (final (value, label) in periods)
                    ChoiceChip(
                      label: Text(label),
                      selected: _period == value,
                      showCheckmark: false,
                      onSelected: (_) => setState(() => _period = value),
                    ),
                ],
              )
            else
              SegmentedButton<_Period>(
                key: const ValueKey('traffic-period'),
                showSelectedIcon: false,
                segments: [
                  for (final (value, label) in periods)
                    ButtonSegment(value: value, label: Text(label)),
                ],
                selected: {_period},
                onSelectionChanged: (chosen) =>
                    setState(() => _period = chosen.single),
              ),
            const SizedBox(height: 16),
            _Summary(total: total),
            if (days != null && days > 1)
              _Section(
                title: strings.trafficByDay,
                child: DayChart(
                  key: ValueKey(days),
                  days: widget.usage.byDay(days),
                ),
              ),
            if (total.isEmpty)
              Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  strings.trafficEmpty,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium,
                ),
              )
            else ...[
              _Section(
                title: strings.trafficByKind,
                child: _Bars(
                  rows: [
                    for (final kind in TrafficKind.values)
                      if (of((key) => key.kind == kind) case final count
                          when !count.isEmpty)
                        (
                          icon: _kindIcon(kind),
                          label: _kindLabel(strings, kind),
                          count: count,
                        ),
                  ],
                ),
              ),
              _Section(
                title: strings.trafficByRoute,
                child: _Bars(
                  rows: [
                    for (final route in PeerRoute.values)
                      if (of((key) => key.route == route) case final count
                          when !count.isEmpty)
                        (
                          icon: switch (route) {
                            PeerRoute.direct => Icons.lan_outlined,
                            PeerRoute.yggdrasil => Icons.hub_outlined,
                            PeerRoute.tor => Icons.security_rounded,
                          },
                          label: peerRouteLabel(strings, route),
                          count: count,
                        ),
                  ],
                ),
              ),
            ],
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                '${strings.trafficSince(MaterialLocalizations.of(context).formatMediumDate(widget.usage.since))} ${strings.trafficNote}',
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

IconData _kindIcon(TrafficKind kind) => switch (kind) {
  TrafficKind.messages => Icons.chat_bubble_outline_rounded,
  TrafficKind.photos => Icons.photo_outlined,
  TrafficKind.videos => Icons.movie_outlined,
  TrafficKind.gifs => Icons.gif_box_outlined,
  TrafficKind.stickers => Icons.emoji_emotions_outlined,
  TrafficKind.voice => Icons.mic_none_rounded,
  TrafficKind.files => Icons.insert_drive_file_outlined,
  TrafficKind.service => Icons.settings_ethernet_rounded,
};

String _kindLabel(AppLocalizations strings, TrafficKind kind) => switch (kind) {
  TrafficKind.messages => strings.trafficMessages,
  TrafficKind.photos => strings.trafficPhotos,
  TrafficKind.videos => strings.trafficVideos,
  TrafficKind.gifs => 'GIF',
  TrafficKind.stickers => strings.trafficStickers,
  TrafficKind.voice => strings.trafficVoice,
  TrafficKind.files => strings.trafficFiles,
  TrafficKind.service => strings.trafficService,
};

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Card(
    semanticContainer: false,
    margin: const EdgeInsets.symmetric(vertical: 6),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          child,
        ],
      ),
    ),
  );
}

class _Summary extends StatelessWidget {
  const _Summary({required this.total});

  final TrafficCount total;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final colors = _colors(context);
    return Card(
      semanticContainer: false,
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Text(
              fileSizeText(total.bytes),
              key: const ValueKey('traffic-total'),
              style: text.displaySmall,
            ),
            Row(
              children: [
                for (final (label, bytes, color, icon) in [
                  (
                    strings.trafficReceived,
                    total.received,
                    colors.received,
                    Icons.arrow_downward_rounded,
                  ),
                  (
                    strings.trafficSent,
                    total.sent,
                    colors.sent,
                    Icons.arrow_upward_rounded,
                  ),
                ])
                  Expanded(
                    child: MergeSemantics(
                      child: Row(
                        children: [
                          Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: color,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(label, style: text.bodySmall),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(icon, size: 16),
                                    Flexible(
                                      child: Text(
                                        fileSizeText(bytes),
                                        style: text.titleMedium,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Received below, sent above, one column for each day. A touched or hovered
/// day is spelled out.
class DayChart extends StatefulWidget {
  const DayChart({super.key, required this.days});

  final List<({DateTime day, TrafficCount count})> days;

  @override
  State<DayChart> createState() => _DayChartState();
}

class _DayChartState extends State<DayChart> {
  static const _height = 140.0;

  late int _chosen = widget.days.length - 1;

  void _choose(double x, double width) {
    final index = (x / width * widget.days.length).floor().clamp(
      0,
      widget.days.length - 1,
    );
    if (index != _chosen) setState(() => _chosen = index);
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final dates = MaterialLocalizations.of(context);
    final colors = _colors(context);
    final top = widget.days.fold(0, (top, d) => math.max(top, d.count.bytes));
    final chosen = widget.days[math.min(_chosen, widget.days.length - 1)];
    String spoken(({DateTime day, TrafficCount count}) d) =>
        '${dates.formatShortMonthDay(d.day)}: '
        '${strings.trafficReceived} ${fileSizeText(d.count.received)}, '
        '${strings.trafficSent} ${fileSizeText(d.count.sent)}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          spoken(chosen),
          key: const ValueKey('traffic-day'),
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        LayoutBuilder(
          builder: (context, box) => Semantics(
            label: [
              for (final d in widget.days)
                if (d.count.bytes > 0) spoken(d),
            ].join('. '),
            child: MouseRegion(
              onHover: (event) => _choose(event.localPosition.dx, box.maxWidth),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (event) =>
                    _choose(event.localPosition.dx, box.maxWidth),
                onHorizontalDragUpdate: (event) =>
                    _choose(event.localPosition.dx, box.maxWidth),
                child: CustomPaint(
                  size: Size(box.maxWidth, _height),
                  painter: _DayPainter(
                    counts: [for (final d in widget.days) d.count],
                    top: top,
                    chosen: _chosen,
                    received: colors.received,
                    sent: colors.sent,
                    line: theme.colorScheme.outlineVariant,
                    mark: theme.colorScheme.onSurface.withValues(alpha: .08),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (final d in [widget.days.first, widget.days.last])
              Text(
                dates.formatShortMonthDay(d.day),
                style: theme.textTheme.labelSmall,
              ),
          ],
        ),
      ],
    );
  }
}

class _DayPainter extends CustomPainter {
  const _DayPainter({
    required this.counts,
    required this.top,
    required this.chosen,
    required this.received,
    required this.sent,
    required this.line,
    required this.mark,
  });

  final List<TrafficCount> counts;
  final int top;
  final int chosen;
  final Color received;
  final Color sent;
  final Color line;
  final Color mark;

  @override
  void paint(Canvas canvas, Size size) {
    final step = size.width / counts.length;
    final width = math.min(24.0, math.max(2.0, step - 2));
    canvas.drawRect(
      Rect.fromLTWH(chosen * step, 0, step, size.height),
      Paint()..color = mark,
    );
    const radius = Radius.circular(4);
    for (final (i, count) in counts.indexed) {
      if (count.bytes == 0 || top == 0) continue;
      final left = i * step + (step - width) / 2;
      final below = count.received / top * size.height;
      final above = count.sent / top * size.height;
      // A gap between the two keeps them apart without color.
      final gap = below > 3 && above > 3 ? 2.0 : 0.0;
      if (below > 0) {
        canvas.drawRRect(
          RRect.fromRectAndCorners(
            Rect.fromLTRB(
              left,
              size.height - math.max(1, below - gap),
              left + width,
              size.height,
            ),
            topLeft: above > 0 ? Radius.zero : radius,
            topRight: above > 0 ? Radius.zero : radius,
          ),
          Paint()..color = received,
        );
      }
      if (above > 0) {
        canvas.drawRRect(
          RRect.fromRectAndCorners(
            Rect.fromLTRB(
              left,
              size.height - below - math.max(1, above),
              left + width,
              size.height - below,
            ),
            topLeft: radius,
            topRight: radius,
          ),
          Paint()..color = sent,
        );
      }
    }
    canvas.drawLine(
      Offset(0, size.height),
      Offset(size.width, size.height),
      Paint()..color = line,
    );
  }

  @override
  bool shouldRepaint(_DayPainter old) => true;
}

class _Bars extends StatelessWidget {
  const _Bars({required this.rows});

  final List<({IconData icon, String label, TrafficCount count})> rows;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = _colors(context);
    final sorted = [...rows]
      ..sort((a, b) => b.count.bytes.compareTo(a.count.bytes));
    final top = math.max(1, sorted.first.count.bytes);
    return Column(
      spacing: 14,
      children: [
        for (final (:icon, :label, :count) in sorted)
          MergeSemantics(
            child: Row(
              children: [
                Icon(icon, size: 22, color: theme.colorScheme.onSurfaceVariant),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 4,
                    children: [
                      Row(
                        children: [
                          Expanded(child: Text(label)),
                          Text(
                            fileSizeText(count.bytes),
                            style: theme.textTheme.titleSmall,
                          ),
                        ],
                      ),
                      FractionallySizedBox(
                        widthFactor: math.max(.01, count.bytes / top),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: SizedBox(
                            height: 6,
                            child: Row(
                              spacing: count.sent > 0 && count.received > 0
                                  ? 2
                                  : 0,
                              children: [
                                for (final (bytes, color) in [
                                  (count.received, colors.received),
                                  (count.sent, colors.sent),
                                ])
                                  if (bytes > 0)
                                    Expanded(
                                      flex: math.max(
                                        1,
                                        bytes * 1000 ~/ count.bytes,
                                      ),
                                      child: ColoredBox(
                                        color: color,
                                        child: const SizedBox.expand(),
                                      ),
                                    ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Text(
                        [
                          '↓ ${fileSizeText(count.received)}',
                          '↑ ${fileSizeText(count.sent)}',
                          if (count.items > 0)
                            strings.trafficItems(count.items),
                        ].join(' · '),
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
