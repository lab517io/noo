import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../../../core/theme/noo_chrome.dart';
import '../../../core/utils/platform_info.dart';
import '../../../data/services/publish/publication_builder.dart';
import '../../../data/services/sync_api_client.dart';
import '../../../l10n/l10n.dart';
import '../../providers/providers.dart';
import 'classic_form.dart';

/// Publishing: a note, a note with its sub-notes, or a selection, as a public
/// page on the sync server (relay 1.2+, `/pub/`).
///
/// The page is rendered here, on the device, from the notes as they are
/// stored ([PublicationBuilder]); the relay only stores and serves it. A note
/// is published under its worldId, so publishing it again — with or without
/// its sub-notes — replaces the page at the same link. A selection gets a
/// fresh id each time: it is a snapshot of some text, not of a note.

/// What the dialog publishes.
sealed class PublishTarget {
  const PublishTarget();
}

/// A note, optionally with (some of) its sub-notes.
class PublishNoteTarget extends PublishTarget {
  const PublishNoteTarget(this.taskId);
  final int taskId;
}

/// Text selected in a note's editor, as Delta ops.
class PublishSelectionTarget extends PublishTarget {
  const PublishSelectionTarget({required this.ops, required this.noteTitle});
  final List<Map<String, dynamic>> ops;
  final String noteTitle;
}

Future<void> showPublishDialog(BuildContext context, PublishTarget target) {
  return showDialog<void>(
    context: context,
    builder: (_) => _PublishDialog(target: target),
  );
}

/// Publish the note selected in the tree — the Tools menu's entry.
Future<void> publishSelectedTask(BuildContext context, WidgetRef ref) async {
  final id = ref.read(selectedTaskIdProvider);
  if (id == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.appSelectTaskFirst)),
    );
    return;
  }
  await showPublishDialog(context, PublishNoteTarget(id));
}

Future<void> showMyPublicationsDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (_) => const _MyPublicationsDialog(),
  );
}

/// The user-facing text of a publishing failure.
String publishErrorText(BuildContext context, Object error) {
  if (error is RelayStorageFullException) return error.toString();
  if (error is SyncApiException) {
    // A relay from before publications has no such route.
    if (error.statusCode == 404 || error.statusCode == 405) {
      return context.l10n.publishUnsupportedServer;
    }
    final body = error.message.startsWith('API error: ')
        ? error.message.substring('API error: '.length)
        : error.message;
    return relayErrorDetail(body) ?? body;
  }
  return error.toString();
}

PublicationLabels _labels(BuildContext context) => PublicationLabels(
      contents: context.l10n.publishPageContents,
      footer: context.l10n.publishPageFooter,
      lang: Localizations.localeOf(context).languageCode,
    );

Future<void> _copyLink(BuildContext context, String url) async {
  await Clipboard.setData(ClipboardData(text: url));
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    SnackBar(content: Text(context.l10n.publishLinkCopied)),
  );
}

Future<void> _openLink(String url) async {
  final uri = Uri.tryParse(url);
  if (uri != null) await launchUrl(uri, mode: LaunchMode.externalApplication);
}

class _PublishDialog extends ConsumerStatefulWidget {
  const _PublishDialog({required this.target});
  final PublishTarget target;

  @override
  ConsumerState<_PublishDialog> createState() => _PublishDialogState();
}

enum _Stage { loading, form, working, done }

class _PublishDialogState extends ConsumerState<_PublishDialog> {
  final _titleController = TextEditingController();
  _Stage _stage = _Stage.loading;

  PublishOutlineNode? _outline;
  bool _withChildren = false;
  final Set<int> _excluded = {};
  final Set<int> _expanded = {};

  /// The page already published for this note, if any.
  RelayPublication? _existing;
  RelayPublication? _result;
  int _missingImages = 0;
  String? _error;

  late final String _source = switch (widget.target) {
    PublishNoteTarget() => '',
    PublishSelectionTarget() => 'sel-${const Uuid().v4()}',
  };

  @override
  void initState() {
    super.initState();
    // After the first frame: _load reads the interface language, which
    // initState may not.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  SyncApiClient? get _client => ref.read(syncApiClientProvider);

  String get _effectiveSource => switch (widget.target) {
        PublishNoteTarget() => _outline!.task.worldId,
        PublishSelectionTarget() => _source,
      };

  Future<void> _load() async {
    final target = widget.target;
    final db = ref.read(databaseProvider);
    if (_client == null || db == null) {
      setState(() => _stage = _Stage.form);
      return;
    }
    switch (target) {
      case PublishNoteTarget(:final taskId):
        final outline = await PublicationBuilder(db).outline(taskId);
        if (!mounted) return;
        if (outline == null) {
          Navigator.of(context).pop();
          return;
        }
        _outline = outline;
        _titleController.text = outline.task.title;
        _withChildren = outline.children.isNotEmpty;
        _expanded.add(outline.task.id);
        // Whether it is already out there decides the button and warns that
        // the link is reused. A failure here is not fatal: publishing will
        // say what is wrong, if anything still is.
        try {
          final list = await _client!.listPublications();
          _existing = list.where((p) => p.source == outline.task.worldId).firstOrNull;
        } catch (_) {}
      case PublishSelectionTarget(:final noteTitle):
        _titleController.text = noteTitle.trim().isEmpty
            ? context.l10n.prefsUntitled
            : context.l10n.publishSelectionTitle(noteTitle.trim());
    }
    if (mounted) setState(() => _stage = _Stage.form);
  }

  Future<void> _publish() async {
    final client = _client;
    final db = ref.read(databaseProvider);
    if (client == null || db == null || _stage == _Stage.working) return;
    final title = _titleController.text.trim().isEmpty
        ? context.l10n.prefsUntitled
        : _titleController.text.trim();
    final labels = _labels(context);
    setState(() {
      _stage = _Stage.working;
      _error = null;
    });
    try {
      final builder = PublicationBuilder(db);
      final bundle = switch (widget.target) {
        PublishNoteTarget() => await builder.buildNotes(
            root: _outline!,
            includeChildren: _withChildren,
            excludedIds: _excluded,
            title: title,
            labels: labels,
            now: DateTime.now(),
          ),
        PublishSelectionTarget(:final ops) => await builder.buildFragment(
            ops: ops,
            title: title,
            labels: labels,
            now: DateTime.now(),
          ),
      };
      final published = await client.putPublication(
        source: _effectiveSource,
        title: bundle.title,
        html: bundle.html,
        assets: [
          for (final a in bundle.assets) (id: a.id, mime: a.mime, bytes: a.bytes),
        ],
      );
      if (!mounted) return;
      setState(() {
        _result = published;
        _existing = published;
        _missingImages = bundle.missingImages;
        _stage = _Stage.done;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = context.l10n.publishFailed(publishErrorText(context, e));
        _stage = _Stage.form;
      });
    }
  }

  Future<void> _unpublish() async {
    final existing = _existing;
    final client = _client;
    if (existing == null || client == null) return;
    final ok = await _confirmUnpublish(context, existing.title);
    if (!ok || !mounted) return;
    setState(() => _stage = _Stage.working);
    try {
      await client.deletePublication(existing.source);
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(context.l10n.publishUnpublished)),
      );
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = publishErrorText(context, e);
        _stage = _Stage.form;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scale = classicUiScale(context);

    final Widget body;
    final List<Widget> actions;
    if (_client == null) {
      body = Text(l10n.publishNeedsRelay);
      actions = [
        FilledButton(
          style: classicButtonStyle(context),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.commonOk),
        ),
      ];
    } else if (_stage == _Stage.loading) {
      body = const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()));
      actions = const [];
    } else if (_stage == _Stage.done) {
      body = _buildResult(theme);
      actions = [
        FilledButton(
          style: classicButtonStyle(context),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.commonClose),
        ),
      ];
    } else {
      final working = _stage == _Stage.working;
      body = _buildForm(theme, working);
      actions = [
        if (_existing != null && widget.target is PublishNoteTarget)
          TextButton(
            onPressed: working ? null : _unpublish,
            child: Text(l10n.publishUnpublishButton),
          ),
        FilledButton(
          style: classicButtonStyle(context),
          onPressed: working ? null : _publish,
          child: Text(_existing != null && widget.target is PublishNoteTarget
              ? l10n.publishUpdateButton
              : l10n.publishButton),
        ),
        OutlinedButton(
          style: classicButtonStyle(context),
          onPressed: working ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.commonCancel),
        ),
      ];
    }

    if (isCompactLayout(context)) {
      return Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(
            title: Text(l10n.publishDialogTitle),
            leading: IconButton(
              icon: const Icon(Icons.close),
              tooltip: l10n.commonClose,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ),
          body: SafeArea(
            child: Column(
              children: [
                Expanded(
                  child: Padding(padding: const EdgeInsets.all(16), child: body),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
                    children: actions,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return AlertDialog(
      title: Text(l10n.publishDialogTitle),
      titleTextStyle: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      shape: NooChrome.of(context).dialogShape,
      content: SizedBox(
        width: 520 * scale,
        child: body,
      ),
      actionsPadding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
      actions: actions,
    );
  }

  Widget _buildForm(ThemeData theme, bool working) {
    final l10n = context.l10n;
    final outline = _outline;
    final childCount = outline == null ? 0 : outline.count - 1;
    final showTree = outline != null && _withChildren && childCount > 0;

    final top = <Widget>[
      TextField(
        controller: _titleController,
        enabled: !working,
        decoration: InputDecoration(labelText: l10n.publishTitleLabel),
        onSubmitted: (_) => _publish(),
      ),
      const SizedBox(height: 12),
      if (widget.target is PublishSelectionTarget)
        Text(l10n.publishSelectionSummary, style: theme.textTheme.bodySmall),
      if (outline != null) ...[
        RadioGroup<bool>(
          groupValue: _withChildren,
          onChanged: (v) {
            if (!working && v != null) setState(() => _withChildren = v);
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RadioListTile<bool>(
                value: false,
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.publishScopeNote),
              ),
              RadioListTile<bool>(
                value: true,
                dense: true,
                contentPadding: EdgeInsets.zero,
                enabled: childCount > 0,
                title: Text(l10n.publishScopeTree(childCount)),
              ),
            ],
          ),
        ),
      ],
    ];

    final bottom = <Widget>[
      const SizedBox(height: 8),
      if (_existing != null && widget.target is PublishNoteTarget) ...[
        Text(l10n.publishAlreadyPublished, style: theme.textTheme.bodySmall),
        const SizedBox(height: 2),
        SelectableText(_existing!.url,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.primary)),
        const SizedBox(height: 8),
      ],
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.public, size: 16, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Expanded(child: Text(l10n.publishNotice, style: theme.textTheme.bodySmall)),
        ],
      ),
      if (working) ...[
        const SizedBox(height: 10),
        Row(children: [
          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 8),
          Text(l10n.publishWorking, style: theme.textTheme.bodySmall),
        ]),
      ],
      if (_error != null) ...[
        const SizedBox(height: 10),
        Text(_error!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
      ],
    ];

    if (!showTree) {
      return SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [...top, ...bottom],
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...top,
        Text(l10n.publishPickIntro, style: theme.textTheme.bodySmall),
        const SizedBox(height: 4),
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 280),
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: theme.dividerColor),
                borderRadius: BorderRadius.circular(6),
              ),
              child: _buildTree(theme, outline, working),
            ),
          ),
        ),
        ...bottom,
      ],
    );
  }

  /// The sub-notes, each with a checkbox; unticking one leaves out its whole
  /// branch. Flattened so the list stays lazy on a large outline.
  Widget _buildTree(ThemeData theme, PublishOutlineNode root, bool working) {
    final rows = <({PublishOutlineNode node, int depth, bool inherited})>[];
    void walk(List<PublishOutlineNode> nodes, int depth, bool inherited) {
      for (final n in nodes) {
        rows.add((node: n, depth: depth, inherited: inherited));
        if (_expanded.contains(n.task.id)) {
          walk(n.children, depth + 1, inherited || _excluded.contains(n.task.id));
        }
      }
    }

    walk(root.children, 0, false);

    return Scrollbar(
      child: ListView.builder(
        primary: false,
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 4),
        itemCount: rows.length,
        itemBuilder: (context, i) {
          final row = rows[i];
          final task = row.node.task;
          final included = !_excluded.contains(task.id) && !row.inherited;
          final expanded = _expanded.contains(task.id);
          final muted = row.inherited
              ? theme.colorScheme.onSurface.withValues(alpha: 0.5)
              : null;
          void toggle() => setState(() {
                if (!_excluded.remove(task.id)) _excluded.add(task.id);
              });
          return InkWell(
            onTap: working || row.inherited ? null : toggle,
            child: Padding(
              padding: EdgeInsets.only(left: 6.0 + row.depth * 16, right: 8),
              child: Row(
                children: [
                  SizedBox(
                    width: 24,
                    height: 30,
                    child: row.node.children.isEmpty
                        ? null
                        : IconButton(
                            icon: Icon(expanded ? Icons.expand_more : Icons.chevron_right, size: 18),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                            visualDensity: VisualDensity.compact,
                            onPressed: () => setState(() {
                              if (!_expanded.remove(task.id)) _expanded.add(task.id);
                            }),
                          ),
                  ),
                  SizedBox(
                    width: 32,
                    child: Checkbox(
                      value: included,
                      onChanged: working || row.inherited ? null : (_) => toggle(),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      task.title.isEmpty ? context.l10n.prefsUntitled : task.title,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: muted,
                        fontStyle: task.title.isEmpty ? FontStyle.italic : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildResult(ThemeData theme) {
    final l10n = context.l10n;
    final url = _result!.url;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Icon(Icons.check_circle, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Text(l10n.publishDone, style: theme.textTheme.titleSmall),
        ]),
        const SizedBox(height: 12),
        SelectableText(url,
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.primary)),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              icon: const Icon(Icons.copy, size: 18),
              label: Text(l10n.publishCopyLink),
              onPressed: () => _copyLink(context, url),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.open_in_new, size: 18),
              label: Text(l10n.publishOpenLink),
              onPressed: () => _openLink(url),
            ),
            if (isMobilePlatform)
              OutlinedButton.icon(
                icon: const Icon(Icons.share, size: 18),
                label: Text(l10n.publishShareLink),
                onPressed: () => SharePlus.instance.share(
                    ShareParams(text: url, subject: _result!.title)),
              ),
          ],
        ),
        if (_missingImages > 0) ...[
          const SizedBox(height: 12),
          Text(l10n.publishMissingImages(_missingImages),
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
        ],
      ],
    );
  }
}

Future<bool> _confirmUnpublish(BuildContext context, String title) async {
  final l10n = context.l10n;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      content: Text(l10n.publishUnpublishConfirm(title.isEmpty ? l10n.prefsUntitled : title)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.publishUnpublishButton),
        ),
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.commonCancel),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// The account's published pages: copy, open, unpublish.
class _MyPublicationsDialog extends ConsumerStatefulWidget {
  const _MyPublicationsDialog();

  @override
  ConsumerState<_MyPublicationsDialog> createState() => _MyPublicationsDialogState();
}

class _MyPublicationsDialogState extends ConsumerState<_MyPublicationsDialog> {
  List<RelayPublication>? _items;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final client = ref.read(syncApiClientProvider);
    if (client == null) return;
    try {
      final items = await client.listPublications();
      if (mounted) setState(() => _items = items);
    } catch (e) {
      if (mounted) {
        setState(() => _error = context.l10n.publishListLoadFailed(publishErrorText(context, e)));
      }
    }
  }

  Future<void> _unpublish(RelayPublication p) async {
    final client = ref.read(syncApiClientProvider);
    if (client == null) return;
    if (!await _confirmUnpublish(context, p.title) || !mounted) return;
    try {
      await client.deletePublication(p.source);
      if (mounted) setState(() => _items = _items?.where((i) => i.source != p.source).toList());
    } catch (e) {
      if (mounted) setState(() => _error = publishErrorText(context, e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scale = classicUiScale(context);
    final client = ref.watch(syncApiClientProvider);

    final Widget body;
    if (client == null) {
      body = Text(l10n.publishNeedsRelay);
    } else if (_error != null && _items == null) {
      body = Text(_error!, style: TextStyle(color: theme.colorScheme.error));
    } else if (_items == null) {
      body = const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()));
    } else if (_items!.isEmpty) {
      body = Text(l10n.publishListEmpty);
    } else {
      final locale = Localizations.localeOf(context).toLanguageTag();
      body = ListView.separated(
        shrinkWrap: true,
        itemCount: _items!.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, i) {
          final p = _items![i];
          final updated = p.updatedAt?.toLocal();
          final subtitle = [
            if (updated != null) MaterialLocalizations.of(context).formatMediumDate(updated),
            _formatBytes(p.bytes, locale),
          ].join(' · ');
          return ListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            title: Text(p.title.isEmpty ? l10n.prefsUntitled : p.title,
                overflow: TextOverflow.ellipsis),
            subtitle: Text(subtitle),
            onTap: () => _openLink(p.url),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.copy, size: 18),
                  tooltip: l10n.publishCopyLink,
                  onPressed: () => _copyLink(context, p.url),
                ),
                IconButton(
                  icon: const Icon(Icons.open_in_new, size: 18),
                  tooltip: l10n.publishOpenLink,
                  onPressed: () => _openLink(p.url),
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline, size: 18),
                  tooltip: l10n.publishUnpublishButton,
                  onPressed: () => _unpublish(p),
                ),
              ],
            ),
          );
        },
      );
    }

    return AlertDialog(
      title: Text(l10n.publishListTitle),
      titleTextStyle: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      shape: NooChrome.of(context).dialogShape,
      content: SizedBox(
        width: 560 * scale,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(child: body),
            if (_error != null && _items != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
            ],
          ],
        ),
      ),
      actions: [
        FilledButton(
          style: classicButtonStyle(context),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.commonClose),
        ),
      ],
    );
  }

  static String _formatBytes(int bytes, String locale) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
