import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database/database.dart';
import '../../l10n/l10n.dart';
import 'providers.dart';

/// The bookmark: one note the user can jump back to from a toolbar button.
///
/// Per database and per device, like the tree's expand state
/// ([UiStateStore]): it is kept in the database's `properties` table, which
/// is not history-tracked, so it never reaches sync — a bookmark is where
/// *this* person on *this* device wants to get back to. The note is stored by
/// worldId, which survives a re-import or a copy of the file; the provider
/// exposes the local row id, or null when there is no bookmark.
///
/// The button that jumps to it is shown only while there is one.
final bookmarkProvider =
    NotifierProvider<BookmarkNotifier, int?>(BookmarkNotifier.new);

class BookmarkNotifier extends Notifier<int?> {
  /// Property key holding the bookmarked note's worldId; empty for none.
  static const String propertyKey = 'ui_bookmark';

  NooDatabase? _db;

  @override
  int? build() {
    final db = ref.watch(databaseProvider);
    _db = db;
    if (db != null) _load(db);
    return null;
  }

  Future<void> _load(NooDatabase db) async {
    try {
      final worldId = await db.getProperty(propertyKey);
      if (worldId == null || worldId.isEmpty) return;
      final task = await db.getTaskByWorldId(worldId);
      if (!ref.mounted || _db != db) return;
      // A note deleted since — here or on another device — leaves no
      // bookmark rather than a button that leads nowhere.
      state = task != null && task.removed == 0 ? task.id : null;
    } catch (_) {
      // View state: unreadable is the same as absent.
    }
  }

  /// Bookmark [taskId], replacing any earlier bookmark.
  Future<void> set(int taskId) async {
    final db = _db;
    if (db == null) return;
    final task = await db.getTaskById(taskId);
    if (task == null || !ref.mounted || _db != db) return;
    await db.setProperty(propertyKey, task.worldId);
    if (ref.mounted && _db == db) state = taskId;
  }

  Future<void> clear() async {
    final db = _db;
    if (db == null) return;
    await db.setProperty(propertyKey, '');
    if (ref.mounted && _db == db) state = null;
  }

  /// Bookmark [taskId], or remove the bookmark if it is already that note.
  Future<void> toggle(int taskId) => state == taskId ? clear() : set(taskId);

  /// The bookmarked note's id if it still exists; clears a bookmark whose
  /// note has been deleted since it was set.
  Future<int?> resolve() async {
    final id = state;
    final db = _db;
    if (id == null || db == null) return null;
    final task = await db.getTaskById(id);
    if (task != null && task.removed == 0) return id;
    await clear();
    return null;
  }
}

/// The bookmarked note's title as the tree shows it, or null when the toolbar
/// button should not be there: no bookmark, no tree yet, or the note is no
/// longer in the tree — deleted here, or by a sync from another device.
/// Read from the tree so the button's tooltip follows a rename as it is
/// typed, like [selectedTaskTitleProvider].
final bookmarkTitleProvider = Provider<String?>((ref) {
  final taskId = ref.watch(bookmarkProvider);
  final controller = ref.watch(taskTreeControllerProvider);
  if (taskId == null || controller == null) return null;
  final node = controller.findNode(taskId);
  if (node == null) return null;
  final title = node.title.trim();
  return title.isEmpty ? appL10n.commonUntitled : title;
});
