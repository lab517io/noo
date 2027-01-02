import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unix_single_instance/unix_single_instance.dart';
import 'package:window_manager/window_manager.dart';
import 'package:windows_single_instance/windows_single_instance.dart';
import 'app.dart';
import 'core/constants/app_constants.dart';
import 'core/utils/app_log.dart';
import 'core/constants/fonts.dart';
import 'core/utils/install_source.dart';
import 'data/services/audio/old_whisper_models.dart';
import 'data/services/update_service.dart';
import 'platform/app_registration.dart';
import 'platform/windows_update_apply.dart';
import 'platform/playback_proxy.dart';
import 'platform/window_state.dart';
import 'presentation/providers/providers.dart';
import 'presentation/providers/settings_provider.dart';
import 'presentation/widgets/task_editor/resilient_clipboard_service.dart';
import 'presentation/widgets/window_title_bar.dart';

void main(List<String> args) async {
  // A noo.exe started by an older one to finish a portable Windows update
  // (UpdateService.launchAfterExit). Before the binding, the single-instance
  // check and everything else: it copies files and exits, and the window is
  // only shown on the first frame, which never comes.
  if (args.isNotEmpty && args.first == UpdateService.applyUpdateFlag) {
    exit(await applyWindowsUpdate(args.sublist(1)));
  }

  WidgetsFlutterBinding.ensureInitialized();

  // First, so that whatever goes wrong from here on is in Help → Logs →
  // App Log, not only on a console nobody launched the app from.
  AppLog.instance.install();
  unawaited(PackageInfo.fromPlatform().then(
    (info) => AppLog.instance.info(
        '${AppConstants.appName} ${info.version}, ${Platform.localeName}'),
    onError: (Object _) {},
  ));

  _registerBundledFontLicences();
  unawaited(deleteOldWhisperModels());

  final isDesktop = Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  // Before anything can touch GLib: audio playback goes through a loopback
  // HTTP server, and GStreamer would otherwise route it via the desktop proxy.
  bypassProxyForLocalPlayback();

  // On desktop, intercept the window-close button so the app can run its
  // shutdown sequence (finalize tracking, autosync on exit) before quitting.
  // The actual close is performed by NooApp's WindowListener via destroy().
  if (isDesktop) {
    await windowManager.ensureInitialized();

    // Single-instance enforcement (on by default; Preferences → Behavior). Read the
    // flag straight from SharedPreferences: the settings provider isn't wired up
    // this early, and we must decide before ever showing a second window.
    final prefs = await SharedPreferences.getInstance();
    final singleInstance = prefs.getBool(SettingsKeys.singleInstance) ?? true;
    if (singleInstance) {
      await _enforceSingleInstance(args);
    }

    await windowManager.setPreventClose(true);

    // Hide the OS title bar where the app draws its own (Windows/Linux): the
    // menu, window title and caption buttons then share one strip instead of
    // stacking the menu under a native bar. The native frame — and with it the
    // resize borders — survives on Windows; on Linux the decorations go away
    // entirely, so app.dart adds its own resize edges there.
    //
    // Unless the user asked for the desktop's own frame (Preferences →
    // Appearance → Window). Read here, before the window is shown, so it
    // opens with the right frame; a later change is applied by NooApp.
    await applySystemTitleBar(
        prefs.getBool(SettingsKeys.useSystemTitleBar) ?? false);

    // Put the window back where it was last time. After the title-bar style,
    // which itself resizes the frame, and before the first frame is drawn.
    await WindowStateStore.restore();
  }

  // The cipher library needs no setup here. package:sqlite3 3.x resolves its
  // native library through a Dart build hook, and `hooks.user_defines.sqlite3`
  // in pubspec.yaml compiles SQLite3 Multiple Ciphers (SQLCipher 4 format) for
  // every platform — so the cipher symbols are the only sqlite3 symbols in the
  // bundle and there is no plain-libsqlite3 fallback left to guard against.
  // database.dart still checks the engine before keying
  // (sqlcipherCompatibleEngine), which is what catches a misconfigured build.

  // Before any editor exists: flutter_quill probes the clipboard for rich
  // content before falling back to plain text, and an exception from one of
  // those probes takes the whole paste down with it. See
  // ResilientClipboardService.
  installResilientClipboardService();

  // Register app in system application list (best-effort, non-blocking)
  registerApp();

  // The setup program or bundle a previous update ran from, now done with.
  if (Platform.isWindows) unawaited(UpdateService.cleanStaleDownloads());

  // Before the first frame: the menus read it synchronously.
  await InstallSource.load();

  // Parse command line arguments for database path
  String? initialDbPath;
  if (args.isNotEmpty) {
    final path = args.first;
    // Check if file exists or parent directory exists (for new databases)
    final file = File(path);
    final parentDir = file.parent;
    if (await file.exists() || await parentDir.exists()) {
      initialDbPath = path;
    }
  }

  // Create provider container with overrides if needed
  final container = ProviderContainer(
    overrides: [
      if (initialDbPath != null)
        initialDatabasePathProvider.overrideWithValue(initialDbPath),
    ],
  );

  // Database initialization is handled by StartupScreen
  // to allow for password prompts

  runApp(
    UncontrolledProviderScope(container: container, child: const NooApp()),
  );
}

/// Enforce a single running instance on desktop.
///
/// Windows and Unix (Linux/macOS) use different plugins, but the behavior is
/// the same: a second launch forwards its args to the already-running process
/// and then exits, and the running process surfaces its window. Both plugins
/// exit the duplicate themselves; on Unix we also guard on the return value.
Future<void> _enforceSingleInstance(List<String> args) async {
  const identifier = 'io_lab517_noo';

  if (Platform.isWindows) {
    // The plugin forwards args over a named pipe, brings the primary window to
    // front natively, and exits the duplicate. onSecondWindow additionally
    // restores/focuses via window_manager (covers a minimized window).
    await WindowsSingleInstance.ensureSingleInstance(
      args,
      identifier,
      onSecondWindow: (_) => _bringWindowToFront(),
    );
    return;
  }

  // Linux + macOS: unix-domain socket. Returns false for a duplicate (which it
  // also exits internally); the guard is belt-and-suspenders. This plugin does
  // not raise the window itself, so the primary does it from the callback.
  final isPrimary = await unixSingleInstance(
    args,
    (_) => _bringWindowToFront(),
  );
  if (!isPrimary) exit(0);
}

/// Restore and focus this (primary) instance's window when a second launch
/// hands off to it. Each step is best-effort so a platform that doesn't support
/// one of them still surfaces the window as far as it can.
Future<void> _bringWindowToFront() async {
  try {
    if (await windowManager.isMinimized()) {
      await windowManager.restore();
    }
    await windowManager.show();
    await windowManager.focus();
  } catch (_) {
    // Never let a focus attempt crash the running instance.
  }
}

/// Hands the bundled fonts' licences to Flutter's licence list, where
/// Help → About shows them.
///
/// The OFL asks that it travel with the font wherever the font goes, and an
/// app binary is one of those places — a licence sitting only in the source
/// tree does not reach anyone running the app.
void _registerBundledFontLicences() {
  LicenseRegistry.addLicense(() async* {
    for (final family in kBundledFonts) {
      final file = 'assets/fonts/OFL-${family.replaceAll(' ', '')}.txt';
      yield LicenseEntryWithLineBreaks([
        family,
      ], await rootBundle.loadString(file));
    }
  });
}
