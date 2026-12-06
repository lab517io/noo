import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/platform_info.dart';
import '../../../data/database/database.dart';
import '../../../domain/entities/task.dart';
import '../../providers/providers.dart';
import '../../providers/settings_provider.dart';
import '../../providers/value_controller.dart';
import '../attachments/attachments_panel.dart';
import '../task_tree/task_tree_controller.dart';
import '../time_tracking/time_stats_panel.dart';
import 'quill_editor_wrapper.dart';
import '../../../l10n/l10n.dart';

/// Panel for editing task title and content
class TaskEditorPanel extends ConsumerStatefulWidget {
  const TaskEditorPanel({super.key});

  @override
  ConsumerState<TaskEditorPanel> createState() => _TaskEditorPanelState();
}

class _TaskEditorPanelState extends ConsumerState<TaskEditorPanel> {
  final _editorFocusNode = FocusNode();

  /// The task ID that we're currently editing (selection)
  int? _currentTaskId;

  /// The task ID whose data is actually loaded in the controllers
  int? _loadedTaskId;

  /// Current content from the Quill editor (updated via callback)
  String? _currentContent;

  /// Last content loaded from database (for comparison)
  String? _lastLoadedContent;

  /// Content currently rendered by the Quill editor. Only reassigned when a
  /// (re)load actually happens, so rebuilds during typing never reset the
  /// editor document.
  String? _editorContent;

  /// In-flight saves keyed by task id. When switching back to a task whose
  /// save hasn't landed yet, the pending content wins over the stale DB read.
  ///
  /// Shared by every instance of this State, because [dispose] fires a save it
  /// cannot await: a panel torn down and rebuilt at once — the layout crossing
  /// the phone threshold, the task screen popped and reopened — would read
  /// the database before that write landed, show the pre-write text, and
  /// autosave it over the real one. Entries are transient, removed as each
  /// write completes, so a swapped database cannot meet a stale one.
  static final Map<int, String?> _pendingSaves = {};

  /// Caret positions still being written, by task — the [_pendingSaves] of
  /// the cursor, for a note left and reopened before its write landed.
  static final Map<int, int> _pendingCursors = {};

  /// Where the caret was in the open note when it was loaded or last stored,
  /// and where it is now. The note's cursor is written when it is left, and
  /// only if the two differ — not on every move, since each write is a
  /// history row and a change for the next sync.
  int? _loadedCursor;
  int? _currentCursor;

  Timer? _autoSaveTimer;
  bool _hasUnsavedChanges = false;

  /// Cached provider objects for use in [dispose]: `ref` is unusable once the
  /// element is unmounted, so everything dispose needs is captured up front
  /// (flush registration) or refreshed every build (database).
  ValueController<Future<void> Function()?>? _flushController;
  ValueController<bool>? _modifiedController;
  ValueController<FocusNode?>? _focusController;
  NooDatabase? _db;
  TaskTreeController? _treeController;

  @override
  void initState() {
    super.initState();
    // Let a sync run force pending, still-debounced content to disk before it
    // reads the database (see editorFlushProvider). Deferred to a post-frame
    // callback so we don't mutate a provider during the build phase.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _flushController = ref.read(editorFlushProvider.notifier);
        _flushController!.value = _flushPendingSave;
        _modifiedController = ref.read(editorModifiedProvider.notifier);
        // Publish the editor's focus node so widgets that take focus away
        // (search panel, tree rename) can return it — see editorFocusProvider.
        _focusController = ref.read(editorFocusProvider.notifier);
        _focusController!.value = _editorFocusNode;
        _publishModified();
      }
    });
  }

  /// Mirrors [_hasUnsavedChanges] to [editorModifiedProvider] so the status bar
  /// — which lives outside this panel — can show the modified indicator.
  ///
  /// Deferred to after the frame because some transitions run during build (a
  /// selection change flushes the previous task's save), and mutating a
  /// provider mid-build throws.
  void _publishModified() {
    final controller = _modifiedController;
    if (controller == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) controller.value = _hasUnsavedChanges;
    });
  }

  @override
  void dispose() {
    try {
      // Unregister only if the registration is still ours — a replacement
      // panel instance may have installed its own callback already.
      if (_flushController?.value == _flushPendingSave) {
        _flushController!.value = null;
      }
      // No editor on screen, so nothing can be modified.
      _modifiedController?.value = false;
      // Same guard as the flush registration: a replacement panel may already
      // have published its own node.
      if (_focusController?.value == _editorFocusNode) {
        _focusController!.value = null;
      }
    } catch (_) {
      // Container being torn down; nothing left to unregister from.
    }
    _saveCurrentContent(notifyErrors: false);
    unawaited(_saveCursor());
    _editorFocusNode.dispose();
    _autoSaveTimer?.cancel();
    super.dispose();
  }

  /// Persists any unsaved edit immediately and awaits the write, bypassing the
  /// auto-save debounce. Called before a sync run so freshly typed text is part
  /// of the sync instead of being stranded behind the timer.
  Future<void> _flushPendingSave() async {
    _autoSaveTimer?.cancel();
    await _saveTask();
    // A flush runs before a sync and when the app goes to the background:
    // the moments the position has to be stored to reach the other devices,
    // or to survive the process.
    await _saveCursor();
  }

  void _onCursorChanged(int offset) => _currentCursor = offset;

  /// Store where the caret is in the open note, if it moved since the note
  /// was loaded (`tasks.cursor`, synced; see [NooDatabase.setTaskCursor]).
  /// Called when the note is left and from [_flushPendingSave].
  Future<void> _saveCursor() async {
    final taskId = _loadedTaskId;
    final cursor = _currentCursor;
    final db = _db;
    if (taskId == null || cursor == null || db == null) return;
    // A note never left anywhere opens at the top: still being there is no
    // move, and not worth a history row.
    if (cursor == (_loadedCursor ?? 0)) return;
    _loadedCursor = cursor;
    _pendingCursors[taskId] = cursor;
    try {
      await db.setTaskCursor(taskId, cursor);
    } catch (e) {
      // View state: losing it is not worth interrupting anyone.
      debugPrint('Editor: caret position not stored: $e');
    } finally {
      if (_pendingCursors[taskId] == cursor) _pendingCursors.remove(taskId);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Refresh the cached database handle; a database switch always clears the
    // selection (and thus saves + rebuilds) before this panel could save into
    // the wrong database.
    _db = ref.read(databaseProvider);
    _treeController = ref.read(taskTreeControllerProvider);
    final selectedId = ref.watch(selectedTaskIdProvider);

    // Handle selection change
    if (selectedId != _currentTaskId) {
      _onSelectionChanged(selectedId);
    }

    if (selectedId == null) {
      return _buildEmptyState(context);
    }
    return _buildTaskContent(context, selectedId);
  }

  Widget _buildTaskContent(BuildContext context, int selectedId) {
    final taskAsync = ref.watch(taskByIdProvider(selectedId));

    return taskAsync.when(
      loading: () {
        final loaded = _loadedTaskId;
        if (loaded == null) {
          return const Center(child: CircularProgressIndicator());
        }
        // The same task being re-read (a save's invalidate, a sync refresh)
        // keeps its editor as it is. A *different* task keeps the previous
        // document on screen too, so a switch does not flash a spinner — but
        // frozen: keystrokes made now would land in the old document and be
        // wiped, unsaved, when the new one arrives.
        return _buildEditor(
          context,
          loaded,
          _editorContent,
          frozen: loaded != selectedId,
        );
      },
      error: (e, st) =>
          Center(child: Text(context.l10n.editorErrorMessage('$e'))),
      data: (task) {
        if (task == null) {
          return Center(child: Text(context.l10n.editorTaskNotFound));
        }
        _handleTaskLoaded(task);
        return _buildEditor(context, task.id!, _editorContent);
      },
    );
  }

  void _onSelectionChanged(int? newId) {
    // Save current task before switching — its text, and where its caret
    // was. The editor still shows it: the new note's document arrives later.
    _saveCurrentContent();
    unawaited(_saveCursor());
    _currentTaskId = newId;
    _autoSaveTimer?.cancel();

    if (newId == null) {
      _loadedTaskId = null;
      _currentContent = null;
      _lastLoadedContent = null;
      _hasUnsavedChanges = false;
      _publishModified();
    }
  }

  void _handleTaskLoaded(Task task) {
    final taskId = task.id as int;
    if (_loadedTaskId != taskId) {
      _loadedTaskId = taskId;
      // Prefer content from a still-in-flight save over the DB read, which
      // may predate that save when switching tasks back and forth quickly.
      _currentContent = _pendingSaves.containsKey(taskId)
          ? _pendingSaves[taskId]
          : task.content;
      _lastLoadedContent = _currentContent;
      _editorContent = _currentContent;
      _hasUnsavedChanges = false;
      _loadedCursor = _pendingCursors[taskId] ?? task.cursor;
      // Set by the editor as it opens the document at [_loadedCursor].
      _currentCursor = null;
      _publishModified();
    } else if (!_hasUnsavedChanges &&
        !_pendingSaves.containsKey(taskId) &&
        task.content != _lastLoadedContent) {
      // The open task changed externally (e.g. a sync pulled remote edits)
      // — refresh the editor so stale content isn't re-saved over it.
      _currentContent = task.content;
      _lastLoadedContent = _currentContent;
      _editorContent = _currentContent;
    }
  }

  Widget _buildEmptyState(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.edit_note,
            size: 64,
            color: Theme.of(context).colorScheme.outline,
          ),
          const SizedBox(height: 16),
          Text(
            context.l10n.editorSelectTask,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEditor(
    BuildContext context,
    int taskId,
    String? html, {
    bool frozen = false,
  }) {
    // Toggled from the status bar, which sits below this panel in MainScreen.
    //
    // Phones have no status bar on the task screen and therefore no toggles:
    // there the sections are tabs of their own beside this one (see
    // [TaskEditorScreen]), so appending them here would show them twice — and
    // with no way to put them away again.
    final sectionsHere = !isCompactLayout(context);
    final timeExpanded = ref.watch(timeSectionExpandedProvider) &&
        sectionsHere &&
        ref.watch(settingsProvider.select((s) => s.timeTrackingEnabled));
    final attachmentsExpanded =
        ref.watch(attachmentsSectionExpandedProvider) && sectionsHere;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Rich text content editor - reused across tasks, content updates via didUpdateWidget
        Expanded(
          child: QuillEditorWrapper(
            initialContent: html,
            contentKey: taskId,
            taskId: taskId,
            frozen: frozen,
            focusNode: _editorFocusNode,
            onContentChanged: _onContentChanged,
            initialCursor: _loadedCursor,
            onCursorChanged: _onCursorChanged,
          ),
        ),
        // Time tracking stats — only while expanded from the status bar
        if (timeExpanded) TimeStatsPanel(taskId: taskId),
        // Attachments list — only while expanded from the status bar
        if (attachmentsExpanded) AttachmentsPanel(taskId: taskId),
      ],
    );
  }

  /// [_lastLoadedContent] in the editor's own form, and the value it was
  /// computed from — recomputed only when the saved text moves, not per
  /// keystroke.
  String? _savedCanonical;
  String? _savedCanonicalOf;
  bool _savedCanonicalValid = false;

  /// Whether [content], as the editor reports it, is what is already saved —
  /// an edit typed and then undone, by hand or with Ctrl+Z.
  bool _isSavedContent(String content) {
    final saved = _lastLoadedContent;
    if (content == saved) return true;
    if (!_savedCanonicalValid || _savedCanonicalOf != saved) {
      _savedCanonicalOf = saved;
      _savedCanonicalValid = true;
      try {
        _savedCanonical = editorCanonicalContent(saved);
      } catch (_) {
        _savedCanonical = null; // unreadable: never "back to saved"
      }
    }
    return content == _savedCanonical;
  }

  /// Called when Quill editor content changes
  void _onContentChanged(String content) {
    _currentContent = content;
    if (_loadedTaskId != null && _isSavedContent(content)) {
      // Back to what is saved: there is nothing to write. Without this the
      // note stayed "modified" and the auto-save wrote a history row — and so
      // a change for the next sync — for text identical to what was there.
      _autoSaveTimer?.cancel();
      // The saved string, not the editor's form of it: a save still to come
      // (switching notes, a flush) then sees nothing to do either.
      _currentContent = _lastLoadedContent;
      if (_hasUnsavedChanges && mounted) {
        setState(() => _hasUnsavedChanges = false);
        _publishModified();
      }
      return;
    }
    _scheduleAutoSave();
  }

  void _scheduleAutoSave() {
    if (!mounted) return;

    // Only call setState if state actually changed (avoid unnecessary rebuilds)
    if (!_hasUnsavedChanges) {
      setState(() {
        _hasUnsavedChanges = true;
      });
      _publishModified();
    }

    final autoSaveInterval = ref.read(settingsProvider).autoSaveIntervalSeconds;

    _autoSaveTimer?.cancel();
    _autoSaveTimer = Timer(
      Duration(seconds: autoSaveInterval),
      _saveTask,
    );
  }

  /// Synchronously captures content and starts an async save in the background.
  /// Does not block the UI — the new task renders immediately while the save
  /// runs. Errors surface via a SnackBar.
  void _saveCurrentContent({bool notifyErrors = true}) {
    if (_loadedTaskId == null || !_hasUnsavedChanges) return;

    // Cached handle, not ref.read: this also runs from dispose, where ref is
    // no longer usable.
    final db = _db;
    if (db == null) return;

    final taskIdToSave = _loadedTaskId!;
    final contentToSave = _currentContent;
    final base = _lastLoadedContent;
    final treeController = _treeController;
    // Skip the ancestor lookup when called from dispose — looking up a
    // deactivated widget's ancestor asserts in debug builds.
    final messenger =
        notifyErrors && mounted ? ScaffoldMessenger.maybeOf(context) : null;

    _lastLoadedContent = contentToSave;
    _hasUnsavedChanges = false;
    _publishModified();
    _pendingSaves[taskIdToSave] = contentToSave;

    unawaited(() async {
      try {
        final outcome = await db.saveEditedContent(taskIdToSave,
            content: contentToSave, base: base);
        final copy = outcome.conflictCopyTitle;
        if (copy != null) {
          treeController?.loadTree();
          _announceConflictCopy(messenger, copy);
        }
        // Drop the provider's pre-write snapshot — see [_saveTask]. Safe to do
        // here even though this method is reached from `build` (via
        // [_onSelectionChanged]): the await above lands in a later event loop
        // turn, so the frame is long finished.
        if (mounted) ref.invalidate(taskByIdProvider(taskIdToSave));
      } catch (e) {
        messenger?.showSnackBar(
          SnackBar(content: Text(appL10n.editorSaveFailed('$e'))),
        );
      } finally {
        // Only clear if no newer save for the same task superseded this one
        if (_pendingSaves[taskIdToSave] == contentToSave) {
          _pendingSaves.remove(taskIdToSave);
        }
      }
    }());
  }

  Future<void> _saveTask() async {
    if (_loadedTaskId == null || !_hasUnsavedChanges) return;

    final taskIdToSave = _loadedTaskId!;
    final contentToSave = _currentContent;
    final base = _lastLoadedContent;

    final db = _db;
    if (db == null) return;

    _pendingSaves[taskIdToSave] = contentToSave;
    // The base moves *before* the write, as in [_saveCurrentContent]: a flush
    // (sync, MCP, exit) or a task switch that arrives while this write is in
    // flight issues a second save, and with the old base that save would
    // merge the text typed since against this very write — spans that
    // overlap by construction, so it would come back as a conflict copy of
    // the user's own text from a second earlier.
    _lastLoadedContent = contentToSave;
    EditorSaveOutcome outcome;
    try {
      outcome = await db.saveEditedContent(taskIdToSave,
          content: contentToSave, base: base);
    } catch (_) {
      // Nothing was written, so the next attempt starts from the old base.
      if (_loadedTaskId == taskIdToSave && _lastLoadedContent == contentToSave) {
        _lastLoadedContent = base;
        // Text typed back to [contentToSave] while the write was failing was
        // taken for saved (see [_onContentChanged]); it is not.
        if (!_hasUnsavedChanges && _currentContent != base && mounted) {
          setState(() => _hasUnsavedChanges = true);
          _publishModified();
        }
      }
      rethrow;
    } finally {
      if (_pendingSaves[taskIdToSave] == contentToSave) {
        _pendingSaves.remove(taskIdToSave);
      }
    }

    if (!mounted) return;

    // The write is for a task this panel may no longer be showing: a timer
    // save that was still in flight when the user clicked another task. What
    // was saved is handed to [taskByIdProvider] for when they come back, and
    // the outcome is still announced, but the editor's own bookkeeping now
    // describes the *new* task — moving its base to the old task's text would
    // make the new task's next save merge two unrelated documents, and write
    // the new task's original out as a conflict copy.
    final stillShowing = _loadedTaskId == taskIdToSave;
    {
      // [taskByIdProvider] is a FutureProvider, so `task.content` is whatever
      // was read at the last invalidation — it does not re-read after a write.
      // Leaving that snapshot in place makes the next rebuild read this very
      // save back as an *external* change: `_lastLoadedContent` has just moved
      // to the new text and `_hasUnsavedChanges` has just been cleared, so
      // every clause of the guard in [_handleTaskLoaded] passes and the editor
      // is rolled back to the pre-save content, losing whatever was typed.
      //
      // After a merge the stored content is not [contentToSave], and that same
      // re-read is what brings the merge into the editor: `_lastLoadedContent`
      // stays at what was saved, so the guard sees an external change. If more
      // was typed meanwhile it does not reload, and the next save merges that
      // typing against [contentToSave] in turn.
      ref.invalidate(taskByIdProvider(taskIdToSave));
      final copy = outcome.conflictCopyTitle;
      if (copy != null) {
        _treeController?.loadTree();
        _announceConflictCopy(ScaffoldMessenger.maybeOf(context), copy);
      } else if (outcome.merged) {
        _announceMerge(ScaffoldMessenger.maybeOf(context));
      }

      if (!stillShowing) return;
      setState(() {
        // Only mark the editor clean if nothing was typed while the write was
        // in flight. Clearing the flag unconditionally would strand those
        // keystrokes: the auto-save timer rescheduled by _onContentChanged
        // returns early on !_hasUnsavedChanges, so they'd never reach disk.
        if (_currentContent == contentToSave) {
          _hasUnsavedChanges = false;
        }
      });
      _publishModified();
    }
  }

  /// The note was changed elsewhere while this editor held unsaved text, and
  /// both edits were merged (see [NooDatabase.saveEditedContent]).
  static void _announceMerge(ScaffoldMessengerState? messenger) {
    messenger?.showSnackBar(SnackBar(
      content: Text(appL10n.editorChangesMerged),
      duration: const Duration(seconds: 4),
    ));
  }

  /// The note was rewritten elsewhere (a sync, an AI agent) while this editor
  /// held unsaved text; the editor's text was saved and the other version kept
  /// as [copyTitle] (see [NooDatabase.saveEditedContent]).
  static void _announceConflictCopy(
      ScaffoldMessengerState? messenger, String copyTitle) {
    messenger?.showSnackBar(SnackBar(
      content: Text(appL10n.editorConflictCopyKept(copyTitle)),
      duration: const Duration(seconds: 8),
    ));
  }
}
