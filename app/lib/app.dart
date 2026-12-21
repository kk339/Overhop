/// The root widget (spec §2): `AppScope → AppearanceScope → MaterialApp → ShellPage`.
///
/// **T05 (final wiring):** [AppScope] wraps [MaterialApp] from the **outside**,
/// so every screen can read the wired [AppDeps] through `context.deps` —
/// including pages pushed by `Navigator` (which are siblings of [MaterialApp]'s
/// `home`, not descendants of it).
library;

import 'package:flutter/material.dart';

import 'app_info.dart';
import 'bootstrap/app_deps.dart';
import 'ui/appearance.dart';
import 'ui/localization.dart';
import 'ui/scope.dart';
import 'ui/shell/shell_page.dart';
import 'ui/theme.dart';

/// The lanlink application root.
class LanlinkApp extends StatelessWidget {
  /// Creates the app around the wired [deps].
  const LanlinkApp({super.key, required this.deps});

  /// The wired ports and configuration.
  final AppDeps deps;

  @override
  Widget build(BuildContext context) {
    final AppearanceController appearance = AppearanceController.instance;
    return AppScope(
      deps: deps,
      child: AppearanceScope(
        controller: appearance,
        child: ListenableBuilder(
          listenable: appearance,
          builder: (BuildContext context, Widget? _) {
            final Color seed = appearance.accent.color;
            return MaterialApp(
              title: kAppName,
              debugShowCheckedModeBanner: false,
              localizationsDelegates: kLanlinkLocalizationsDelegates,
              supportedLocales: kLanlinkSupportedLocales,
              locale: kLanlinkLocale,
              theme: buildLightTheme(seedColor: seed),
              darkTheme: buildDarkTheme(seedColor: seed),
              themeMode: appearance.themeMode,
              themeAnimationDuration: kMotionBase,
              themeAnimationCurve: kCurveOutExpo,
              home: const ShellPage(),
            );
          },
        ),
      ),
    );
  }
}
