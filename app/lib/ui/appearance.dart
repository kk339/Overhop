/// Runtime appearance state: theme mode (system / light / dark) and accent
/// colour presets (Oink UI style).
///
/// Layering (spec §8.1): `ui/**` imports only `package:flutter/*` and sibling
/// `ui/**`; never `dart:io` / `lanlink_core` / `lanlink_store`.
library;

import 'package:flutter/material.dart';

/// Supported brand accent presets selectable in 「设置 → 外观」.
enum LanlinkAccent {
  /// Default restrained brand blue (matches original `kSeedColor`).
  blue('克制蓝', Color(0xFF3B6EF6)),

  /// Oink UI default soft rose-pink.
  pink('Oink 柔粉', Color(0xFFE64980)),

  /// Warm coral-orange.
  orange('暖橙', Color(0xFFEA6A32)),

  /// Calm studio violet.
  violet('紫罗兰', Color(0xFF7C5CFF)),

  /// Muted amber gold.
  amber('琥珀', Color(0xFFD98218));

  const LanlinkAccent(this.label, this.color);

  /// Localised display name shown in 「设置 → 外观」.
  final String label;

  /// Primary seed colour for this accent.
  final Color color;
}

/// Holds the active [ThemeMode] and [LanlinkAccent] for the app.
///
/// Uses a shared [instance] fallback so widget tests that mount `ShellPage`
/// directly (without `LanlinkApp`) still read valid defaults and stay green.
class AppearanceController extends ChangeNotifier {
  /// Creates an appearance controller.
  AppearanceController({
    ThemeMode initialThemeMode = ThemeMode.system,
    LanlinkAccent initialAccent = LanlinkAccent.blue,
  })  : _themeMode = initialThemeMode,
        _accent = initialAccent;

  /// App-wide default instance wired by `LanlinkApp`.
  static final AppearanceController instance = AppearanceController();

  ThemeMode _themeMode;
  LanlinkAccent _accent;

  /// Active theme mode (`system` / `light` / `dark`).
  ThemeMode get themeMode => _themeMode;

  /// Active brand accent preset.
  LanlinkAccent get accent => _accent;

  /// Updates [themeMode] and notifies listeners if changed.
  void setThemeMode(ThemeMode mode) {
    if (_themeMode == mode) {
      return;
    }
    _themeMode = mode;
    notifyListeners();
  }

  /// Updates [accent] and notifies listeners if changed.
  void setAccent(LanlinkAccent next) {
    if (_accent == next) {
      return;
    }
    _accent = next;
    notifyListeners();
  }
}

/// Exposes [AppearanceController] to the widget tree.
class AppearanceScope extends InheritedNotifier<AppearanceController> {
  /// Wraps [child] with [controller].
  const AppearanceScope({
    super.key,
    required AppearanceController controller,
    required super.child,
  }) : super(notifier: controller);

  /// Returns the nearest [AppearanceController], falling back to
  /// [AppearanceController.instance] when mounted inside bare test harnesses.
  static AppearanceController of(BuildContext context) {
    final AppearanceScope? scope =
        context.dependOnInheritedWidgetOfExactType<AppearanceScope>();
    return scope?.notifier ?? AppearanceController.instance;
  }
}
