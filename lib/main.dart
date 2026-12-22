import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'config.dart';
import 'downloads.dart';
import 'screens/home_screen.dart';
import 'screens/setup_screen.dart';
import 'storage.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await Storage.init();
  await Downloads.instance.init();
  runApp(const SimpleTvApp());
}

/// Draws every screen as a TV screen (720 units tall) and scales it to
/// fit whatever it's running on: tablet, computer window, TV, or a phone
/// turned sideways. Upright phones use their own layout instead.
class TvCanvas extends StatelessWidget {
  final Widget child;
  const TvCanvas({super.key, required this.child});

  static const double tvHeight = 720;
  static const double minWidth = 1100;

  /// How many full-screen players are open. While one is, the screen is
  /// used at its real size: video and its touch controls need that.
  static final ValueNotifier<int> players = ValueNotifier(0);

  /// Call from a player's initState / dispose.
  static void playerOpened() => WidgetsBinding.instance.addPostFrameCallback((_) => players.value++);
  static void playerClosed() => WidgetsBinding.instance.addPostFrameCallback((_) => players.value = players.value > 0 ? players.value - 1 : 0);

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(valueListenable: players, builder: (context, open, _) => _scaled(context, open > 0));
  }

  // Keeps the app's screens (and the list of screens you came through) alive
  // when switching between TV-size and full-size, e.g. opening / closing a
  // video or turning a phone. Without it, Back after a video went home.
  static final GlobalKey _keep = GlobalKey(debugLabel: 'screens');

  Widget _scaled(BuildContext context, bool fullScreen) {
    final child = KeyedSubtree(key: _keep, child: this.child);
    return LayoutBuilder(builder: (context, box) {
      if (box.maxWidth <= 0 || box.maxHeight <= 0 || !box.maxWidth.isFinite || !box.maxHeight.isFinite) return child;
      // A phone held upright gets its own phone layout (no scaling), and a
      // playing video gets the real screen.
      // Phones / tablets: a playing video gets the real screen (bigger touch
      // buttons). TVs (remote in use) keep one layout the whole time: switching
      // made the whole app redraw on Back (lag), and moved the video around.
      final remote = FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
      if (box.maxHeight > box.maxWidth || (fullScreen && !remote)) return child;
      final mq = MediaQuery.of(context);
      // Keep the screen's shape (no black bars on wide screens), but never
      // narrower than a TV layout needs.
      var w = tvHeight * box.maxWidth / box.maxHeight;
      if (w < minWidth) w = minWidth;
      final scale = box.maxWidth / w < box.maxHeight / tvHeight ? box.maxWidth / w : box.maxHeight / tvHeight;
      final inv = 1 / scale;
      return ColoredBox(
        color: AppColors.bgDeep,
        child: Center(
          child: SizedBox(
            width: w * scale,
            height: tvHeight * scale,
            child: FittedBox(
              fit: BoxFit.fill,
              child: SizedBox(
                width: w,
                height: tvHeight,
                child: MediaQuery(
                  data: mq.copyWith(
                    size: Size(w, tvHeight),
                    padding: mq.padding * inv,
                    viewPadding: mq.viewPadding * inv,
                    viewInsets: mq.viewInsets * inv,
                    devicePixelRatio: mq.devicePixelRatio * scale,
                  ),
                  child: child,
                ),
              ),
            ),
          ),
        ),
      );
    });
  }
}

class _DragEverywhere extends MaterialScrollBehavior {
  const _DragEverywhere();
  @override
  Set<PointerDeviceKind> get dragDevices => {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
      };
}

class SimpleTvApp extends StatelessWidget {
  const SimpleTvApp({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: AppColors.accent,
      brightness: Brightness.dark,
    ).copyWith(
      primary: const Color(0xFF3D7BE0),
      onPrimary: Colors.white,
      surface: AppColors.surface,
      onSurface: AppColors.text,
      surfaceContainerHigh: const Color(0xFF123F80),
      surfaceContainerHighest: const Color(0xFF1C478C),
    );

    return MaterialApp(
        // TV remotes: the centre "OK" button acts like Enter.
        shortcuts: <ShortcutActivator, Intent>{
          ...WidgetsApp.defaultShortcuts,
          const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
        },
        title: kAppName,
        // Same TV screens on every device.
        builder: (context, child) => TvCanvas(child: child ?? const SizedBox.shrink()),
        // Lets lists be dragged with a mouse too (Windows / Mac / Linux).
        scrollBehavior: const _DragEverywhere(),
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: scheme,
          scaffoldBackgroundColor: AppColors.bg,
          focusColor: Colors.white24,
          appBarTheme: const AppBarTheme(backgroundColor: AppColors.bgDeep, foregroundColor: Colors.white, elevation: 0, scrolledUnderElevation: 0),
          bottomSheetTheme: const BottomSheetThemeData(backgroundColor: Color(0xFF123F80)),
          // Quick, light screen changes (a short fade) instead of the slower
          // zoom: feels snappier with a remote and costs the TV box less.
          pageTransitionsTheme: const PageTransitionsTheme(builders: {
            TargetPlatform.android: _QuickFade(),
            TargetPlatform.iOS: _QuickFade(),
            TargetPlatform.linux: _QuickFade(),
            TargetPlatform.windows: _QuickFade(),
            TargetPlatform.macOS: _QuickFade(),
          }),
          // Pop-ups sit at the top so the on-screen keyboard can't cover them (TVs).
          dialogTheme: const DialogThemeData(alignment: Alignment.topCenter),
          // Remote: the button you're on turns white with a gold edge, so it's
          // easy to see (the default glow was almost invisible on a TV).
          textButtonTheme: TextButtonThemeData(style: remoteFocus(const ButtonStyle())),
          iconButtonTheme: IconButtonThemeData(style: remoteFocus(const ButtonStyle())),
          filledButtonTheme: FilledButtonThemeData(
            style: remoteFocus(FilledButton.styleFrom(
              backgroundColor: const Color(0xFF3D7BE0),
              foregroundColor: Colors.white,
              textStyle: const TextStyle(fontWeight: FontWeight.w700, letterSpacing: 0.5),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6), side: const BorderSide(color: AppColors.accentLight)),
            )),
          ),
          outlinedButtonTheme: OutlinedButtonThemeData(
            style: remoteFocus(OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: const BorderSide(color: AppColors.accentLight),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
            )),
          ),
          inputDecorationTheme: InputDecorationTheme(
            filled: true,
            fillColor: AppColors.bgDeep,
            hintStyle: const TextStyle(color: AppColors.muted),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: AppColors.border)),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: AppColors.border)),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: const BorderSide(color: Colors.white, width: 2)),
          ),
          listTileTheme: const ListTileThemeData(textColor: AppColors.text, iconColor: AppColors.muted),
          progressIndicatorTheme: const ProgressIndicatorThemeData(color: Colors.white),
        ),
        home: Storage.isSetUp ? const HomeScreen() : const SetupScreen(),
    );
  }
}


/// Adds a strong "you are here" look for TV remotes to a button style.
ButtonStyle remoteFocus(ButtonStyle base) {
  bool f(Set<WidgetState> s) => s.contains(WidgetState.focused);
  return base.copyWith(
    backgroundColor: WidgetStateProperty.resolveWith((s) => f(s) ? Colors.white : base.backgroundColor?.resolve(s)),
    foregroundColor: WidgetStateProperty.resolveWith((s) => f(s) ? AppColors.selectedText : base.foregroundColor?.resolve(s)),
    iconColor: WidgetStateProperty.resolveWith((s) => f(s) ? AppColors.selectedText : base.iconColor?.resolve(s)),
    side: WidgetStateProperty.resolveWith((s) => f(s) ? const BorderSide(color: AppColors.gold, width: 3) : base.side?.resolve(s)),
  );
}


class _QuickFade extends PageTransitionsBuilder {
  const _QuickFade();

  // Newer Flutter asks the transition how long it takes.
  Duration get transitionDuration => const Duration(milliseconds: 140);
  Duration get reverseTransitionDuration => const Duration(milliseconds: 120);

  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    return FadeTransition(opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut), child: child);
  }
}
