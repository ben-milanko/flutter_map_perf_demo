import 'dart:io' as io;

/// Terminates the process. Used by the headless auto-runner so a single
/// `flutter run` invocation exits cleanly once all scenarios are measured.
void exitApp() => io.exit(0);
