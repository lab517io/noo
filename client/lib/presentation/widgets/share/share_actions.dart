import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/utils/attachment_uri.dart';
import '../../../core/utils/byte_format.dart';
import '../../../core/utils/content_append.dart';
import '../../../core/utils/content_utils.dart';
import '../../../core/utils/platform_info.dart';
import '../../../core/utils/share_utils.dart';
import '../../../l10n/l10n.dart';
import '../../../platform/share_intake.dart';
import '../../providers/providers.dart';
import '../../providers/settings_provider.dart';
import '../../screens/task_editor_screen.dart';
import '../attachments/attachment_actions.dart';
import 'share_target_dialog.dart';

/// The Android share sheet, both ways: material other apps share *to* Noo
/// lands in a note ([receiveShare]); a note goes out to other apps
/// ([shareNote]).

/// The largest single file accepted from a share. The bytes cross the
/// platform channel and are written to the database whole — attachments are
/// BLOBs, not files — so a file this size is already several times that in
/// memory for a moment.
const int kMaxSharedItemBytes = 100 * 1024 * 1024;

/// One line saying what arrived: "Text, 2 images, 1 file".
String describeShare(AppLocalizations l10n, SharedPayload payload) {
  final images = payload.items.where((i) => i.isInlineImage).length;
  final files = payload.items.length - images;
  return [
    if (payload.text != null) l10n.shareReceiveText,
    if (images > 0) l10n.shareReceiveImages(images),
    if (files > 0) l10n.shareReceiveFiles(files),
  ].join(', ');
}

/// Ask where [payload] should go, then put it there: its text and images into
/// the note's text, every other file into its attachments. Afterwards the note
/// is selected and, on a phone, opened, so the user sees what was added.
///
/// Called only with a database open — [MainScreen] holds a share back until
/// then.
Future<void> receiveShare(
  BuildContext context,
  WidgetRef ref,
  SharedPayload payload,
) async {
  final l10n = context.l10n;
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final compact = isCompactLayout(context);

  final destination = await showShareTargetDialog(
    context,
    summary: describeShare(l10n, payload),
  );
  if (destination == null || !context.mounted) return;

  final db = ref.read(databaseProvider);
  final repo = ref.read(attachmentRepositoryProvider);
  final tree = ref.read(taskTreeControllerProvider);
  if (db == null || repo == null || tree == null) return;

  // Whatever the editor has not saved yet goes in first: the note may be the
  // one open, and its next auto-save must not land on top of the share.
  final flush = ref.read(editorFlushProvider);
  if (flush != null) {
    try {
      await flush();
    } catch (_) {}
  }
  if (!context.mounted) return;

  unawaited(showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: [
            const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 3),
            ),
            const SizedBox(width: 20),
            Expanded(child: Text(l10n.shareReceiveAdding)),
          ],
        ),
      ),
    ),
  ));

  final skipped = <String>[];
  late final int taskId;
  String title = '';
  Object? failure;
  try {
    if (destination.newNote) {
      taskId = await tree.createTask(parentId: destination.taskId);
      title = titleForShare(
        subject: payload.subject,
        text: payload.text,
        fallback: payload.items.isEmpty ? null : payload.items.first.name,
      );
    } else {
      taskId = destination.taskId!;
    }

    final images = <String>[];
    for (final item in payload.items) {
      final size = item.size;
      if (size != null && size > kMaxSharedItemBytes) {
        skipped.add(item.name);
        continue;
      }
      final Uint8List bytes;
      try {
        bytes = await ShareIntake.read(item);
      } catch (_) {
        skipped.add(item.name);
        continue;
      }
      if (bytes.length > kMaxSharedItemBytes) {
        skipped.add(item.name);
        continue;
      }
      final attachment = await repo.createAttachment(
        taskId: taskId,
        filename: item.name,
        content: bytes,
      );
      if (item.isInlineImage) images.add(attachmentUri(attachment.worldId.value));
    }

    // A subject some apps send with a link (the page's title) is worth
    // keeping above it; one the text already starts with is not.
    var text = payload.text;
    final subject = payload.subject;
    if (text != null &&
        subject != null &&
        !destination.newNote &&
        !text.trimLeft().startsWith(subject.trim())) {
      text = '$subject\n$text';
    }

    final task = await db.getTaskById(taskId);
    if (text != null || images.isNotEmpty || destination.newNote) {
      await db.updateTask(
        taskId,
        title: destination.newNote ? title : null,
        content: text != null || images.isNotEmpty
            ? appendToContent(
                task?.content,
                text: text,
                imageSources: images,
                fontFamily: ref.read(settingsProvider).pasteFontFamily,
              )
            : null,
      );
    }
    if (!destination.newNote) title = task?.title ?? '';
  } catch (e) {
    failure = e;
  } finally {
    // The progress dialog: the topmost route, opened above.
    if (navigator.mounted) navigator.pop();
  }

  if (failure != null) {
    debugPrint('Share: could not add the shared material: $failure');
    messenger?.showSnackBar(
      SnackBar(content: Text(l10n.shareReceiveFailed(failure.toString()))),
    );
    // A note created for the share may already exist; show it in the tree.
    await tree.loadTree();
    return;
  }

  // The refreshes every write from outside the editor makes (see the MCP
  // listener): the tree's titles, the open editor, the attachment list.
  await tree.loadTree();
  ref.invalidate(taskByIdProvider);
  refreshAttachments(ref, taskId);

  final reveal = ref.read(taskRevealProvider);
  if (reveal != null) {
    unawaited(reveal(taskId));
  } else {
    tree.revealNode(taskId);
  }
  ref.read(selectedTaskIdProvider.notifier).value = taskId;

  messenger?.showSnackBar(SnackBar(
    content: Text([
      l10n.shareReceiveAdded(title.trim().isEmpty ? l10n.commonUntitled : title),
      if (skipped.isNotEmpty)
        l10n.shareReceiveSkipped(
          skipped.length,
          skipped.join(', '),
          formatBytes(kMaxSharedItemBytes),
        ),
    ].join('\n')),
  ));

  // Phones have no editor pane: open the note, as tapping it would. Whatever
  // note screen was open goes first, rather than stacking a second one.
  if (compact && navigator.mounted) {
    navigator.popUntil((route) => route.isFirst);
    await navigator.push(
      MaterialPageRoute(builder: (_) => const TaskEditorScreen()),
    );
  }
}

/// Send the note [taskId] to another app through the system share sheet: its
/// title and text as text, its attachments — the images in its text among
/// them — as files.
///
/// Phones and tablets only; the desktop has export and publishing.
Future<void> shareNote(BuildContext context, WidgetRef ref, int taskId) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final nothing = context.l10n.shareNothingToShare;

  // Share what the note says now, not what it said at the last auto-save.
  final flush = ref.read(editorFlushProvider);
  if (flush != null) {
    try {
      await flush();
    } catch (_) {}
  }

  final db = ref.read(databaseProvider);
  final repo = ref.read(attachmentRepositoryProvider);
  if (db == null) return;
  final task = await db.getTaskById(taskId);
  if (task == null) return;

  final title = task.title.trim();
  final body = extractPlaintext(task.content).trim();
  final text = [
    if (title.isNotEmpty) title,
    if (body.isNotEmpty) body,
  ].join('\n\n');

  final files = <XFile>[];
  if (repo != null) {
    final attachments = await repo.getAttachmentsForTask(taskId);
    // Its own folder per share: two attachments may carry the same name.
    final folder = attachments.isEmpty ? null : await newShareFolder();
    for (final attachment in attachments) {
      // Bytes not fetched from another device yet are not here to send.
      if (attachment.pendingDownload) continue;
      try {
        final loaded = await repo.loadAttachmentContent(attachment);
        final bytes = loaded.content;
        if (bytes == null) continue;
        files.add(XFile(await stageInFolder(folder!, attachment.filename, bytes)));
      } catch (e) {
        debugPrint('Share: attachment ${attachment.filename} skipped: $e');
      }
    }
  }

  if (text.isEmpty && files.isEmpty) {
    messenger?.showSnackBar(SnackBar(content: Text(nothing)));
    return;
  }

  await SharePlus.instance.share(ShareParams(
    text: text.isEmpty ? null : text,
    subject: title.isEmpty ? null : title,
    files: files.isEmpty ? null : files,
  ));
}
