import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twopchat_preview/l10n/app_localizations.dart';
import 'package:twopchat_preview/theme/twopchat_theme.dart';
import 'package:twopchat_preview/wallpaper/chat_wallpapers.dart';
import 'package:twopchat_preview/wallpaper/wallpaper_page.dart';

class _Wallpapers extends Fake implements ChatWallpapers {}

void main() {
  testWidgets('wallpaper preview scrolls above both actions on a short phone', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 480);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        theme: twopchatTheme(Brightness.light),
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.3)),
          child: child!,
        ),
        home: WallpaperPage(
          wallpapers: _Wallpapers(),
          peer: 'test',
          initial: const ChatWallpaper(),
          picture: Future.value(null),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('wallpaper-me')).hitTestable(),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('wallpaper-both')).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
