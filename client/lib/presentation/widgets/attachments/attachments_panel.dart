import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/utils/attachment_uri.dart';
import '../../../core/utils/file_picker_options.dart';
import '../../../core/utils/platform_info.dart';
import '../../../core/utils/safe_filename.dart';
import '../../../core/utils/save_dialog.dart';
import '../../../core/utils/share_utils.dart';
import '../../../domain/entities/attachment.dart';
import '../../providers/attachment_playback_provider.dart';
import '../../providers/providers.dart';
import '../../providers/voice_memo_provider.dart';
import '../task_editor/voice_memo_ops.dart';
import 'attachment_actions.dart';
import 'attachment_preview.dart';
import '../../../l10n/l10n.dart';
import '../app_zoom.dart';

/// Attachment list for the selected task.
///
/// Body only — the section header moved into the editor status bar, which owns
/// the expand/collapse toggle, the file count badge and the add button. This
/// widget is mounted only while the section is expanded, so the list query
/// still runs only on demand.
class AttachmentsPanel extends ConsumerStatefulWidget {
  final int taskId;

  /// Take all the height the parent offers instead of capping the list.
  ///
  /// The cap suits a strip below a desktop editor, which is borrowing the
  /// editor's room; it is wrong for the phone task screen's Files tab, where
  /// the list *is* the screen and a cap would leave the rest of it blank.
  final bool fillHeight;

  const AttachmentsPanel({
    super.key,
    required this.taskId,
    this.fillHeight = false,
  });

  @override
  ConsumerState<AttachmentsPanel> createState() => _AttachmentsPanelState();
}

class _AttachmentsPanelState extends ConsumerState<AttachmentsPanel> {
  /// Attachment ids whose image preview is open. Kept here rather than in the
  /// tile so the state survives the list rebuilding after a rename or a sync.
  final Set<int> _expandedIds = {};

  @override
  Widget build(BuildContext context) {
    final attachmentsAsync = ref.watch(taskAttachmentsProvider(widget.taskId));

    return Container(
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: Theme.of(context).dividerColor),
        ),
      ),
      child: attachmentsAsync.when(
        loading: () => const Padding(
          padding: EdgeInsets.all(16),
          child: Center(
            child: SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
        error: (e, st) => Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(Icons.error,
                  size: 16, color: Theme.of(context).colorScheme.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  context.l10n.attachLoadFailed('$e'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
        data: (attachments) => attachments.isEmpty
            ? _buildEmptyState(context)
            : _buildAttachmentsList(context, attachments),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          Icon(
            Icons.attachment,
            size: 48,
            color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.5),
          ),
          const SizedBox(height: 8),
          Text(
            context.l10n.attachNone,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () => addAttachments(ref, widget.taskId),
            icon: const Icon(Icons.add),
            label: Text(context.l10n.attachAddFile),
          ),
        ],
      ),
    );
  }

  Widget _buildAttachmentsList(BuildContext context, List<Attachment> attachments) {
    // "Transcribe" only appears once a model is actually on disk: offering it
    // otherwise would be a menu item whose only effect is an error.
    final transcriptionReady =
        ref.watch(voiceMemoModelReadyProvider).value ?? false;
    return Container(
      // Previews make rows much taller than a bare file list, so the section
      // gets more room before it starts scrolling.
      constraints: widget.fillHeight
          ? const BoxConstraints.expand()
          : const BoxConstraints(maxHeight: 320),
      child: ListView.builder(
        // Only when the height is borrowed from the editor: given a height of
        // its own the list must fill it, and a shrink-wrapped list would size
        // itself to its rows and leave the rest blank.
        shrinkWrap: !widget.fillHeight,
        itemCount: attachments.length,
        itemBuilder: (context, index) {
          final attachment = attachments[index];
          final id = attachment.id;
          return _AttachmentTile(
            attachment: attachment,
            expanded: id != null && _expandedIds.contains(id),
            onToggleExpanded: id == null ? null : () => _toggleExpanded(id),
            onExport: () => _exportAttachment(attachment),
            onDelete: () => _deleteAttachment(attachment),
            onRename: () => _renameAttachment(attachment),
            onOpen:
                isMobilePlatform ? () => _openAttachment(attachment) : null,
            onTranscribe: attachment.isAudio && transcriptionReady
                ? () => _transcribeAttachment(attachment)
                : null,
          );
        },
      ),
    );
  }

  /// Transcribe [attachment] and insert the text into the open note.
  ///
  /// The editor's controller is published by the mounted task editor; when no
  /// editor is on screen, or it has moved to another task by the time the
  /// text is ready, the op reports that rather than writing into the wrong
  /// note.
  Future<void> _transcribeAttachment(Attachment attachment) async {
    await transcribeStoredMemo(context, ref, memo: attachment);
  }

  void _toggleExpanded(int id) {
    setState(() {
      if (!_expandedIds.remove(id)) _expandedIds.add(id);
    });
  }

  /// Load an attachment's bytes, or show a snackbar and return null.
  ///
  /// An attachment whose bytes have not arrived yet is fetched here rather
  /// than left until the next sync: after an exchange only a bounded slice of
  /// the pending attachments is pulled, so opening one is the other way it
  /// gets asked for (docs/P2P_SYNC.md \u00a73.5).
  Future<List<int>?> _loadContent(Attachment attachment) async {
    final repo = ref.read(attachmentRepositoryProvider);
    if (repo == null) return null;

    var withContent = attachment.contentLoaded
        ? attachment
        : await repo.loadAttachmentContent(attachment);

    if (withContent.content == null && attachment.pendingDownload) {
      final fetched = await _downloadNow(attachment);
      if (fetched && mounted) {
        withContent = await repo.loadAttachmentContent(attachment);
      }
    }

    if (withContent.content == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(attachment.pendingDownload
                ? context.l10n.attachNotDownloaded
                : context.l10n.attachContentLoadFailed),
          ),
        );
      }
      return null;
    }
    return withContent.content!;
  }

  /// Pull one attachment's bytes on demand, with a progress dialog \u2014 it is a
  /// network round trip on a file that may be large, so it must not look like
  /// the app simply stopped responding to the tap.
  Future<bool> _downloadNow(Attachment attachment) async {
    final sync = ref.read(syncServiceProvider);
    final id = attachment.id;
    if (sync == null || id == null) return false;

    // Captured before the await: if this panel is disposed while the download
    // runs, `Navigator.of(context)` would no longer be reachable and the
    // progress dialog would be left on screen with nothing to dismiss it. The
    // root navigator, because that is where showDialog puts the route.
    final navigator = Navigator.of(context, rootNavigator: true);
    // The barrier flag does not cover the Android back button, and a pop
    // after the dialog has already gone would take whatever route is on top
    // instead \u2014 the task screen, or a dialog opened since. So the dialog
    // refuses to pop on its own, and the finally only dismisses it while it
    // is still up.
    //
    // Dismissed by its own route, not by `navigator.pop()`: pop takes the
    // topmost route, and anything pushed over this dialog while the download
    // ran \u2014 the F5 sync dialog, the window's close prompt \u2014 would be the one
    // to go, leaving a dialog that refuses to pop on screen for good.
    var dialogOpen = true;
    ModalRoute<void>? dialogRoute;
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        dialogRoute = ModalRoute.of(dialogContext);
        return PopScope(
          canPop: false,
          child: AlertDialog(
            content: Row(
              children: [
                const CircularProgressIndicator(),
                const SizedBox(width: 16),
                Expanded(
                    child: Text(dialogContext.l10n.attachDownloading)),
              ],
            ),
          ),
        );
      },
    ).whenComplete(() => dialogOpen = false));
    try {
      return await sync.fetchAttachmentNow(id);
    } finally {
      if (dialogOpen) _dismissProgressDialog(navigator, dialogRoute);
    }
  }

  /// Take the progress dialog down wherever it sits in the stack. On top it
  /// pops normally, with its animation; buried under a later route it is
  /// removed in place, and that route stays.
  static void _dismissProgressDialog(
    NavigatorState navigator,
    ModalRoute<void>? route,
  ) {
    if (route == null) {
      // The builder has not run \u2014 the fetch returned before the first frame
      // drew the dialog. Nothing can be above it yet.
      navigator.pop();
    } else if (route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }

  Future<void> _exportAttachment(Attachment attachment) async {
    final l10n = context.l10n;
    final content = await _loadContent(attachment);
    if (content == null) return;

    // Scoped storage has no arbitrary save paths — hand off via share sheet.
    if (isMobilePlatform) {
      await shareBytes(filename: attachment.filename, bytes: content);
      return;
    }

    // Ask user where to save. file_picker performs the write itself.
    final saved = await FilePicker.saveFile(
      dialogTitle: l10n.attachExportDialogTitle,
      fileName: attachment.filename,
      bytes: Uint8List.fromList(content),
      windowsOptions: kModalWindowsOptions,
      linuxOptions: kModalLinuxOptions,
    );

    if (saved == null) return;

    if (mounted) {
      final shown = savedFilePath(saved) ?? attachment.filename;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(context.l10n.attachExported(p.basename(shown)))),
      );
    }
  }

  /// Mobile: stage the attachment in the temp dir and hand it to whatever app
  /// claims the file type (the on-device equivalent of double-click-to-open).
  Future<void> _openAttachment(Attachment attachment) async {
    final content = await _loadContent(attachment);
    if (content == null) return;

    final tmp = await getTemporaryDirectory();
    final dir = Directory(p.join(tmp.path, 'attachments'));
    await dir.create(recursive: true);
    // The name is the user's — or another device's — free text, so it may not
    // pick the directory: see [safeFilename].
    final path = p.join(dir.path, safeFilename(attachment.filename));
    await File(path).writeAsBytes(content, flush: true);

    final result = await OpenFilex.open(path);
    if (result.type != ResultType.done && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content:
                Text(context.l10n.attachNoAppCanOpen(attachment.filename))),
      );
    }
  }

  /// Whether the note of the task owning [attachment] still shows it as an
  /// inline image.
  ///
  /// The editor is flushed first so the check reads what the user sees, not
  /// the content as of the last auto-save tick — an image pasted a second ago
  /// is in the controller and nowhere else yet.
  Future<bool> _isReferencedByNote(Attachment attachment) async {
    try {
      await ref.read(editorFlushProvider)?.call();
    } catch (_) {
      // A failed flush leaves the stored content to answer; better a check on
      // slightly stale text than no check.
    }
    if (!mounted) return false;
    final db = ref.read(databaseProvider);
    if (db == null) return false;
    final task = await db.getTaskById(attachment.taskId);
    return attachmentRefsInContent(task?.content)
        .contains(attachment.worldId.value);
  }

  Future<void> _deleteAttachment(Attachment attachment) async {
    // An image the note still shows is refused rather than deleted: the
    // embed would turn into "Image not available" with nothing to say why.
    // The image's own menu in the editor is the place to take both away at
    // once (see `deleteImage`), or to detach the picture from the text first.
    if (await _isReferencedByNote(attachment)) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.l10n.attachImageInNoteTitle),
          content: Text(
            context.l10n.attachImageInNoteBody(attachment.filename),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(context.l10n.commonOk),
            ),
          ],
        ),
      );
      return;
    }
    if (!mounted) return;

    // Confirm deletion
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.attachDeleteTitle),
        content:
            Text(context.l10n.attachDeleteConfirm(attachment.filename)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.commonDelete),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    final repo = ref.read(attachmentRepositoryProvider);
    if (repo == null || attachment.id == null) return;

    // Free the audio device first: the player would otherwise keep streaming
    // from a row the server no longer serves.
    await ref
        .read(audioPlaybackProvider.notifier)
        .stopIfPlaying(attachment.worldId.value);

    await repo.deleteAttachment(attachment.id!);
    if (!mounted) return;
    _expandedIds.remove(attachment.id);
    refreshAttachments(ref, widget.taskId);
  }

  Future<void> _renameAttachment(Attachment attachment) async {
    final controller = TextEditingController(text: attachment.filename);

    final String? newName;
    try {
      newName = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.l10n.attachRenameTitle),
          content: TextField(
            contextMenuBuilder: zoomAwareContextMenu,
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              labelText: context.l10n.attachFileName,
            ),
            onSubmitted: (value) => Navigator.of(context).pop(value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(context.l10n.commonCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(controller.text),
              child: Text(context.l10n.commonRename),
            ),
          ],
        ),
      );
    } finally {
      controller.dispose();
    }

    if (newName == null || newName.isEmpty || newName == attachment.filename) {
      return;
    }
    if (!mounted) return;

    final repo = ref.read(attachmentRepositoryProvider);
    if (repo == null) return;

    await repo.updateAttachment(attachment.copyWith(filename: newName));
    if (!mounted) return;
    refreshAttachments(ref, widget.taskId);
  }
}

/// Individual attachment tile with context menu.
///
/// Images and audio preview in place: an image shows a thumbnail and expands to
/// a full-width preview, audio carries transport controls under its name.
class _AttachmentTile extends StatelessWidget {
  final Attachment attachment;
  final bool expanded;
  final VoidCallback? onToggleExpanded;
  final VoidCallback onExport;
  final VoidCallback onDelete;
  final VoidCallback onRename;

  /// Mobile only: open the attachment in another app. When set, "Export"
  /// becomes "Share" and tapping the tile opens instead of exporting.
  final VoidCallback? onOpen;

  /// Run the memo through the transcriber and put the text in the note. Only
  /// offered for audio, and only when a model is downloaded — this is how a
  /// memo recorded on another device, or before a model existed, gets text.
  final VoidCallback? onTranscribe;

  const _AttachmentTile({
    required this.attachment,
    required this.expanded,
    required this.onToggleExpanded,
    required this.onExport,
    required this.onDelete,
    required this.onRename,
    this.onOpen,
    this.onTranscribe,
  });

  /// Only images expand; audio is already fully controllable from the row.
  bool get _canExpand => attachment.isImage && onToggleExpanded != null;

  IconData _getFileIcon() {
    if (attachment.isImage) {
      return Icons.image;
    } else if (attachment.isAudio) {
      return Icons.audio_file;
    } else if (attachment.isDocument) {
      return Icons.description;
    } else {
      switch (attachment.extension) {
        case 'zip':
        case 'rar':
        case 'tar':
        case 'gz':
        case '7z':
          return Icons.archive;
        case 'mp4':
        case 'avi':
        case 'mkv':
        case 'mov':
          return Icons.video_file;
        case 'xls':
        case 'xlsx':
        case 'csv':
          return Icons.table_chart;
        default:
          return Icons.insert_drive_file;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildRow(context),
        if (attachment.isImage && expanded)
          AttachmentImagePreview(attachment: attachment),
        if (attachment.isAudio) AttachmentAudioBar(attachment: attachment),
      ],
    );
  }

  Widget _buildRow(BuildContext context) {
    return ListTile(
      dense: true,
      leading: attachment.isImage
          ? AttachmentThumbnail(attachment: attachment)
          : Icon(_getFileIcon(), size: 24),
      title: Text(
        attachment.filename,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_canExpand)
            IconButton(
              iconSize: 20,
              visualDensity: VisualDensity.compact,
              tooltip: expanded
                  ? context.l10n.attachHidePreview
                  : context.l10n.attachShowPreview,
              icon: Icon(expanded ? Icons.expand_less : Icons.expand_more),
              onPressed: onToggleExpanded,
            ),
          _buildMenu(context),
        ],
      ),
      // Tapping an image toggles its preview. Otherwise the tap keeps the
      // platform default: export on desktop, open in another app on mobile
      // (sharing lives in the menu there).
      onTap: _canExpand ? onToggleExpanded : (onOpen ?? onExport),
    );
  }

  Widget _buildMenu(BuildContext context) {
    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_vert, size: 20),
      onSelected: (value) {
        switch (value) {
          case 'open':
            onOpen?.call();
            break;
          case 'export':
            onExport();
            break;
          case 'rename':
            onRename();
            break;
          case 'transcribe':
            onTranscribe?.call();
            break;
          case 'delete':
            onDelete();
            break;
        }
      },
      itemBuilder: (context) => [
        if (onOpen != null)
          PopupMenuItem(
            value: 'open',
            child: ListTile(
              leading: const Icon(Icons.open_in_new),
              title: Text(context.l10n.commonOpen),
              dense: true,
              contentPadding: EdgeInsets.zero,
            ),
          ),
        PopupMenuItem(
          value: 'export',
          child: ListTile(
            leading: Icon(onOpen != null ? Icons.share : Icons.download),
            title: Text(onOpen != null
                ? context.l10n.attachShare
                : context.l10n.attachExport),
            dense: true,
            contentPadding: EdgeInsets.zero,
          ),
        ),
        if (onTranscribe != null)
          PopupMenuItem(
            value: 'transcribe',
            child: ListTile(
              leading: const Icon(Icons.transcribe),
              title: Text(context.l10n.attachTranscribe),
              dense: true,
              contentPadding: EdgeInsets.zero,
            ),
          ),
        PopupMenuItem(
          value: 'rename',
          child: ListTile(
            leading: const Icon(Icons.edit),
            title: Text(context.l10n.commonRename),
            dense: true,
            contentPadding: EdgeInsets.zero,
          ),
        ),
        PopupMenuItem(
          value: 'delete',
          child: ListTile(
            leading: const Icon(Icons.delete),
            title: Text(context.l10n.commonDelete),
            dense: true,
            contentPadding: EdgeInsets.zero,
          ),
        ),
      ],
    );
  }
}
