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

  /// Parses a stored wire name (`blue` / `pink` / `orange` / `violet` / `amber`).
  static LanlinkAccent fromWire(String? wire) {
    for (final LanlinkAccent preset in LanlinkAccent.values) {
      if (preset.name == wire) {
        return preset;
      }
    }
    return LanlinkAccent.blue;
  }
}

/// Converts [ThemeMode] to its persisted wire string (`system`/`light`/`dark`).
String themeModeToWire(ThemeMode mode) => mode.name;

/// Parses a persisted [ThemeMode] wire string, falling back to [ThemeMode.system].
ThemeMode themeModeFromWire(String? wire) => switch (wire) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };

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
  void Function(String themeMode, String accent)? _onPersist;

  /// Active theme mode (`system` / `light` / `dark`).
  ThemeMode get themeMode => _themeMode;

  /// Active brand accent preset.
  LanlinkAccent get accent => _accent;

  /// Attaches (or detaches when `null`) a persistence callback invoked on user
  /// edits to [themeMode] or [accent].
  void attachPersistence(
    void Function(String themeMode, String accent)? onPersist,
  ) {
    _onPersist = onPersist;
  }

  /// Hydrates from persisted settings without firing [_onPersist].
  void hydrateFromWire({required String themeMode, required String accent}) {
    final ThemeMode nextMode = themeModeFromWire(themeMode);
    final LanlinkAccent nextAccent = LanlinkAccent.fromWire(accent);
    if (_themeMode == nextMode && _accent == nextAccent) {
      return;
    }
    _themeMode = nextMode;
    _accent = nextAccent;
    notifyListeners();
  }

  /// Updates [themeMode] and notifies listeners if changed.
  void setThemeMode(ThemeMode mode) {
    if (_themeMode == mode) {
      return;
    }
    _themeMode = mode;
    notifyListeners();
    _onPersist?.call(themeModeToWire(_themeMode), _accent.name);
  }

  /// Updates [accent] and notifies listeners if changed.
  void setAccent(LanlinkAccent next) {
    if (_accent == next) {
      return;
    }
    _accent = next;
    notifyListeners();
    _onPersist?.call(themeModeToWire(_themeMode), _accent.name);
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
