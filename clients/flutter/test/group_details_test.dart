import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/groups/group_details_page.dart';
import 'package:twopchat_preview/groups/group_models.dart';
import 'package:twopchat_preview/groups/groups.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/messenger/messenger_hub.dart';

class _Groups extends Fake implements Groups {
  _Groups(this.json);

  final Json json;
  final actions = <(String, Json)>[];

  @override
  bool get receipts => true;

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}

  @override
  Stream<String> get changed => const Stream.empty();

  @override
  Future<GroupDetails> details(String group) async => GroupDetails(json);

  @override
  Future<Uint8List?> picture(
    String group,
    String mark, {
    bool wallpaper = false,
  }) async => null;

  @override
  Future<({List<GroupPost> posts, bool more})> posts(
    String group, {
    String before = '',
    int limit = 40,
  }) async => (posts: const <GroupPost>[], more: false);

  @override
  Future<String> run(
    String group,
    String action, [
    Json args = const {},
  ]) async {
    actions.add((action, args));
    return '';
  }

  @override
  String nameOf(String fingerprint, String inGroup) => inGroup;
}

class _Hub extends Fake implements MessengerHub {
  _Hub(this.groups);

  @override
  final Groups groups;

  @override
  HubThread? thread(String fingerprint) => null;
}

Json _details({
  String about = '',
  String state = 'active',
  bool admin = true,
  bool muted = false,
}) => {
  'id': 'group',
  'title': 'Weekend hikers',
  'members': 2,
  'state': state,
  'role': admin ? 'OWNER' : 'MEMBER',
  'muted': muted,
  'about': about,
  'canInvite': admin,
  'canInfo': admin,
  'people': [
    {'fingerprint': 'a', 'name': 'Anna', 'role': 'OWNER', 'me': admin},
    {'fingerprint': 'b', 'name': 'Boris', 'role': 'MEMBER', 'me': !admin},
  ],
};

Future<_Groups> _open(
  WidgetTester tester,
  Json details, {
  Size size = const Size(400, 800),
  double textScale = 1,
  Locale locale = const Locale('en'),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearAllTestValues);
  final groups = _Groups(details);
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      home: GroupDetailsPage(hub: _Hub(groups), group: 'group'),
    ),
  );
  await tester.pumpAndSettle();
  return groups;
}

Finder _key(String key) => find.byKey(ValueKey(key));

void main() {
  testWidgets('main actions and members are on the profile itself', (
    tester,
  ) async {
    await _open(tester, _details());
    final tops = {
      for (final key in [
        'group-add',
        'group-mute',
        'group-wallpaper',
        'group-open-settings',
      ])
        tester.getTopLeft(_key(key)).dy,
    };
    expect(tops, hasLength(1));
    expect(_key('group-edit'), findsOneWidget);
    expect(_key('person-b'), findsOneWidget);
    await tester.tap(_key('group-open-settings'));
    await tester.pumpAndSettle();
    expect(_key('group-settings-connections'), findsOneWidget);
  });

  for (final muted in [false, true]) {
    testWidgets('the sound button turns mute ${muted ? 'off' : 'on'}', (
      tester,
    ) async {
      final groups = await _open(tester, _details(muted: muted));
      await tester.tap(_key('group-mute'));
      await tester.pumpAndSettle();
      final (action, args) = groups.actions.single;
      expect(action, 'mute');
      expect(args, {'on': !muted});
    });
  }

  testWidgets('the owner names a successor', (tester) async {
    final groups = await _open(tester, _details());
    await tester.tap(_key('group-open-settings'));
    await tester.pumpAndSettle();
    await tester.tap(_key('group-settings-successor'));
    await tester.pumpAndSettle();
    expect(_key('successor-a'), findsNothing);
    await tester.tap(_key('successor-b'));
    await tester.pump();
    await tester.ensureVisible(_key('successor-days-90'));
    await tester.tap(_key('successor-days-90'));
    await tester.pump();
    await tester.tap(_key('successor-save'));
    await tester.pumpAndSettle();
    expect(groups.actions.single.$1, 'successor');
    expect(groups.actions.single.$2, {'peer': 'b', 'days': 90});
  });

  testWidgets('the successor takes over when the time has come', (
    tester,
  ) async {
    Json heir(Duration left, {bool ready = false}) => {
      ..._details(admin: false),
      'successor': {
        'fingerprint': 'b',
        'name': 'Boris',
        'me': true,
        'days': 30,
        'from': DateTime.now().add(left).millisecondsSinceEpoch,
        'ready': ready,
      },
    };
    await _open(tester, heir(const Duration(days: 20)));
    expect(_key('group-successor-soon'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await _open(tester, heir(const Duration(days: 3)));
    expect(_key('group-successor-soon'), findsOneWidget);
    expect(_key('group-claim'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    final groups = await _open(
      tester,
      heir(const Duration(days: -1), ready: true),
    );
    await tester.tap(_key('group-claim'));
    await tester.pumpAndSettle();
    expect(groups.actions, isEmpty);
    await tester.tap(find.byType(FilledButton).last);
    await tester.pumpAndSettle();
    expect(groups.actions.single.$1, 'claim');
  });

  testWidgets('a member sees only what they may do', (tester) async {
    await _open(tester, _details(admin: false));
    expect(_key('group-add'), findsNothing);
    expect(_key('group-edit'), findsNothing);
    expect(_key('group-mute'), findsOneWidget);
    expect(_key('group-open-settings'), findsOneWidget);
  });

  testWidgets('a long description opens and closes', (tester) async {
    await _open(
      tester,
      _details(about: 'Long description. ' * 40),
      size: const Size(400, 2000),
    );
    final closed = tester.getSize(_key('group-about')).height;
    await tester.tap(find.byIcon(Icons.expand_more_rounded));
    await tester.pumpAndSettle();
    expect(tester.getSize(_key('group-about')).height, greaterThan(closed));
    await tester.tap(find.byIcon(Icons.expand_less_rounded));
    await tester.pumpAndSettle();
    expect(tester.getSize(_key('group-about')).height, closed);
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('fits a narrow window with large text in $locale', (
      tester,
    ) async {
      await _open(
        tester,
        _details(about: 'Every Saturday'),
        size: const Size(320, 640),
        textScale: 2,
        locale: locale,
      );
      expect(tester.takeException(), isNull);
      expect(
        tester.getTopLeft(_key('group-wallpaper')).dy,
        greaterThan(tester.getTopLeft(_key('group-add')).dy),
      );
    });
  }
}
