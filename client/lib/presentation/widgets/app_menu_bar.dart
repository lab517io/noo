import 'dart:async';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import '../../core/utils/byte_format.dart';
import '../../core/constants/app_constants.dart';
import '../../core/theme/noo_chrome.dart';
import '../../core/utils/install_source.dart';
import '../../core/utils/file_picker_options.dart';
import '../../core/utils/platform_info.dart';
import '../../core/utils/save_dialog.dart';
import '../../core/utils/share_utils.dart';
import '../../core/utils/zip_host_os.dart';
import '../../data/database/database.dart';
import '../../data/services/database_manager.dart';
import '../../data/services/obsidian_export_service.dart';
import '../../data/services/obsidian_import_service.dart';
import '../../data/services/sync_service.dart';
import '../../data/services/test_data_generator.dart';
import '../../domain/entities/time_line.dart';
import '../../domain/entities/time_record.dart';
import '../providers/providers.dart';
import '../providers/settings_provider.dart';
import 'search/search_dialog.dart';
import 'dialogs/about_dialog.dart';
import 'dialogs/history_viewer_dialog.dart';
import 'dialogs/password_dialog.dart';
import 'dialogs/publish_dialog.dart';
import 'bookmark_actions.dart';
import '../providers/bookmark_provider.dart';
import 'dialogs/p2p_sync_dialog.dart';
import 'dialogs/preferences_dialog.dart';
import 'dialogs/app_log_dialog.dart';
import 'dialogs/sync_log_dialog.dart';
import 'dialogs/sync_progress_dialog.dart';
import 'dialogs/time_report_dialog.dart';
import 'dialogs/update_dialog.dart';
import 'time_tracking/timeline_dialog.dart';
import 'window_title_bar.dart';
import '../../l10n/l10n.dart';

/// User's answer to the sync-on-exit prompt.
enum _ExitSyncChoice {
  /// Sync pending changes, then close.
  sync,

  /// Close without syncing.
  discard,

  /// Abort the close and keep the app open.
  cancel,
}

/// Navigator key for the app's root navigator, wired into [MaterialApp] in
/// `app.dart`. Lets code without a live `BuildContext` — notably the OS
/// window-close handler — still surface dialogs (e.g. the exit-sync prompt).
final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();

/// Main application menu bar
class AppMenuBar extends ConsumerWidget {
  final Widget child;

  const AppMenuBar({
    super.key,
    required this.child,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Rebuilt when the frame preference changes, so the menu moves into or
    // out of the app-drawn strip as the window frame is swapped.
    ref.watch(settingsProvider.select((s) => s.useSystemTitleBar));
    // macOS draws no menu inside the window: the same commands live in the
    // system menu bar, installed by [MacosMenuBar] from `app.dart` so they are
    // there before any database is open and stay there in a narrow window.
    if (usesPlatformMenuBar) return child;

    final themeMode = ref.watch(themeModeProvider);
    final menuBar = MenuBar(
      children: [
        // File menu
        SubmenuButton(
          menuChildren: [
            MenuItemButton(
              onPressed: () => openDatabase(context, ref),
              shortcut: const SingleActivator(LogicalKeyboardKey.keyO, control: true),
              child: Text(context.l10n.appMenuOpen),
            ),
            MenuItemButton(
              onPressed: () => newDatabase(context, ref),
              child: Text(context.l10n.appMenuNewDatabase),
            ),
            const Divider(),
            MenuItemButton(
              onPressed: () => exportObsidian(context, ref),
              shortcut: const SingleActivator(LogicalKeyboardKey.keyE, control: true),
              child: Text(context.l10n.appMenuExportObsidian),
            ),
            MenuItemButton(
              onPressed: () => importObsidian(context, ref),
              child: Text(context.l10n.appMenuImportObsidian),
            ),
            const Divider(),
            MenuItemButton(
              onPressed: () => exitApp(context, ref),
              shortcut: const SingleActivator(LogicalKeyboardKey.keyQ, control: true),
              child: Text(context.l10n.appMenuExit),
            ),
          ],
          child: Text(context.l10n.appMenuFile),
        ),

        // View menu
        SubmenuButton(
          menuChildren: [
            MenuItemButton(
              onPressed: () => showSearchDialog(context),
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyF, control: true, shift: true,
              ),
              child: Text(context.l10n.appMenuFind),
            ),
            const Divider(),
            // Theme submenu
            SubmenuButton(
              menuChildren: [
                MenuItemButton(
                  onPressed: () => ref.read(settingsProvider.notifier).setThemeMode(ThemeMode.system),
                  leadingIcon: themeMode == ThemeMode.system
                      ? const Icon(Icons.check, size: 18)
                      : const SizedBox(width: 18),
                  child: Text(context.l10n.appThemeSystem),
                ),
                MenuItemButton(
                  onPressed: () => ref.read(settingsProvider.notifier).setThemeMode(ThemeMode.light),
                  leadingIcon: themeMode == ThemeMode.light
                      ? const Icon(Icons.check, size: 18)
                      : const SizedBox(width: 18),
                  child: Text(context.l10n.appThemeLight),
                ),
                MenuItemButton(
                  onPressed: () => ref.read(settingsProvider.notifier).setThemeMode(ThemeMode.dark),
                  leadingIcon: themeMode == ThemeMode.dark
                      ? const Icon(Icons.check, size: 18)
                      : const SizedBox(width: 18),
                  child: Text(context.l10n.appThemeDark),
                ),
              ],
              child: Text(context.l10n.appMenuTheme),
            ),
          ],
          child: Text(context.l10n.appMenuView),
        ),

        // Tools menu
        SubmenuButton(
          menuChildren: [
            if (ref.watch(
                settingsProvider.select((s) => s.timeTrackingEnabled))) ...[
              MenuItemButton(
                onPressed: () => showTimeline(context, ref),
                shortcut: const SingleActivator(LogicalKeyboardKey.keyT, control: true, shift: true),
                child: Text(context.l10n.appMenuTimeline),
              ),
              MenuItemButton(
                onPressed: () => showTimeReport(context),
                shortcut: const SingleActivator(LogicalKeyboardKey.keyR, control: true, shift: true),
                child: Text(context.l10n.appMenuTimeReport),
              ),
              const Divider(),
            ],
            MenuItemButton(
              onPressed: ref.watch(bookmarkTitleProvider) == null
                  ? null
                  : () => goToBookmark(context, ref),
              child: Text(context.l10n.bookmarkGoTo),
            ),
            MenuItemButton(
              onPressed: () => toggleBookmarkOnSelected(context, ref),
              child: Text(bookmarkToggleLabel(context,
                  ref.watch(bookmarkProvider), ref.watch(selectedTaskIdProvider))),
            ),
            const Divider(),
            MenuItemButton(
              onPressed: () => publishSelectedTask(context, ref),
              child: Text(context.l10n.publishMenuItem),
            ),
            MenuItemButton(
              onPressed: () => showMyPublicationsDialog(context),
              child: Text(context.l10n.publishMyPublications),
            ),
            const Divider(),
            MenuItemButton(
              onPressed: () => compactDatabase(context, ref),
              child: Text(context.l10n.appMenuCompactDatabase),
            ),
            const Divider(),
            MenuItemButton(
              onPressed: () => syncNow(context, ref),
              shortcut: const SingleActivator(LogicalKeyboardKey.f5),
              child: Text(context.l10n.appMenuSyncNow),
            ),
            MenuItemButton(
              onPressed: () => syncWithPeers(context, ref),
              shortcut: const SingleActivator(
                LogicalKeyboardKey.f5,
                shift: true,
              ),
              child: Text(context.l10n.appMenuSyncP2p),
            ),
            const Divider(),
            MenuItemButton(
              onPressed: () => showPreferences(context, ref),
              shortcut: const SingleActivator(LogicalKeyboardKey.comma, control: true),
              child: Text(context.l10n.appMenuPreferences),
            ),
          ],
          child: Text(context.l10n.appMenuTools),
        ),

        // Debug menu (only in debug mode)
        if (kDebugMode)
          SubmenuButton(
            menuChildren: [
              MenuItemButton(
                onPressed: () => viewChangeHistory(context),
                child: Text(context.l10n.appMenuViewChangeHistory),
              ),
              const Divider(),
              MenuItemButton(
                onPressed: () => generateTestData(context, ref),
                child: Text(context.l10n.appMenuGenerateTestData),
              ),
              MenuItemButton(
                onPressed: () => generateLargeTestData(context, ref),
                child: Text(context.l10n.appMenuGenerateLargeDataset),
              ),
              const Divider(),
              MenuItemButton(
                onPressed: () => clearAllData(context, ref),
                child: Text(context.l10n.appMenuClearAllData),
              ),
            ],
            child: Text(context.l10n.appMenuDebug),
          ),

        // Help menu
        SubmenuButton(
          menuChildren: [
            if (InstallSource.offersUpdateCheck) ...[
              MenuItemButton(
                onPressed: () => checkForUpdate(context, ref),
                child: Text(context.l10n.appMenuCheckForUpdate),
              ),
              const Divider(),
            ],
            SubmenuButton(
              menuChildren: [
                // The recorded history of every sync, including past
                // sessions. It lives in the database, so it needs one open;
                // greyed out rather than hidden, so it can still be found.
                MenuItemButton(
                  onPressed: ref.watch(databaseProvider) != null
                      ? () => showSyncLogDialog(context)
                      : null,
                  child: Text(context.l10n.appMenuSyncLog),
                ),
                MenuItemButton(
                  onPressed: () => showAppLogDialog(context),
                  child: Text(context.l10n.appMenuAppLog),
                ),
              ],
              child: Text(context.l10n.appMenuLogs),
            ),
            const Divider(),
            MenuItemButton(
              onPressed: () => showAbout(context),
              child: Text(context.l10n.appMenuAbout(AppConstants.appName)),
            ),
          ],
          child: Text(context.l10n.appMenuHelp),
        ),
      ],
    );

    return Column(
      // Stretch: a standalone menu bar is a strip across the window, not a
      // block of items floating in the middle of it.
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Menu bar — merged into the app-drawn title bar where the native one
        // is hidden (Windows/Linux), standalone otherwise.
        if (usesCustomTitleBar)
          _titleBar(context, ref, menuBar)
        else
          menuBar,
        // Main content
        Expanded(child: child),
      ],
    );
  }

  /// The menu sitting inside the custom title bar, alongside the window title
  /// and caption buttons.
  Widget _titleBar(BuildContext context, WidgetRef ref, Widget menuBar) {
    final height = titleBarHeightFor(ref.watch(settingsProvider).chromeFontScale);
    // Classic: a title strip of its own in the accent colour, and the menu
    // as a separate bar beneath it, the way traditional windows are laid out.
    // Either way the menu bar is pinned to the strip's height, so its
    // top-level buttons don't force it to Material's taller default, and
    // drops its own surface for whatever it is drawn on.
    final pinnedMenu = MenuBarTheme(
      data: const MenuBarThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(Colors.transparent),
          elevation: WidgetStatePropertyAll(0),
          shadowColor: WidgetStatePropertyAll(Colors.transparent),
          surfaceTintColor: WidgetStatePropertyAll(Colors.transparent),
          padding: WidgetStatePropertyAll(EdgeInsets.zero),
        ),
      ),
      child: SizedBox(height: height, child: menuBar),
    );
    final title = ref.watch(windowTitleProvider);

    // Classic: a title strip of its own in the accent colour, and the menu
    // as a separate bar beneath it, the way traditional windows are laid out.
    if (NooChrome.of(context).menuBelowTitle) {
      final theme = Theme.of(context);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WindowTitleBar(height: height, title: title),
          DecoratedBox(
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainer,
              border: Border(bottom: BorderSide(color: theme.dividerColor)),
            ),
            child: Align(alignment: Alignment.centerLeft, child: pinnedMenu),
          ),
        ],
      );
    }
    // Modern: the menu shares the title strip, reading as part of it rather
    // than as a second bar stacked on it.
    return WindowTitleBar(height: height, title: title, menu: pinnedMenu);
  }

  /// Finalize any active tracking session against the current database and
  /// clear the in-memory tracking state. Used before switching databases and
  /// on exit, so a session is never recorded against the wrong database or
  /// silently lost.
  static Future<void> _stopActiveTracking(WidgetRef ref) async {
    final db = ref.read(databaseProvider);
    final recordId = ref.read(activeTrackingRecordIdProvider);
    final taskId = ref.read(activeTrackingTaskIdProvider);
    final startTime = ref.read(activeTrackingStartTimeProvider);

    if (db != null && taskId != null) {
      final now = DateTime.now().toUtc().toIso8601String();
      if (recordId != null) {
        await db.updateTimeRecord(recordId, endTime: now);
      } else if (startTime != null) {
        await db.createTimeRecord(
          taskId: taskId,
          worldId: WorldId.create().value,
          startTime: startTime.toIso8601String(),
          endTime: now,
        );
      }
    }

    ref.read(activeTrackingTaskIdProvider.notifier).value = null;
    ref.read(activeTrackingStartTimeProvider.notifier).value = null;
    ref.read(activeTrackingRecordIdProvider.notifier).value = null;
  }

  /// Flush the editor's debounced auto-save, swallowing any failure.
  ///
  /// Every path that closes the current database goes through this: the
  /// panel saves on a timer, so content typed since the last tick exists only
  /// in the controller until it is asked for, and a database swap or an exit
  /// that does not ask loses it. A failed save must not block the swap or the
  /// exit, which is why the error is swallowed rather than surfaced here.
  static Future<void> _flushEditor(WidgetRef ref) async {
    final flushEditor = ref.read(editorFlushProvider);
    if (flushEditor == null) return;
    try {
      await flushEditor();
    } catch (_) {
      // The swap or exit must complete even if the final save fails.
    }
  }

  /// Everything the current database is owed before another one replaces it:
  /// the editor's unsaved text, the running tracking session, the selection.
  ///
  /// Called by [openDatabase] and [newDatabase] once a path has been chosen
  /// and before `DatabaseManager` is asked to open it — which closes the
  /// current database first, so nothing below can be done later. In that
  /// order: the editor flush writes to the database the tracking record is
  /// then finalized against, and the selection is cleared last so no widget
  /// reloads a task from a database that is about to go.
  static Future<void> prepareDatabaseSwitch(WidgetRef ref) async {
    await _flushEditor(ref);
    await _stopActiveTracking(ref);
    ref.read(selectedTaskIdProvider.notifier).value = null;
  }

  static Future<void> openDatabase(BuildContext context, WidgetRef ref) async {
    final dbManager = ref.read(databaseManagerProvider);
    final defaultDir = await dbManager.getDefaultDirectory();

    final result = await FilePicker.pickFiles(
      dialogTitle: appL10n.appOpenDatabaseDialogTitle,
      type: FileType.custom,
      allowedExtensions: ['noo', 'sqlite', 'db'],
      initialDirectory: defaultDir,
      windowsOptions: kModalWindowsOptions,
      linuxOptions: kModalLinuxOptions,
    );

    if (result.isNotEmpty) {
      final path = result.first.path;
      if (path != null) {
        // Only now that a file has been chosen: a cancelled picker must leave
        // the editor and the running clock exactly as they were. This cannot
        // wait for the password dialog — the manager closes the current
        // database on its first attempt, before it knows one is needed.
        await prepareDatabaseSwitch(ref);

        // First try opening without password
        var success = await dbManager.openDatabase(path);

        // If password is needed, show dialog
        if (!success && dbManager.needsPassword && context.mounted) {
          String? errorMessage;

          while (!success && context.mounted) {
            final passwordResult = await PasswordDialog.showOpen(
              context,
              errorMessage: errorMessage,
              databasePath: path,
            );

            if (passwordResult == null) {
              // User cancelled
              return;
            }

            success = await dbManager.openDatabase(
              path,
              password: passwordResult.password,
            );

            if (!success && dbManager.errorType == DatabaseError.wrongPassword) {
              errorMessage = appL10n.appIncorrectPasswordRetry;
            }
          }
        }

        if (success) {
          // Tree controller will auto-recreate when database changes
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(context.l10n.appDatabaseOpened(p.basename(path)))),
            );
          }
        } else if (context.mounted && !dbManager.needsPassword) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(context.l10n.appOpenDatabaseFailed('${dbManager.error}')),
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
          );
        }
      }
    }
  }

  static Future<void> newDatabase(BuildContext context, WidgetRef ref) async {
    final dbManager = ref.read(databaseManagerProvider);
    final defaultDir = await dbManager.getDefaultDirectory();

    // The password first, then the location. The save dialog writes an empty
    // file at the chosen path the moment it closes (see [pickSavePath]), so a
    // user who picks an existing database there and then cancels the password
    // dialog would be left with that database truncated to zero bytes. Asked
    // in this order, cancelling either dialog touches nothing.
    if (!context.mounted) return;
    final passwordResult = await PasswordDialog.showCreate(context);
    if (passwordResult == null) {
      // User cancelled
      return;
    }

    final path = await pickSavePath(
      dialogTitle: appL10n.appCreateDatabaseDialogTitle,
      fileName: 'database.noo',
      type: FileType.custom,
      allowedExtensions: ['noo'],
      initialDirectory: defaultDir,
      requiredExtension: '.noo',
    );

    if (path != null) {
      if (!context.mounted) return;

      // Unsaved text, the running clock and the selection all belong to the
      // database that is about to be closed.
      await prepareDatabaseSwitch(ref);

      final success = await dbManager.createDatabase(
        path,
        password: passwordResult.password,
      );

      if (success) {
        // Tree controller will auto-recreate when database changes
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.l10n.appDatabaseCreated(p.basename(path)))),
          );
        }
      } else {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(context.l10n.appCreateDatabaseFailed('${dbManager.error}')),
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
          );
        }
      }
    }
  }

  static Future<void> exportObsidian(BuildContext context, WidgetRef ref) async {
    final db = ref.read(databaseProvider);
    if (db == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.appOpenDatabaseFirst)),
      );
      return;
    }

    // Scoped storage makes writing a vault directory tree impractical on
    // mobile — build the vault in the temp dir, zip it, and share the archive.
    if (isMobilePlatform) {
      return _exportObsidianAsZip(context, db);
    }

    final result = await FilePicker.getDirectoryPath(
      dialogTitle: context.l10n.appExportObsidianDialogTitle,
      windowsOptions: kModalWindowsOptions,
      linuxOptions: kModalLinuxOptions,
    );

    if (result == null || !context.mounted) return;

    // Show progress dialog
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        content: Row(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Text(context.l10n.appExportingObsidian),
          ],
        ),
      ),
    );

    final exportService = ObsidianExportService(db);
    final exportResult = await exportService.export(result);

    // Close progress dialog
    if (context.mounted) {
      Navigator.of(context).pop();
    }

    if (context.mounted) {
      if (exportResult.success) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.l10n.appExportResult(
                context.l10n.appCountTasks(exportResult.tasksExported),
                context.l10n.appCountTimelineFiles(exportResult.timelineFilesExported),
                context.l10n.appCountImages(exportResult.imagesExported),
              ),
            ),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.l10n.appExportFailed('${exportResult.error}')),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    }
  }

  /// Mobile export path: vault tree → temp dir → .zip → share sheet.
  static Future<void> _exportObsidianAsZip(
    BuildContext context,
    NooDatabase db,
  ) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        content: Row(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Text(context.l10n.appExportingObsidian),
          ],
        ),
      ),
    );

    String? zipPath;
    String? error;
    var tasksExported = 0;
    try {
      final tmp = await getTemporaryDirectory();
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final vaultDir = Directory(p.join(tmp.path, 'obsidian_export_$stamp'));
      await vaultDir.create(recursive: true);

      final exportResult = await ObsidianExportService(db).export(vaultDir.path);
      if (exportResult.success) {
        tasksExported = exportResult.tasksExported;
        zipPath = p.join(tmp.path, 'noo-obsidian-export.zip');
        await ZipFileEncoder().zipDirectory(vaultDir, filename: zipPath);
        // Non-ASCII task titles become directory names; without this the
        // archive claims a DOS host and extractors mangle them.
        await markZipEntriesAsUnixHost(zipPath);
      } else {
        error = exportResult.error;
      }
      await vaultDir.delete(recursive: true);
    } catch (e) {
      error = e.toString();
    }

    if (!context.mounted) return;
    Navigator.of(context).pop(); // progress dialog

    if (zipPath != null) {
      await shareFile(zipPath, title: context.l10n.appObsidianExportShareTitle(tasksExported));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.l10n.appExportFailed('$error')),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    }
  }

  static Future<void> importObsidian(BuildContext context, WidgetRef ref) async {
    final db = ref.read(databaseProvider);
    if (db == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.appOpenDatabaseFirst)),
      );
      return;
    }

    // Mobile counterpart of the zip export: pick a .zip, unpack to the temp
    // dir, and import the extracted vault.
    if (isMobilePlatform) {
      return _importObsidianFromZip(context, ref, db);
    }

    final result = await FilePicker.getDirectoryPath(
      dialogTitle: context.l10n.appImportObsidianDialogTitle,
      windowsOptions: kModalWindowsOptions,
      linuxOptions: kModalLinuxOptions,
    );

    if (result == null || !context.mounted) return;

    // Show progress dialog
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        content: Row(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Text(context.l10n.appImportingObsidian),
          ],
        ),
      ),
    );

    final importService = ObsidianImportService(db);
    final importResult = await importService.import(result);

    // Close progress dialog
    if (context.mounted) {
      Navigator.of(context).pop();
    }

    // Refresh the tree
    ref.read(taskTreeControllerProvider)?.loadTree();

    if (context.mounted) {
      if (importResult.success) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.l10n.appImportResult(
                context.l10n.appCountTasks(importResult.tasksImported),
                context.l10n.appCountTimeRecords(importResult.timeRecordsImported),
              ),
            ),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.l10n.appImportFailed('${importResult.error}')),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    }
  }

  /// Mobile import path: pick a .zip, extract to the temp dir, import the
  /// vault root inside it.
  static Future<void> _importObsidianFromZip(
    BuildContext context,
    WidgetRef ref,
    NooDatabase db,
  ) async {
    final picked = await FilePicker.pickFiles(
      dialogTitle: context.l10n.appImportObsidianZipDialogTitle,
      type: FileType.custom,
      allowedExtensions: ['zip'],
      windowsOptions: kModalWindowsOptions,
      linuxOptions: kModalLinuxOptions,
    );
    final zipPath = picked.firstOrNull?.path;
    if (zipPath == null || !context.mounted) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        content: Row(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Text(context.l10n.appImportingObsidian),
          ],
        ),
      ),
    );

    ObsidianImportResult? importResult;
    String? error;
    Directory? extractDir;
    try {
      final tmp = await getTemporaryDirectory();
      final stamp = DateTime.now().millisecondsSinceEpoch;
      extractDir = Directory(p.join(tmp.path, 'obsidian_import_$stamp'));
      await extractDir.create(recursive: true);
      await extractFileToDisk(zipPath, extractDir.path);

      // Zips often wrap the vault in a single top-level folder — descend into
      // it so the importer sees the vault root itself.
      var root = extractDir;
      final entries = root.listSync();
      if (entries.length == 1 && entries.single is Directory) {
        root = entries.single as Directory;
      }

      importResult = await ObsidianImportService(db).import(root.path);
    } catch (e) {
      error = e.toString();
    } finally {
      try {
        await extractDir?.delete(recursive: true);
      } catch (_) {}
    }

    if (!context.mounted) return;
    Navigator.of(context).pop(); // progress dialog

    // Refresh the tree
    ref.read(taskTreeControllerProvider)?.loadTree();

    if (importResult != null && importResult.success) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.l10n.appImportResult(
              context.l10n.appCountTasks(importResult.tasksImported),
              context.l10n.appCountTimeRecords(importResult.timeRecordsImported),
            ),
          ),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.l10n.appImportFailed('${importResult?.error ?? error}')),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    }
  }

  static Future<void> syncNow(BuildContext context, WidgetRef ref) async {
    final service = ref.read(syncServiceProvider);
    if (service == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.appSyncNotConfigured)),
      );
      return;
    }
    // Server sync only. Without one this is not an error state to open a
    // staged progress dialog over — the device still syncs, just with nearby
    // devices instead, which is Shift+F5.
    if (!service.hasRelay) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.l10n.appNoSyncServer),
        ),
      );
      return;
    }

    // Surface the detailed, staged progress view. The run is driven by
    // runSyncWithProgress (which feeds syncProgressProvider and keeps the
    // toolbar indicator + task tree in sync), so this dialog stays purely
    // presentational and dismissing it does not interrupt the sync.
    final alreadyRunning =
        ref.read(syncStatusProvider.notifier).value == SyncStatus.syncing;
    showSyncProgressDialog(context);

    // If a sync is already in flight (e.g. sync on start), just show its
    // progress instead of starting a competing run.
    if (alreadyRunning) return;
    await runSyncWithProgress(ref);
  }

  /// Sync directly with this account's devices on the same network.
  ///
  /// Like the relay's Sync Now, nothing moves until someone asks: the dialog
  /// starts discovery and the peer server, syncs with every device that also
  /// has it open, and stops both when closed.
  static Future<void> syncWithPeers(BuildContext context, WidgetRef ref) =>
      showP2pSyncDialog(context);

  static void showPreferences(
    BuildContext context,
    WidgetRef ref, {
    int initialTab = 0,
  }) {
    showDialog(
      context: context,
      builder: (context) => PreferencesDialog(initialTab: initialTab),
    );
  }

  /// File → Exit (and Ctrl+Q / Cmd+Q). On desktop this is the window's close
  /// button: `preventClose` is on, so close() lands in NooApp.onWindowClose,
  /// which runs the exit sequence, hides the window and destroys it. One path,
  /// so Exit and ✕ cannot drift apart in what they save or ask.
  static Future<void> exitApp(BuildContext context, WidgetRef ref) async {
    if (isDesktopPlatform) {
      await windowManager.close();
      return;
    }
    if (await runExitSequence(ref)) exit(0);
  }

  /// Shared shutdown work run before the process terminates, from both the
  /// Exit menu action and the OS window-close button. Finalizes any active
  /// tracking session and, when the user has opted in and there are unsynced
  /// changes, asks whether to sync them first. Never throws — a shutdown must
  /// always be able to complete.
  ///
  /// Returns `true` if the app should proceed to close, or `false` if the user
  /// cancelled the exit from the prompt (so the window stays open).
  static Future<bool> runExitSequence(WidgetRef ref) async {
    // Flush the editor's debounced auto-save first: destroy() tears the
    // process down without disposing widgets, so content typed since the
    // last auto-save tick would otherwise be lost.
    await _flushEditor(ref);

    // Persist the tree's expansion set and focused node while the database is
    // still open — the last change may still be in flight.
    try {
      await ref.read(taskTreeControllerProvider)?.flushUiState();
    } catch (_) {
      // View state is disposable; never hold up an exit for it.
    }

    // The running tracking session is finalized only once the exit is certain
    // — the prompt below has a Cancel, and a user who cancels expects the
    // clock they left running to still be running. It still counts as a
    // pending change for the prompt's purposes, since finalizing it is a
    // local edit the sync would carry; the open-ended record itself was
    // written when tracking started.
    final trackingActive = ref.read(activeTrackingTaskIdProvider) != null;

    // Sync-on-exit prompt: if the user opted in and there are unsynced local
    // changes, ask whether to sync before closing. This does no automatic
    // syncing — the user decides. Any failure here must never block the exit.
    // Server sync only, like autosync on start: without a relay the Sync
    // choice would run into a guaranteed "no server" failure.
    final settings = ref.read(settingsProvider);
    final syncService = ref.read(syncServiceProvider);
    if (settings.syncEnabled &&
        settings.syncOnExit &&
        syncService != null &&
        syncService.hasRelay) {
      try {
        if (trackingActive || await syncService.hasPendingLocalChanges()) {
          final choice = await _promptSyncOnExit();
          switch (choice) {
            case _ExitSyncChoice.cancel:
              return false; // Abort the close; keep the app open.
            case _ExitSyncChoice.sync:
              // Close the record before the sync so it goes with it.
              await _stopActiveTracking(ref);
              await _syncBeforeExit(ref);
            case _ExitSyncChoice.discard:
              break; // Close without syncing.
          }
        }
      } catch (_) {
        // Ignore: exit must not be prevented by a sync problem.
      }
    }

    // Finalize the session before terminating, otherwise the open-ended
    // record stays open and gets resumed on next launch. A no-op when the
    // Sync branch above already did it: it clears the tracking state.
    await _stopActiveTracking(ref);

    return true;
  }

  /// How long the exit sync may go without reporting progress before the app
  /// gives up on it and closes anyway. Each relay request may wait minutes for
  /// an answer (a blob upload over a slow uplink is legitimately that slow),
  /// and a run makes many of them, so on a network that drops packets rather
  /// than refusing connections the exit used to wait for every one in turn.
  static const _exitSyncStallLimit = Duration(seconds: 30);

  /// The Sync answer to the exit prompt: run the sync with its progress dialog
  /// on screen, as F5 does. runSyncWithProgress only feeds the dialog's
  /// provider, so without the dialog nothing on screen said a sync was
  /// running while the window waited for it.
  ///
  /// A successful run lets the exit continue at once (the dialog would only
  /// linger to say "Sync complete"). A failed one waits for the user to close
  /// the dialog, so the error is read rather than flashed; the edits stay
  /// pending locally and go with the next sync.
  ///
  /// The exit never waits on the network beyond that: closing the dialog
  /// (Hide, Cancel, a click outside) while the run is going, or the run
  /// reporting nothing for [_exitSyncStallLimit], abandons it and lets the
  /// app close. Abandoning loses nothing — a packet being applied is rolled
  /// back, and what was not pushed is still pending for the next sync.
  static Future<void> _syncBeforeExit(WidgetRef ref) async {
    final statusNotifier = ref.read(syncStatusProvider.notifier);
    final syncService = ref.read(syncServiceProvider);
    final navContext = rootNavigatorKey.currentContext;
    final dialog = navContext == null
        ? null
        : showSyncProgressDialog(navContext, autoCloseOnSuccess: true);
    var dialogOpen = dialog != null;
    dialog?.whenComplete(() => dialogOpen = false);

    // Not awaited: the wait below is what decides when the exit goes on. A
    // run already in flight (sync on start) makes this return at once, and
    // the loop then waits for that run instead.
    final run = runSyncWithProgress(ref);
    unawaited(run.then<void>((_) {}, onError: (Object _) {}));
    await Future<void>.delayed(Duration.zero);

    const tick = Duration(milliseconds: 100);
    var lastReport = ref.read(syncProgressProvider);
    var quiet = Duration.zero;
    while (statusNotifier.value == SyncStatus.syncing) {
      final report = ref.read(syncProgressProvider);
      if (identical(report, lastReport)) {
        quiet += tick;
      } else {
        lastReport = report;
        quiet = Duration.zero;
      }
      final userLeft = (dialog != null && !dialogOpen) || report.cancelling;
      if (userLeft || quiet >= _exitSyncStallLimit) {
        syncService?.requestCancel();
        return;
      }
      await Future<void>.delayed(tick);
    }

    if (dialogOpen && !ref.read(syncProgressProvider).succeeded) {
      await dialog;
    }
  }

  /// Ask the user whether to sync unsynced changes before the app closes.
  /// Rendered via the root navigator so it works even when the exit is driven
  /// by the OS window-close button (no live widget [BuildContext]). Returns
  /// [_ExitSyncChoice.discard] if no navigator/context is available.
  static Future<_ExitSyncChoice> _promptSyncOnExit() async {
    final navContext = rootNavigatorKey.currentContext;
    if (navContext == null) return _ExitSyncChoice.discard;

    final choice = await showDialog<_ExitSyncChoice>(
      context: navContext,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.appUnsyncedChangesTitle),
        content: Text(context.l10n.appUnsyncedChangesBody),
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.of(context).pop(_ExitSyncChoice.cancel),
            child: Text(context.l10n.commonCancel),
          ),
          TextButton(
            onPressed: () =>
                Navigator.of(context).pop(_ExitSyncChoice.discard),
            child: Text(context.l10n.appDontSync),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop(_ExitSyncChoice.sync),
            child: Text(context.l10n.appSync),
          ),
        ],
      ),
    );

    // A dismissed dialog (barrier tap is disabled, but guard anyway) is treated
    // as "cancel" so we never close behind the user's back.
    return choice ?? _ExitSyncChoice.cancel;
  }

  /// Help → Check for Update (the application menu on macOS). Not offered in
  /// a copy an app store installed
  /// ([InstallSource.offersUpdateCheck]).
  static void checkForUpdate(BuildContext context, WidgetRef ref) {
    showDialog(
      context: context,
      builder: (context) =>
          UpdateDialog(onRestart: () => runExitSequence(ref)),
    );
  }

  static void showAbout(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => const NooAboutDialog(),
    );
  }

  static Future<void> showTimeline(BuildContext context, WidgetRef ref) async {
    final selectedId = ref.read(selectedTaskIdProvider);
    if (selectedId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.appSelectTaskFirst)),
      );
      return;
    }

    await showTimelineFor(context, ref, selectedId);
  }

  /// The timeline of [taskId], which need not be the selected task — the
  /// tree's context menu opens it for the row it was opened on.
  static Future<void> showTimelineFor(
      BuildContext context, WidgetRef ref, int taskId) async {
    final selectedId = taskId;
    final db = ref.read(databaseProvider);
    if (db == null) return;

    final entries = await db.getTimelineForTask(selectedId);
    final records = entries.map((e) => TimeRecord(
      id: e.id,
      taskId: e.taskId,
      worldId: WorldId.fromString(e.worldId),
      startTime: DateTime.parse(e.startTime).toUtc(),
      endTime: e.endTime != null ? DateTime.parse(e.endTime!).toUtc() : null,
      saved: true,
    )).toList();

    if (!context.mounted) return;

    showDialog(
      context: context,
      builder: (context) => TimelineDialog(
        taskId: selectedId,
        timeLine: TimeLine(records: records),
        onChanged: () {
          ref.read(timelineRefreshProvider.notifier).value++;
        },
      ),
    );
  }

  static void showTimeReport(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => const TimeReportDialog(),
    );
  }

  static void viewChangeHistory(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => const HistoryViewerDialog(),
    );
  }

  static Future<void> generateTestData(BuildContext context, WidgetRef ref) async {
    final db = ref.read(databaseProvider);
    if (db == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.appNoDatabaseOpen)),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.appMenuGenerateTestData),
        content: Text(context.l10n.appGenerateTestDataBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.appGenerate),
          ),
        ],
      ),
    );

    if (confirmed != true || !context.mounted) return;

    final generator = TestDataGenerator(db);
    await generator.generateTestData(
      topLevelTasks: 5,
      maxDepth: 3,
      maxChildrenPerTask: 4,
    );

    // Refresh the tree
    ref.read(taskTreeControllerProvider)?.loadTree();

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.appTestDataGenerated)),
      );
    }
  }

  static Future<void> generateLargeTestData(
      BuildContext context, WidgetRef ref) async {
    final db = ref.read(databaseProvider);
    if (db == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.appNoDatabaseOpen)),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.appMenuGenerateLargeDataset),
        content: Text(context.l10n.appGenerateLargeDatasetBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.appGenerate),
          ),
        ],
      ),
    );

    if (confirmed != true || !context.mounted) return;

    // Show loading indicator
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        content: Row(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Text(context.l10n.appGeneratingData),
          ],
        ),
      ),
    );

    final generator = TestDataGenerator(db);
    await generator.generateTestData(
      topLevelTasks: 20,
      maxDepth: 5,
      maxChildrenPerTask: 6,
    );

    // Close loading dialog
    if (context.mounted) {
      Navigator.of(context).pop();
    }

    // Refresh the tree
    ref.read(taskTreeControllerProvider)?.loadTree();

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.appLargeDatasetGenerated)),
      );
    }
  }

  /// Shrink the open database file: drop the redundant old text still held by
  /// legacy history rows, then `VACUUM` so the freed pages leave the file.
  ///
  /// Both steps are content-preserving, so this only ever costs time — which
  /// is why the run is behind a modal barrier: the vacuum holds the single
  /// connection, and letting the user keep editing would only queue writes
  /// behind it.
  static Future<void> compactDatabase(BuildContext context, WidgetRef ref) async {
    final db = ref.read(databaseProvider);
    final path = ref.read(currentDatabasePathProvider);
    if (db == null || path == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.appNoDatabaseOpen)),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.appCompactDatabaseTitle),
        content: Text(context.l10n.appCompactDatabaseBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.appCompact),
          ),
        ],
      ),
    );

    if (confirmed != true || !context.mounted) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        content: Row(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Expanded(child: Text(context.l10n.appCompactingDatabase)),
          ],
        ),
      ),
    );

    final file = File(path);
    // A file we cannot stat still compacts fine; we just skip the savings
    // figure rather than failing the whole operation over it.
    final before = await _fileSizeOrNull(file);
    Object? failure;
    String? blocked;
    try {
      await db.compactTaskHistoryOldValues();
      // Legacy content rows can reappear from a database merged in behind our
      // back (the same reason the task-history compaction runs here and not
      // only in the migration).
      await db.compactFileHistoryContent();
      // Deleted attachments are the largest thing a device holds on to, but
      // their bytes may be the last copy — the sync service is what knows
      // whether the fleet can give them back.
      final sync = ref.read(syncServiceProvider);
      if (sync != null) {
        final collected = await sync.collectRemovedBlobs();
        blocked = collected.blocked;
      }
      await db.vacuum();
    } catch (e) {
      failure = e;
    }
    final after = await _fileSizeOrNull(file);

    if (!context.mounted) return;
    // Close the progress dialog.
    Navigator.of(context).pop();

    if (failure != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.l10n.appCompactingFailed('$failure')),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
      return;
    }

    final String message;
    if (before == null || after == null) {
      message = context.l10n.appDatabaseCompacted;
    } else if (before - after > 0) {
      message = context.l10n.appDatabaseCompactedFreed(
          formatBytes(before - after),
          formatBytes(after),
        );
    } else {
      message = context.l10n.appDatabaseCompactedAlready(formatBytes(after));
    }
    // The file still shrank; say separately that deleted attachments were
    // kept, so the reason is visible rather than guessed at.
    if (blocked != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(
              content: Text(context.l10n.appDatabaseCompactedWithNote(message, blocked))));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  static Future<int?> _fileSizeOrNull(File file) async {
    try {
      return await file.length();
    } catch (_) {
      return null;
    }
  }

  static Future<void> clearAllData(BuildContext context, WidgetRef ref) async {
    final db = ref.read(databaseProvider);
    if (db == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.appNoDatabaseOpen)),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.appMenuClearAllData),
        content: Text(context.l10n.appClearAllDataBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonCancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.appDeleteAll),
          ),
        ],
      ),
    );

    if (confirmed != true || !context.mounted) return;

    // Clear selection first
    ref.read(selectedTaskIdProvider.notifier).value = null;

    final generator = TestDataGenerator(db);
    await generator.clearAllData();

    // Refresh the tree
    ref.read(taskTreeControllerProvider)?.loadTree();

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.appAllDataCleared)),
      );
    }
  }
}
