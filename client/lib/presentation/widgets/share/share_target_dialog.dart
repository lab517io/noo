import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/noo_chrome.dart';
import '../../../core/utils/platform_info.dart';
import '../../../data/database/database.dart';
import '../../../l10n/l10n.dart';
import '../../providers/bookmark_provider.dart';
import '../../providers/providers.dart';
import '../dialogs/classic_form.dart';

/// Where shared material goes: into the note [taskId], or into a new note
/// created inside it — at the top level when [taskId] is null.
class ShareDestination {
  final int? taskId;
  final bool newNote;

  const ShareDestination({required this.taskId, required this.newNote});
}

/// Ask where to put what another app shared. [summary] says what arrived
/// ("Text, 2 images"). Null when the user cancels.
///
/// The bookmark, when there is one, is offered above the tree and chosen to
/// begin with: it is the note the user keeps coming back to, which makes it
/// the natural inbox. Failing that, the note selected in the tree.
Future<ShareDestination?> showShareTargetDialog(
  BuildContext context, {
  required String summary,
}) {
  return showDialog<ShareDestination>(
    context: context,
    builder: (_) => _ShareTargetDialog(summary: summary),
  );
}

class _ShareTargetDialog extends ConsumerStatefulWidget {
  const _ShareTargetDialog({required this.summary});

  final String summary;

  @override
  ConsumerState<_ShareTargetDialog> createState() => _ShareTargetDialogState();
}

class _ShareTargetDialogState extends ConsumerState<_ShareTargetDialog> {
  /// Children by parent id; the top level is keyed by null.
  final Map<int?, List<TaskOutlineRow>> _children = {};
  final Map<int, TaskOutlineRow> _byId = {};
  final Set<int> _expanded = {};

  int? _bookmarkId;
  int? _chosen;
  bool _newNote = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final db = ref.read(databaseProvider);
    final bookmark = await ref.read(bookmarkProvider.notifier).resolve();
    // One read of the whole outline, titles only, as the MCP branch picker
    // does: walking it again per expanded node would cost more than it saves.
    final rows = db == null ? const <TaskOutlineRow>[] : await db.getTaskOutline();
    if (!mounted) return;

    setState(() {
      for (final row in rows) {
        _byId[row.id] = row;
        _children.putIfAbsent(row.parentId, () => []).add(row);
      }
      _bookmarkId = bookmark != null && _byId.containsKey(bookmark) ? bookmark : null;
      final selected = ref.read(selectedTaskIdProvider);
      _chosen = _bookmarkId ??
          (selected != null && _byId.containsKey(selected) ? selected : null);
      // An empty outline has no note to add to: a new one is the only way.
      if (rows.isEmpty) _newNote = true;
      if (_chosen != null) _expandTo(_chosen!);
      _loading = false;
    });
  }

  /// Open the path down to [id], so the preselected note is in view.
  void _expandTo(int id) {
    var parentId = _byId[id]?.parentId;
    var hops = 0;
    while (parentId != null && hops < NooDatabase.maxAncestorWalk) {
      _expanded.add(parentId);
      parentId = _byId[parentId]?.parentId;
      hops++;
    }
  }

  /// A note is needed unless a new one is going to the top level.
  bool get _canAccept => _chosen != null || _newNote;

  void _accept() {
    if (!_canAccept) return;
    Navigator.of(context).pop(
      ShareDestination(taskId: _chosen, newNote: _newNote),
    );
  }

  String _title(TaskOutlineRow row) =>
      row.title.trim().isEmpty ? context.l10n.commonUntitled : row.title;

  /// "Parent › Grandparent" for the bookmark row, so a bookmark titled
  /// "Inbox" says which one.
  String? _pathOf(int id) {
    final parts = <String>[];
    var parentId = _byId[id]?.parentId;
    var hops = 0;
    while (parentId != null && hops < NooDatabase.maxAncestorWalk) {
      final parent = _byId[parentId];
      if (parent == null) break;
      parts.insert(0, _title(parent));
      parentId = parent.parentId;
      hops++;
    }
    return parts.isEmpty ? null : parts.join(' › ');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);

    final body = _loading
        ? const Center(child: CircularProgressIndicator())
        : _buildBody(theme);

    if (isCompactLayout(context)) {
      return Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(
            title: Text(l10n.shareReceiveTitle),
            leading: IconButton(
              icon: const Icon(Icons.close),
              tooltip: l10n.commonCancel,
              onPressed: () => Navigator.of(context).pop(),
            ),
            actions: [
              TextButton(
                onPressed: _canAccept ? _accept : null,
                child: Text(l10n.commonAdd),
              ),
            ],
          ),
          body: SafeArea(child: body),
        ),
      );
    }

    final scale = classicUiScale(context);
    return AlertDialog(
      title: Text(l10n.shareReceiveTitle),
      titleTextStyle: theme.textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.w600,
      ),
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
      shape: NooChrome.of(context).dialogShape,
      contentPadding: EdgeInsets.zero,
      content: SizedBox(width: 480 * scale, height: 520 * scale, child: body),
      actionsPadding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
      actions: [
        FilledButton(
          style: classicButtonStyle(context),
          onPressed: _canAccept ? _accept : null,
          child: Text(l10n.commonAdd),
        ),
        OutlinedButton(
          style: classicButtonStyle(context),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.commonCancel),
        ),
      ],
    );
  }

  Widget _buildBody(ThemeData theme) {
    final l10n = context.l10n;

    // Flattened rather than nested, so the list stays lazy: only the rows an
    // expanded path reaches are built.
    final rows = <(TaskOutlineRow, int)>[];
    void walk(List<TaskOutlineRow> siblings, int depth) {
      for (final row in siblings) {
        rows.add((row, depth));
        if (_expanded.contains(row.id)) {
          walk(_children[row.id] ?? const [], depth + 1);
        }
      }
    }

    walk(_children[null] ?? const [], 0);

    final bookmark = _bookmarkId == null ? null : _byId[_bookmarkId!];

    final header = <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
        child: Text(widget.summary, style: theme.textTheme.bodySmall),
      ),
      SwitchListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 20),
        title: Text(l10n.shareReceiveNewNote),
        value: _newNote,
        // With no notes at all there is nothing to add to.
        onChanged: _byId.isEmpty
            ? null
            : (value) => setState(() {
                  _newNote = value;
                  // Back to "add to a note": the top level is no note.
                  if (!value && _chosen == null) _chosen = _bookmarkId;
                }),
      ),
      if (bookmark != null) ...[
        _sectionLabel(theme, l10n.shareReceiveBookmark),
        _choiceTile(
          theme,
          id: bookmark.id,
          icon: Icons.bookmark,
          title: _title(bookmark),
          subtitle: _pathOf(bookmark.id),
        ),
      ],
      _sectionLabel(theme, l10n.shareReceiveAllNotes),
      if (_newNote)
        _choiceTile(
          theme,
          id: null,
          icon: Icons.vertical_align_top,
          title: l10n.shareReceiveTopLevel,
        ),
    ];

    return Scrollbar(
      child: ListView.builder(
        primary: false,
        padding: const EdgeInsets.only(bottom: 8),
        itemCount: header.length + rows.length,
        itemBuilder: (context, index) {
          if (index < header.length) return header[index];
          final (row, depth) = rows[index - header.length];
          return _treeRow(theme, row, depth);
        },
      ),
    );
  }

  Widget _sectionLabel(ThemeData theme, String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
        child: Text(
          text,
          style: theme.textTheme.labelMedium
              ?.copyWith(color: theme.colorScheme.primary),
        ),
      );

  Widget _choiceTile(
    ThemeData theme, {
    required int? id,
    required IconData icon,
    required String title,
    String? subtitle,
  }) {
    final selected = _chosen == id && (id != null || _newNote);
    return ListTile(
      dense: true,
      selected: selected,
      selectedTileColor: theme.colorScheme.primaryContainer.withValues(alpha: 0.5),
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      leading: Icon(icon),
      title: Text(title, overflow: TextOverflow.ellipsis),
      subtitle: subtitle == null
          ? null
          : Text(subtitle, overflow: TextOverflow.ellipsis, maxLines: 1),
      trailing: selected ? const Icon(Icons.check) : null,
      onTap: () => setState(() => _chosen = id),
    );
  }

  Widget _treeRow(ThemeData theme, TaskOutlineRow row, int depth) {
    final hasChildren = (_children[row.id] ?? const []).isNotEmpty;
    final expanded = _expanded.contains(row.id);
    final selected = _chosen == row.id;
    final untitled = row.title.trim().isEmpty;

    return Material(
      color: selected
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.5)
          : Colors.transparent,
      child: InkWell(
        onTap: () => setState(() => _chosen = row.id),
        // Double tap opens the branch too, for whoever reaches for the title
        // rather than the small chevron.
        onDoubleTap: hasChildren
            ? () => setState(() {
                  if (!_expanded.remove(row.id)) _expanded.add(row.id);
                })
            : null,
        child: Padding(
          padding: EdgeInsets.only(left: 12.0 + depth * 18, right: 12),
          child: Row(
            children: [
              SizedBox(
                width: 40,
                height: 40,
                child: hasChildren
                    ? IconButton(
                        icon: Icon(
                          expanded ? Icons.expand_more : Icons.chevron_right,
                          size: 20,
                        ),
                        tooltip: expanded
                            ? context.l10n.prefsMcpCollapse
                            : context.l10n.prefsMcpExpand,
                        onPressed: () => setState(() {
                          if (!_expanded.remove(row.id)) _expanded.add(row.id);
                        }),
                      )
                    : null,
              ),
              Expanded(
                child: Text(
                  _title(row),
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontStyle: untitled ? FontStyle.italic : null,
                    fontWeight: selected ? FontWeight.w600 : null,
                  ),
                ),
              ),
              if (selected)
                Icon(Icons.check, size: 20, color: theme.colorScheme.primary),
            ],
          ),
        ),
      ),
    );
  }
}
