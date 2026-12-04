/// Chooses the concrete [AppDeps] for the current platform.
///
/// On native (desktop/VM) `dart.library.io` exists -> the real adapters are
/// compiled. On Web it does not -> the stub is compiled and **the native
/// imports are never even parsed**, which is what lets the app build for Web at
/// all (neither `lanlink_core` nor `lanlink_store` is web-safe).
///
/// Both branches export the same top-level symbol:
/// `Future<AppDeps> createAppDeps()` (spec §3.4).
library;

export 'create_deps_stub.dart' if (dart.library.io) 'create_deps_native.dart';
