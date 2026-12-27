import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/utils/install_source.dart';
import '../../core/utils/menu_shortcuts.dart';
import '../../core/utils/platform_info.dart';
import '../providers/mcp_provider.dart';
import '../providers/providers.dart';
import '../providers/settings_provider.dart';
import '../widgets/app_menu_bar.dart';
import '../widgets/dialogs/publish_dialog.dart';
import '../widgets/bookmark_actions.dart';
import '../providers/bookmark_provider.dart';
import '../widgets/dialogs/about_dialog.dart';
import '../widgets/dialogs/app_log_dialog.dart';
import '../widgets/dialogs/sync_log_dialog.dart';
import '../widgets/dialogs/sync_progress_dialog.dart';
import '../widgets/search/search_dialog.dart';
import '../widgets/share/share_actions.dart';
import '../../platform/share_intake.dart';
import '../widgets/status_bar/status_bar.dart';
import '../widgets/task_tree/task_tree_controller.dart';
import '../widgets/task_tree/task_tree_panel.dart';
import '../widgets/task_editor/task_editor_panel.dart';
import '../widgets/time_tracking/time_tracking_actions.dart';
import '../../l10n/l10n.dart';

/// Main application screen with task tree and editor
class MainScreen extends ConsumerStatefulWidget {
  const MainScreen({super.key});

  @override
  ConsumerState<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends ConsumerState<MainScreen> {
  double _splitterPosition = 300;

  /// Guards against re-entrant sync triggers (e.g. F5 mashing) so a second
  /// press while a sync is in flight is ignored rather than stacking dialogs.
  bool _syncShortcutBusy = false;

  /// Shares from other apps that reach the running app (see [ShareIntake]).
  StreamSubscription<void>? _shareArrivals;

  /// Set while a share is being placed, so a second one arriving meanwhile
  /// waits for it instead of opening a second picker on top.
  bool _shareBusy = false;

  @override
  void initState() {
    super.initState();
    if (ShareIntake.supported) {
      ShareIntake.init();
      _shareArrivals = ShareIntake.arrivals.listen((_) => _takeIncomingShare());
    }
    // Sync (F5) is a global shortcut: register it at the keyboard level so it
    // fires regardless of where focus sits. A focus-scoped CallbackShortcuts
    // misses F5 whenever focus is inside the editor, the tree, a text field or
    // any open dialog — which is most of the time — so route it here instead.
    HardwareKeyboard.instance.addHandler(_handleGlobalKeyEvent);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _resumeActiveTracking();
      // Before the start-up sync: whoever shared something is waiting on it,
      // and the sync's progress dialog would cover the picker.
      await _takeIncomingShare();
      await _autoSyncOnStart();
    });
  }

  /// Place what another app shared, if anything is waiting. A share that
  /// started the app has waited through the password prompt for this screen;
  /// one that arrives later is announced by [ShareIntake.arrivals]. Taken only
  /// with a database open — the native side keeps it until then.
  Future<void> _takeIncomingShare() async {
    if (!ShareIntake.supported || _shareBusy) return;
    _shareBusy = true;
    try {
      while (mounted && ref.read(databaseProvider) != null) {
        final payload = await ShareIntake.take();
        if (payload == null || !mounted) break;
        await receiveShare(context, ref, payload);
      }
    } finally {
      _shareBusy = false;
    }
  }

  @override
  void dispose() {
    _shareArrivals?.cancel();
    HardwareKeyboard.instance.removeHandler(_handleGlobalKeyEvent);
    super.dispose();
  }

  /// Global key handler for app-wide shortcuts that must work irrespective of
  /// focus. Returns true only for keys it consumes so everything else keeps
  /// propagating normally.
  bool _handleGlobalKeyEvent(KeyEvent event) {
    // KeyDownEvent only: ignore key-up and auto-repeat so a held F5 triggers
    // a single sync.
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.f5) {
      return false;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return false;
    }
    // Shift+F5 is Tools → Sync P2P..., and this handler sees the key before
    // any binding could: without the check it ran a relay sync instead, and
    // the P2P dialog never opened.
    _triggerSyncShortcut(peers: keyboard.isShiftPressed);
    return true;
  }

  /// Run a manual sync from the F5 shortcut — the relay's, or with LAN peers
  /// for Shift+F5 — ignoring the press if the screen is gone or a sync
  /// triggered this way is already in flight.
  Future<void> _triggerSyncShortcut({bool peers = false}) async {
    if (!mounted || _syncShortcutBusy) return;
    _syncShortcutBusy = true;
    try {
      if (peers) {
        await AppMenuBar.syncWithPeers(context, ref);
      } else {
        await AppMenuBar.syncNow(context, ref);
      }
    } finally {
      _syncShortcutBusy = false;
    }
  }

  /// Autosync on start (Preferences → Sync): pull remote changes as soon as
  /// the database is open. Runs after tracking resume so a just-finalized
  /// record is part of the push. Settings are already loaded here — app.dart
  /// watches settingsProvider from the first frame, long before the password
  /// flow completes and this screen mounts.
  Future<void> _autoSyncOnStart() async {
    if (!mounted) return;
    final settings = ref.read(settingsProvider);
    if (!settings.syncEnabled) return;
    // Server sync only — see AppMenuBar.syncNow. A LAN-only device would
    // otherwise open a progress dialog on a run that cannot succeed.
    final service = ref.read(syncServiceProvider);
    if (service == null || !service.hasRelay) return;
    if (!settings.syncOnStart) {
      // Not syncing now, but say on the sync icon whether there is anything
      // to sync for (Preferences → Sync → Check for incoming changes).
      if (settings.syncCheckOnStart) await checkIncomingChanges(ref);
      return;
    }
    // Surface the staged progress dialog, as for a manual sync; it dismisses
    // itself on success and stays open on failure. Not awaited — the dialog
    // only renders provider state, runSyncWithProgress drives it.
    unawaited(showSyncProgressDialog(context, autoCloseOnSuccess: true));
    await runSyncWithProgress(ref);
  }

  Future<void> _stopTrackingForDisable() async {
    final db = ref.read(databaseProvider);
    if (db == null || ref.read(activeTrackingTaskIdProvider) == null) return;
    await finalizeActiveTimeRecord(ref, db);
    if (!mounted) return;
    clearActiveTrackingState(ref);
    ref.read(timelineRefreshProvider.notifier).value++;
  }

  /// Resume a tracking session whose open-ended record survived an app
  /// exit or crash (the record is persisted at start with endTime = null).
  Future<void> _resumeActiveTracking() async {
    if (!mounted) return;
    final db = ref.read(databaseProvider);
    if (db == null) return;
    if (ref.read(activeTrackingTaskIdProvider) != null) return;
    // Left in the database while time tracking is off; resumed once it is
    // turned back on.
    if (!ref.read(settingsProvider).timeTrackingEnabled) return;

    final open = await db.getActiveTimeRecord();
    if (open == null || !mounted) return;

    // Only resume for a task that still exists and isn't deleted.
    final task = await db.getTaskById(open.taskId);
    if (task == null || task.removed != 0 || !mounted) return;

    ref.read(activeTrackingTaskIdProvider.notifier).value = open.taskId;
    ref.read(activeTrackingStartTimeProvider.notifier).value =
        DateTime.parse(open.startTime).toUtc();
    ref.read(activeTrackingRecordIdProvider.notifier).value = open.id;
    ref.read(timelineRefreshProvider.notifier).value++;
  }

  @override
  Widget build(BuildContext context) {
    // Activate the watcher that flips the indicator to "pending changes" as
    // soon as the user edits after a sync, the
    // LAN peer sync machinery (server + discovery + refresh listener), and the
    // MCP server. All are lazily initialized providers: nothing in them runs
    // until they are watched from here.
    ref.watch(syncPendingWatcherProvider);
    ref.watch(lanSyncListenerProvider);
    ref.watch(mcpServerListenerProvider);

    // Re-check for an interrupted tracking session when a (different)
    // database is opened.
    ref.listen(databaseProvider, (previous, next) {
      if (next != null) {
        _resumeActiveTracking();
        _takeIncomingShare();
      }
    });

    // Turning time tracking off closes the running session, if any, rather
    // than leaving a clock running that nothing on screen can stop. Turning
    // it back on picks up an interrupted session the way opening does.
    final timeTracking =
        ref.watch(settingsProvider.select((s) => s.timeTrackingEnabled));
    ref.listen(settingsProvider.select((s) => s.timeTrackingEnabled),
        (previous, enabled) {
      if (enabled) {
        _resumeActiveTracking();
      } else {
        _stopTrackingForDisable();
      }
    });

    return CallbackShortcuts(
      bindings: {
        findActivator: () => showSearchDialog(context),
        // Menu shortcuts. Neither menu invokes them on its own: Flutter's
        // MenuBar shows the `shortcut:` labels but does NOT act on them (see
        // menu_anchor.dart "shortcuts are not automatically handled"), and on
        // macOS the framework claims the key before AppKit can offer it to the
        // system menu (FlutterViewController.performKeyEquivalent). So each is
        // wired here to the same action the menu item calls — keep them in sync
        // with the shortcuts declared in AppMenuBar and MacosMenuBar.
        primaryActivator(LogicalKeyboardKey.keyO): () =>
            AppMenuBar.openDatabase(context, ref),
        // Task creation, routed to the tree panel via taskCreationProvider so
        // the shortcuts do what the tree's toolbar buttons do — select the new
        // task and open its title for renaming — rather than just inserting a
        // row. No-ops while no tree is mounted.
        primaryActivator(LogicalKeyboardKey.keyN): () =>
            ref.read(taskCreationProvider)?.createTask(),
        primaryActivator(LogicalKeyboardKey.keyN, shift: true): () =>
            ref.read(taskCreationProvider)?.createChildTask(),
        // Moving the selected task, routed through the tree panel the same
        // way so the moved row stays in view. These fire with the note editor
        // focused — it is where focus lives while working in the tree — which
        // is why they are on a combination text editing can spare; see
        // treeMoveActivator.
        treeMoveActivator(LogicalKeyboardKey.arrowUp): () =>
            ref.read(taskMoveProvider)?.call(TaskMove.up),
        treeMoveActivator(LogicalKeyboardKey.arrowDown): () =>
            ref.read(taskMoveProvider)?.call(TaskMove.down),
        treeMoveActivator(LogicalKeyboardKey.arrowLeft): () =>
            ref.read(taskMoveProvider)?.call(TaskMove.toParentLevel),
        treeMoveActivator(LogicalKeyboardKey.arrowRight): () =>
            ref.read(taskMoveProvider)?.call(TaskMove.underPrevious),
        primaryActivator(LogicalKeyboardKey.keyE): () =>
            AppMenuBar.exportObsidian(context, ref),
        // F5 (Sync) is handled globally via HardwareKeyboard in initState so it
        // works regardless of focus; it is intentionally not bound here.
        primaryActivator(LogicalKeyboardKey.comma): () =>
            AppMenuBar.showPreferences(context, ref),
        primaryActivator(LogicalKeyboardKey.keyQ): () =>
            AppMenuBar.exitApp(context, ref),
        if (timeTracking) ...{
          primaryActivator(LogicalKeyboardKey.keyT, shift: true): () =>
              AppMenuBar.showTimeline(context, ref),
          primaryActivator(LogicalKeyboardKey.keyR, shift: true): () =>
              AppMenuBar.showTimeReport(context),
        },
      },
      child: Focus(
        autofocus: true,
        child: isCompactLayout(context)
            ? _buildCompact(context)
            : _buildWide(context),
      ),
    );
  }

  /// Phone layout: app bar with the menu actions, tree as the single pane.
  /// Tapping a task pushes [TaskEditorScreen]; the desktop menu bar, splitter
  /// and editor pane don't exist here.
  Widget _buildCompact(BuildContext context) {
    final fileName = ref.watch(currentDatabaseFileNameProvider);
    final timeTracking =
        ref.watch(settingsProvider.select((s) => s.timeTrackingEnabled));
    final theme = Theme.of(context);
    final bookmarkTitle = ref.watch(bookmarkTitleProvider);

    return Scaffold(
      appBar: AppBar(
        // The database name is reference, not a heading: most of the time it
        // is the only database there is. Small and muted, so the bar can be
        // lower and the room goes to the tree; long-press shows it in full.
        toolbarHeight: 48,
        titleSpacing: 16,
        title: Tooltip(
          message: fileName ?? AppConstants.appName,
          child: Text(
            fileName ?? AppConstants.appName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
        actions: [
          // Only while there is a bookmark whose note still exists.
          if (bookmarkTitle != null)
            IconButton(
              icon: const Icon(Icons.bookmark),
              tooltip: context.l10n.bookmarkGoToTooltip(bookmarkTitle),
              onPressed: () => goToBookmark(context, ref),
            ),
          IconButton(
            icon: const Icon(Icons.search),
            tooltip: context.l10n.appFindTooltip,
            onPressed: () => showSearchDialog(context),
          ),
          IconButton(
            icon: const Icon(Icons.sync),
            tooltip: context.l10n.appSyncNowTooltip,
            onPressed: () => AppMenuBar.syncNow(context, ref),
          ),
          PopupMenuButton<_CompactMenuAction>(
            onSelected: (action) => _onCompactMenuAction(context, action),
            itemBuilder: (context) => [
              PopupMenuItem(
                value: _CompactMenuAction.openDatabase,
                child: Text(context.l10n.appMenuOpenDatabase),
              ),
              PopupMenuItem(
                value: _CompactMenuAction.newDatabase,
                child: Text(context.l10n.appMenuNewDatabase),
              ),
              PopupMenuItem(
                value: _CompactMenuAction.syncP2p,
                child: Text(context.l10n.appMenuSyncP2p),
              ),
              const PopupMenuDivider(),
              if (timeTracking) ...[
                PopupMenuItem(
                  value: _CompactMenuAction.timeline,
                  child: Text(context.l10n.appMenuTimeline),
                ),
                PopupMenuItem(
                  value: _CompactMenuAction.timeReport,
                  child: Text(context.l10n.appMenuTimeReport),
                ),
              ],
              // Publishing a note is in its long-press menu in the tree;
              // the list of what is already out there lives here.
              PopupMenuItem(
                value: _CompactMenuAction.myPublications,
                child: Text(context.l10n.publishMyPublications),
              ),
              PopupMenuItem(
                value: _CompactMenuAction.compactDatabase,
                child: Text(context.l10n.appMenuCompactDatabase),
              ),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: _CompactMenuAction.exportObsidian,
                child: Text(context.l10n.appMenuExportObsidian),
              ),
              PopupMenuItem(
                value: _CompactMenuAction.importObsidian,
                child: Text(context.l10n.appMenuImportObsidian),
              ),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: _CompactMenuAction.theme,
                child: Text(context.l10n.appMenuThemeEllipsis),
              ),
              PopupMenuItem(
                value: _CompactMenuAction.preferences,
                child: Text(context.l10n.appMenuPreferences),
              ),
              if (InstallSource.offersUpdateCheck)
                PopupMenuItem(
                  value: _CompactMenuAction.checkForUpdate,
                  child: Text(context.l10n.appMenuCheckForUpdate),
                ),
              // The Help → Logs submenu of the desktop menu, flattened: a
              // popup menu has no submenus.
              PopupMenuItem(
                value: _CompactMenuAction.syncLog,
                child: Text(context.l10n.appMenuSyncLog),
              ),
              PopupMenuItem(
                value: _CompactMenuAction.appLog,
                child: Text(context.l10n.appMenuAppLog),
              ),
              PopupMenuItem(
                value: _CompactMenuAction.about,
                child: Text(context.l10n.appMenuAbout(AppConstants.appName)),
              ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            const Expanded(child: TaskTreePanel()),
            const StatusBar(),
          ],
        ),
      ),
    );
  }

  void _onCompactMenuAction(BuildContext context, _CompactMenuAction action) {
    switch (action) {
      case _CompactMenuAction.openDatabase:
        AppMenuBar.openDatabase(context, ref);
      case _CompactMenuAction.newDatabase:
        AppMenuBar.newDatabase(context, ref);
      case _CompactMenuAction.syncP2p:
        AppMenuBar.syncWithPeers(context, ref);
      case _CompactMenuAction.syncLog:
        showSyncLogDialog(context);
      case _CompactMenuAction.appLog:
        showAppLogDialog(context);
      case _CompactMenuAction.timeline:
        AppMenuBar.showTimeline(context, ref);
      case _CompactMenuAction.timeReport:
        AppMenuBar.showTimeReport(context);
      case _CompactMenuAction.myPublications:
        showMyPublicationsDialog(context);
      case _CompactMenuAction.compactDatabase:
        AppMenuBar.compactDatabase(context, ref);
      case _CompactMenuAction.exportObsidian:
        AppMenuBar.exportObsidian(context, ref);
      case _CompactMenuAction.importObsidian:
        AppMenuBar.importObsidian(context, ref);
      case _CompactMenuAction.theme:
        _showThemePicker(context);
      case _CompactMenuAction.preferences:
        AppMenuBar.showPreferences(context, ref);
      case _CompactMenuAction.checkForUpdate:
        AppMenuBar.checkForUpdate(context, ref);
      case _CompactMenuAction.about:
        showDialog(
          context: context,
          builder: (context) => const NooAboutDialog(),
        );
    }
  }

  /// Mobile stand-in for the desktop View → Theme submenu.
  void _showThemePicker(BuildContext context) {
    showDialog(
      context: context,
      builder: (dialogContext) => Consumer(
        builder: (context, ref, _) {
          final current = ref.watch(themeModeProvider);
          return SimpleDialog(
            title: Text(context.l10n.appMenuTheme),
            children: [
              RadioGroup<ThemeMode>(
                groupValue: current,
                onChanged: (value) {
                  if (value != null) {
                    ref.read(settingsProvider.notifier).setThemeMode(value);
                  }
                  Navigator.of(dialogContext).pop();
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final (mode, label) in [
                      (ThemeMode.system, context.l10n.appThemeSystem),
                      (ThemeMode.light, context.l10n.appThemeLight),
                      (ThemeMode.dark, context.l10n.appThemeDark),
                    ])
                      RadioListTile<ThemeMode>(
                        title: Text(label),
                        value: mode,
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// Desktop/tablet layout: menu bar (inside the custom title bar where one is
  /// drawn), resizable tree+editor split, status bar. On mobile OSes the menu
  /// bar is a plain strip, so a SafeArea keeps it clear of the system UI.
  Widget _buildWide(BuildContext context) {
    final content = AppMenuBar(
      child: Column(
        children: [
          // Main content
          Expanded(
            child: Row(
              children: [
                // Task tree panel (left)
                SizedBox(
                  width: _splitterPosition,
                  child: const TaskTreePanel(),
                ),
                // Draggable divider
                MouseRegion(
                  cursor: SystemMouseCursors.resizeColumn,
                  child: GestureDetector(
                    onHorizontalDragUpdate: (details) {
                      setState(() {
                        _splitterPosition += details.delta.dx;
                        _splitterPosition = _splitterPosition.clamp(200.0, 600.0);
                      });
                    },
                    child: Container(
                      width: 4,
                      color: Theme.of(context).dividerColor,
                    ),
                  ),
                ),
                // Task editor panel (right)
                const Expanded(
                  child: TaskEditorPanel(),
                ),
              ],
            ),
          ),
          // Status bar: task section toggles, node path, database, sync
          const StatusBar(),
        ],
      ),
    );

    return Scaffold(
      body: isMobilePlatform ? SafeArea(child: content) : content,
    );
  }
}

/// Actions in the compact layout's overflow menu — the items that live in the
/// desktop menu bar. Theme switching stays desktop-only for now (Preferences
/// covers appearance).
enum _CompactMenuAction {
  openDatabase,
  newDatabase,
  syncP2p,
  syncLog,
  appLog,
  timeline,
  timeReport,
  myPublications,
  compactDatabase,
  exportObsidian,
  importObsidian,
  theme,
  preferences,
  checkForUpdate,
  about,
}
