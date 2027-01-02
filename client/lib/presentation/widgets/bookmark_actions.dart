import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/platform_info.dart';
import '../../l10n/l10n.dart';
import '../providers/bookmark_provider.dart';
import '../providers/providers.dart';
import '../screens/task_editor_screen.dart';

/// Actions on the bookmark ([bookmarkProvider]) shared by the toolbar
/// buttons and the menus.

/// Select the bookmarked note and bring it into view; on a phone, open it.
Future<void> goToBookmark(BuildContext context, WidgetRef ref) async {
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final compact = isCompactLayout(context);
  final gone = context.l10n.bookmarkGone;
  final taskId = await ref.read(bookmarkProvider.notifier).resolve();
  if (taskId == null) {
    messenger?.showSnackBar(SnackBar(content: Text(gone)));
    return;
  }
  final reveal = ref.read(taskRevealProvider);
  if (reveal != null) {
    unawaited(reveal(taskId));
  } else {
    ref.read(taskTreeControllerProvider)?.revealNode(taskId);
  }
  ref.read(selectedTaskIdProvider.notifier).value = taskId;
  // Compact layouts have no editor pane: the note opens full-screen, the way
  // tapping it in the tree does.
  if (compact) {
    await navigator.push(
      MaterialPageRoute(builder: (_) => const TaskEditorScreen()),
    );
  }
}

/// Bookmark the note selected in the tree, or remove the bookmark from it —
/// the Tools menu's entry.
Future<void> toggleBookmarkOnSelected(BuildContext context, WidgetRef ref) async {
  final id = ref.read(selectedTaskIdProvider);
  if (id == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.appSelectTaskFirst)),
    );
    return;
  }
  await ref.read(bookmarkProvider.notifier).toggle(id);
}

/// The menu label for toggling the bookmark on [taskId].
String bookmarkToggleLabel(BuildContext context, int? bookmarkId, int? taskId) =>
    taskId != null && bookmarkId == taskId
        ? context.l10n.bookmarkRemove
        : context.l10n.bookmarkSet;
