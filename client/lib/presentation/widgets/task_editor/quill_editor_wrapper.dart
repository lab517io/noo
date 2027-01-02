import 'dart:async';
import 'dart:convert';

import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_quill_delta_from_html/flutter_quill_delta_from_html.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/constants/editor_toolbar.dart';
import '../../../core/constants/fonts.dart';
import '../../../core/utils/content_utils.dart';
import '../../../core/utils/platform_info.dart';
import '../../../core/utils/task_link.dart';
import '../../providers/bookmark_provider.dart';
import '../../providers/providers.dart';
import '../../providers/recent_fonts_provider.dart';
import '../../providers/settings_provider.dart';
import '../../providers/value_controller.dart';
import '../../providers/voice_memo_provider.dart';
import 'attachment_image_embed.dart';
import 'attachment_image_ops.dart';
import 'editor_commands.dart';
import 'editor_font_buttons.dart';
import 'editor_floating_actions.dart';
import 'editor_url.dart';
import 'paste_formatting.dart';
import 'pending_style_controller.dart';
import 'search_hint.dart';
import 'task_link_picker.dart';
import 'voice_memo_bar.dart';
import 'voice_memo_ops.dart';
import 'word_navigation_actions.dart';
import '../../../core/theme/noo_chrome.dart';
import '../../../l10n/l10n.dart';
import '../app_zoom.dart';
import '../dialogs/publish_dialog.dart';

/// Synchronous content parsing
Delta _parseContentSync(String content) {
  if (content.isEmpty) {
    return Delta()..insert('\n');
  }

  final trimmed = content.trim();
  final isJson = trimmed.startsWith('[') && trimmed.endsWith(']');

  if (isJson) {
    try {
      final deltaJson = jsonDecode(content) as List<dynamic>;
      return Delta.fromJson(deltaJson);
    } catch (e) {
      // JSON parse failed, try HTML
    }
  }

  // Parse as HTML (legacy content or JSON parse failed)
  try {
    return HtmlToDelta().convert(content);
  } catch (e) {
    return Delta()..insert('\n');
  }
}

/// [content] as the editor would hand it back unedited: parsed the way a
/// note is opened, then serialized the way every edit is reported
/// ([QuillEditorWrapper.onContentChanged]).
///
/// Stored text need not be in that form — legacy HTML, content written by
/// the MCP server or a share, ops the editor would have merged — so comparing
/// an edit with the stored string would miss that an edit has been undone.
/// Comparing with this does not.
String editorCanonicalContent(String? content) {
  final delta = content == null || content.isEmpty
      ? (Delta()..insert('\n'))
      : _parseContentSync(content);
  return jsonEncode(Document.fromDelta(delta).toDelta().toJson());
}

/// A wrapper widget for flutter_quill that stores content as Delta JSON.
///
/// Delta JSON is the native format for Quill and preserves all formatting
/// without conversion losses (unlike HTML).
class QuillEditorWrapper extends ConsumerStatefulWidget {
  /// Initial content - can be Delta JSON string or legacy HTML
  final String? initialContent;

  /// Called immediately when content changes (no debounce)
  final ValueChanged<String>? onContentChanged;

  /// Hint text when editor is empty
  /// Null shows the localized "Start typing...".
  final String? hintText;

  /// Whether the editor is read-only
  final bool readOnly;

  /// The document is shown but may not be edited for the moment.
  ///
  /// Set by the panel while it waits for another task's content: the previous
  /// document stays on screen rather than flashing a spinner, but anything
  /// typed into it would belong to no task — the load that follows replaces
  /// the document wholesale — so the keyboard is refused until it lands. Only
  /// the controller follows this; the toolbar keeps its buttons, since the
  /// wait is usually shorter than a frame and a toolbar that blinked on every
  /// task switch would be worse than the problem.
  final bool frozen;

  /// Focus node for the editor
  final FocusNode? focusNode;

  /// Identifies the document being edited (the task id). Used to tell a switch
  /// to a different task — where the caret belongs at the top — from a refresh
  /// of the *same* task, where the user's caret and selection must survive.
  final Object? contentKey;

  /// Task owning this content. Images inserted into the text are stored as
  /// attachments of this task; without it the image button is hidden.
  final int? taskId;

  /// Where the caret goes when a note is opened — a new [contentKey], or the
  /// first document: the offset it was left at (`tasks.cursor`), clamped to
  /// the text, and scrolled into view. Null opens at the top. A refresh of
  /// the same note keeps the caret where it is instead.
  final int? initialCursor;

  /// Called with the caret's offset whenever it moves, including when a
  /// document is opened — what the panel stores as the note's cursor when
  /// the note is left.
  final ValueChanged<int>? onCursorChanged;

  const QuillEditorWrapper({
    super.key,
    this.initialContent,
    this.onContentChanged,
    this.hintText,
    this.readOnly = false,
    this.frozen = false,
    this.focusNode,
    this.contentKey,
    this.taskId,
    this.initialCursor,
    this.onCursorChanged,
  });

  @override
  ConsumerState<QuillEditorWrapper> createState() => QuillEditorWrapperState();
}

class QuillEditorWrapperState extends ConsumerState<QuillEditorWrapper>
    with SingleTickerProviderStateMixin {
  late QuillController _controller;
  final ScrollController _scrollController = ScrollController();
  StreamSubscription? _changeSubscription;
  String? _loadedContent;

  /// Global position of the last right-click (secondary tap) inside the editor.
  /// flutter_quill's default context menu anchors to the text *selection*, so a
  /// right-click far from the selection pops the menu up far from the pointer.
  /// We record the pointer position here and anchor the menu to it instead.
  Offset? _lastSecondaryTapDownPosition;

  /// Fallback focus node when the caller doesn't provide one; owned and
  /// disposed here (a per-build FocusNode() would leak).
  FocusNode? _fallbackFocusNode;

  FocusNode get _effectiveFocusNode =>
      widget.focusNode ?? (_fallbackFocusNode ??= FocusNode());

  /// Whether the editor has held keyboard focus at least once — see
  /// [_returnFocusToEditor].
  bool _editorHadFocus = false;

  void _onFocusChanged() {
    if (_effectiveFocusNode.hasFocus) {
      _editorHadFocus = true;
    } else {
      _linkPicker.close();
    }
    // The phone toolbar follows focus — see [_showToolbar].
    if (mounted && isCompactLayout(context)) setState(() {});
  }

  /// Whether the formatting toolbar is shown.
  ///
  /// Always on a wide layout. On a phone it rides on top of the soft keyboard,
  /// and only while there is text being edited: a note being read has no use
  /// for forty pixels of buttons, and once the keyboard is up they are a
  /// tenth of what is left of the screen.
  ///
  /// "Being edited" includes a route that a toolbar button opened — the
  /// header, font and size menus, the colour and link dialogs. Those take
  /// focus with them, and the toolbar must outlive them (see [build]).
  bool _showToolbar(BuildContext context) {
    if (!isCompactLayout(context)) return true;
    if (_effectiveFocusNode.hasFocus) return true;
    return !(ModalRoute.of(context)?.isCurrent ?? true);
  }

  /// Get current content as Delta JSON string
  String get contentAsJson {
    final delta = _controller.document.toDelta();
    return jsonEncode(delta.toJson());
  }

  /// Check if content is empty
  bool get isEmpty => _controller.document.isEmpty();

  @override
  void initState() {
    super.initState();
    _initializeController();
    _linkPicker = TaskLinkPicker(
      controller: _controller,
      overlayContext: () => mounted ? context : null,
      renderEditor: () => _renderEditor,
      loadTargets: _loadLinkTargets,
      canSuggest: () => _editable && _effectiveFocusNode.hasFocus,
      titleStyle: _linkPickerTitleStyle,
    );
    _controller.addListener(_linkPicker.onControllerChanged);
    _scrollController.addListener(_linkPicker.reposition);
    _effectiveFocusNode.addListener(_onFocusChanged);
    // Publish the controller so work that starts outside the editor can write
    // into the open document — "Transcribe" in the attachments panel is the
    // one caller today. Deferred to after the frame: mutating a provider
    // during build throws.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _controllerRegistration = ref.read(editorControllerProvider.notifier);
        _controllerRegistration!.value = _controller;
      }
    });
    // A search match picked before this editor existed (a phone pushes the
    // task screen after the dialog closes) is waiting for it.
    _scheduleReveal();
  }

  /// The list of tasks a typed `[[` opens — see [TaskLinkPicker].
  late final TaskLinkPicker _linkPicker;

  Future<List<TaskLinkTarget>> _loadLinkTargets() async {
    final db = ref.read(databaseProvider);
    if (db == null) return const [];
    return loadTaskLinkTargets(db, excludeTaskId: widget.taskId);
  }

  /// The tree's font, since the rows are tree rows — held to a size the
  /// list's fixed row height can take.
  TextStyle _linkPickerTitleStyle(BuildContext context) {
    final style = treeFontSettingsToStyle(
      ref.read(settingsProvider),
      base: Theme.of(context).textTheme.bodyMedium,
    );
    final size = style.fontSize;
    return size != null && size > 16 ? style.copyWith(fontSize: 16) : style;
  }

  /// Opens a link clicked in the note: another task for a `noo-task://`
  /// reference, the browser (or whatever claims the scheme) for the rest.
  ///
  /// Quill calls this for Ctrl+click on a desktop, for *Open* in the
  /// long-press menu on a phone, and for a plain tap in a read-only note.
  Future<void> _openLink(String url) async {
    final worldId = taskLinkWorldIdOf(url);
    if (worldId == null) {
      final uri = Uri.tryParse(url);
      if (uri != null) await launchUrl(uri);
      return;
    }

    final row = await ref.read(databaseProvider)?.getTaskByWorldId(worldId);
    if (!mounted) return;
    // Deleted here, or made on a device whose tasks have not arrived yet.
    if (row == null || row.removed != 0) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(context.l10n.editorLinkedTaskGone)),
      );
      return;
    }
    if (row.id == widget.taskId) return;

    final reveal = ref.read(taskRevealProvider);
    if (reveal != null) {
      unawaited(reveal(row.id));
    } else {
      ref.read(taskTreeControllerProvider)?.revealNode(row.id);
    }
    // The panel (or the phone's task screen) follows the selection and
    // saves the note being left on its way out.
    ref.read(selectedTaskIdProvider.notifier).value = row.id;
  }

  bool _revealScheduled = false;

  /// Runs [_applyReveal] after the frame: the request is acted on from
  /// provider callbacks and didUpdateWidget, where neither moving the
  /// selection nor taking focus may happen, and by then the panel's rebuild
  /// has settled whether the document on screen is the requested task's.
  void _scheduleReveal() {
    if (_revealScheduled) return;
    _revealScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealScheduled = false;
      if (mounted) _applyReveal();
    });
  }

  /// Carries out an [EditorRevealRequest] for the task on screen: selects the
  /// first occurrence of the searched text, focuses the editor, scrolls the
  /// match to the middle of the view and briefly marks it.
  void _applyReveal() {
    final notifier = ref.read(editorRevealProvider.notifier);
    final request = notifier.value;
    if (request == null) return;
    if (request.isStale) {
      notifier.value = null;
      return;
    }
    // Still showing another task's document (frozen while the requested one
    // loads) — the load's didUpdateWidget schedules another try.
    if (widget.frozen || widget.taskId != request.taskId) return;
    notifier.value = null;

    final match = findTextMatch(_controller.document.toPlainText(), request.query);
    if (match == null) return; // matched in the title only

    final maxOffset = _controller.document.length - 1;
    final selection = TextSelection(
      baseOffset: match.start.clamp(0, maxOffset),
      extentOffset: match.end.clamp(0, maxOffset),
    );
    _controller.updateSelection(selection, ChangeSource.local);
    _effectiveFocusNode.requestFocus();

    // After the frame the selection change lays out in. The jump to the
    // centre is immediate, not animated: quill reveals the caret itself once
    // the focus request lands — a frame or two later depending on the
    // platform — and an animation still running then reads to it as a caret
    // off screen, which it answers with its own minimal scroll to the bottom
    // edge. Already centred, the caret is in view and quill leaves it there.
    // The hint is what draws the eye; the scroll does not have to.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _controller.selection != selection) return;
      final render = _renderEditor;
      if (render == null) return;
      centerSelection(render, _scrollController, selection);
      setState(() => _hintSelection = selection);
      _hintController.forward(from: 0);
    });
  }

  /// Lets [_renderEditor] reach quill's render object, which the centring
  /// and the hint measure the match with.
  final _quillKey = GlobalKey<QuillEditorState>();

  /// The box the hint paints in, to turn global coordinates into its own.
  final _hintKey = GlobalKey();

  late final AnimationController _hintController =
      AnimationController(vsync: this, duration: kSearchHintDuration)
        ..addStatusListener((status) {
          if (status == AnimationStatus.completed && mounted) {
            setState(() => _hintSelection = null);
          }
        });

  /// The match the hint is drawn around; null when there is no hint.
  TextSelection? _hintSelection;

  RenderEditor? get _renderEditor {
    final render = _quillKey.currentState?.editableTextKey.currentState
        ?.renderEditor;
    return (render != null && render.attached) ? render : null;
  }

  /// The pixels one em of a table's column gap is drawn at: the editor's font
  /// size as the text is scaled. Set by every build, for [tableGapStyle].
  double _tableGapUnit = 14;

  /// The editor's layout, for Format as table to measure its columns in.
  late final _tableGapMetrics = TableGapMetrics(
    unit: () => _tableGapUnit,
    caretRect: (offset) {
      final render = _renderEditor;
      if (render == null) return null;
      try {
        return render.getLocalRectForCaret(TextPosition(offset: offset));
      } catch (_) {
        // The document changed under the offset; nothing to measure.
        return null;
      }
    },
    afterLayout: (callback) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) callback();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    },
  );

  void _stopHint() {
    if (_hintSelection == null) return;
    _hintController.stop();
    _hintSelection = null;
  }

  /// The hint's rectangles in the hint box's coordinates. Empty, never a
  /// throw, when they cannot be measured: the painter runs every frame of the
  /// animation, and the document may have changed under the selection.
  List<Rect> _hintRects() {
    final selection = _hintSelection;
    final render = _renderEditor;
    final box = _hintKey.currentContext?.findRenderObject() as RenderBox?;
    if (selection == null || render == null || box == null || !box.attached) {
      return const [];
    }
    if (selection.end > _controller.document.length - 1) return const [];
    try {
      final toBox = render.getTransformTo(box);
      return [
        for (final rect in selectionRects(render, selection))
          MatrixUtils.transformRect(toBox, rect),
      ];
    } catch (_) {
      return const [];
    }
  }

  ValueController<QuillController?>? _controllerRegistration;

  /// Whether typing, pasting and the editing shortcuts are allowed right now.
  bool get _editable => !widget.readOnly && !widget.frozen;

  @override
  void didUpdateWidget(QuillEditorWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);

    _controller.readOnly = !_editable;

    if (widget.focusNode != oldWidget.focusNode) {
      (oldWidget.focusNode ?? _fallbackFocusNode)
          ?.removeListener(_onFocusChanged);
      _effectiveFocusNode.addListener(_onFocusChanged);
    }

    // If content changed externally (different task selected), update the document
    if (widget.initialContent != _loadedContent) {
      _updateContent(
        widget.initialContent,
        // A different task opens where its caret was left; the same task
        // being refreshed (e.g. a sync pulled remote edits) keeps the caret
        // where it is.
        resetCursor: widget.contentKey != oldWidget.contentKey,
      );
    } else if (widget.contentKey != oldWidget.contentKey) {
      // Another note with the very same text (two empty notes, most often):
      // the document stays, but the caret is the new note's.
      _controller.ignoreFocusOnTextChange = true;
      try {
        _placeInitialCursor();
      } finally {
        _controller.ignoreFocusOnTextChange = false;
      }
    }

    if (widget.contentKey != oldWidget.contentKey) {
      _stopHint();
      _linkPicker.close();
    }
    if (!_editable) _linkPicker.close();
    if (widget.contentKey != oldWidget.contentKey ||
        widget.frozen != oldWidget.frozen) {
      _scheduleReveal();
    }
  }

  void _initializeController() {
    final content = widget.initialContent;
    _loadedContent = content;

    // Parse synchronously for immediate display (small content is fast).
    // The empty case is parenthesized: a cascade binds looser than `?:`, so
    // `: Delta()..insert('\n')` appended the newline to the *parsed* note as
    // well, and every note opened in a fresh editor gained a blank last line
    // that its next save wrote out.
    final delta = (content != null && content.isNotEmpty)
        ? _parseContentSync(content)
        : (Delta()..insert('\n'));

    final document = Document.fromDelta(delta);
    final cursor = _clampCursor(widget.initialCursor, document);
    _controller = PendingStyleQuillController(
      document: document,
      selection: TextSelection.collapsed(offset: cursor),
      config: QuillControllerConfig(
        clipboardConfig: QuillClipboardConfig(
          // Runs before the editor's own paste handling, and claims every
          // paste so it can be run a turn later — see [_pasteOffTurn].
          onClipboardPaste: _handleClipboardPaste,
          // Only reached for rich text coming from *another* app; an internal
          // copy pastes its own delta straight through.
          onRichTextPaste: _handleRichTextPaste,
          onPlainTextPaste: _notePlainTextPaste,
        ),
      ),
    );
    _controller.readOnly = !_editable;

    // Listen for document changes
    _changeSubscription = _controller.document.changes.listen(_onDocumentChange);
    _controller.addListener(_reportCursor);
    if (cursor > 0) _scheduleCursorReveal();
  }

  int? _lastReportedCursor;

  /// Another note is open: put the caret where it was left, or at the top.
  void _placeInitialCursor() {
    final cursor = _clampCursor(widget.initialCursor, _controller.document);
    if (cursor == 0) {
      _controller.moveCursorToStart();
    } else {
      _controller.updateSelection(
        TextSelection.collapsed(offset: cursor),
        ChangeSource.local,
      );
      _scheduleCursorReveal();
    }
  }

  void _reportCursor() {
    final offset = _controller.selection.extentOffset;
    if (offset < 0 || offset == _lastReportedCursor) return;
    _lastReportedCursor = offset;
    widget.onCursorChanged?.call(offset);
  }

  /// [cursor] as a caret offset [document] can hold: the text may have
  /// changed since it was stored, here or on another device.
  static int _clampCursor(int? cursor, Document document) {
    final max = document.length - 1;
    if (cursor == null || max <= 0) return 0;
    return cursor.clamp(0, max);
  }

  /// Bring the restored caret into view once the document is laid out —
  /// without focusing the editor, which on a phone would raise the keyboard
  /// over the note just opened to read. A search match on its way to this
  /// note takes precedence ([_applyReveal]).
  void _scheduleCursorReveal() {
    final selection = _controller.selection;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _controller.selection != selection) return;
      final request = ref.read(editorRevealProvider);
      if (request != null && request.taskId == widget.taskId) return;
      final render = _renderEditor;
      if (render == null) return;
      centerSelection(render, _scrollController, selection);
    });
  }

  /// Claims every paste and performs it one turn later — see [_pasteOffTurn].
  ///
  /// Returns false only for the nested [QuillController.clipboardPaste] that
  /// [_pasteOffTurn] makes, which is the paste the editor's own chain is meant
  /// to handle, and for a paste arriving while that nested call is in flight
  /// (rare: two Ctrl+V within a few milliseconds, e.g. key repeat), which then
  /// simply pastes the way it did before this deferral existed.
  Future<bool> _handleClipboardPaste() async {
    if (!_editable) return false;
    if (_nestedPastes > 0) return false;

    unawaited(_pasteOffTurn());
    return true;
  }

  /// Pastes in flight through [_pasteOffTurn]'s nested `clipboardPaste()`.
  ///
  /// A counter rather than a flag: two overlapping deferred pastes would
  /// otherwise have the first one's exit clear the second one's guard, and the
  /// nested call that followed would be taken for a fresh paste and deferred
  /// again — a paste that schedules a paste, indefinitely.
  int _nestedPastes = 0;

  /// The paste itself, run after the turn that asked for it has finished.
  ///
  /// flutter_quill reveals the caret the instant the paste answers:
  /// `QuillRawEditorState.pasteText` calls `bringIntoView` as soon as
  /// `clipboardPaste()` returns true, in the same turn the document was
  /// mutated in — before the editor has rebuilt for the new content. The
  /// lookup behind that, `RenderEditor.childAtPosition`, resolves the caret's
  /// *node* through the document (already updated) and then hunts for it among
  /// the *render children* (not yet updated). A paste that adds lines — any
  /// rich paste, and any multi-line plain one — creates nodes no render child
  /// owns, so the hunt runs off the end and falls back to
  /// `childAtOffset(Offset(0, 0))`: the first line of the document. The editor
  /// jumps to the top and the caret-following that runs after the next layout
  /// scrolls back, which is the flicker the user sees on Ctrl+V.
  ///
  /// So the document must not change while that reveal is pending. Claiming
  /// the paste and doing it a turn later leaves `bringIntoView` looking at the
  /// document it was built for — where it correctly does nothing, the caret
  /// being where it already was — and leaves the reveal of the pasted text to
  /// `_showCaretOnScreen`, which runs after the frame and gets it right.
  ///
  /// A zero-duration timer rather than waiting for the frame: it is ordered
  /// after the microtasks that carry `pasteText` to `bringIntoView`, which is
  /// all this needs, and unlike `endOfFrame` it still fires when the window is
  /// producing no frames at all.
  Future<void> _pasteOffTurn() async {
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;

    // An image on the clipboard is filed as an attachment of the open task,
    // and so needs one — without a task there is nowhere to put it.
    final taskId = widget.taskId;
    if (taskId != null &&
        await pasteImagesFromClipboard(ref, _controller, taskId)) {
      return;
    }
    if (!mounted) return;

    // Plain-text pasting is handled here rather than left to quill so that it
    // never goes looking for the clipboard's HTML.
    if (_pasteFormatting == PasteFormatting.plainText &&
        await _pastePlainText()) {
      return;
    }
    if (!mounted) return;

    // Everything else is quill's own paste chain — internal delta, HTML,
    // markdown, plain text. Entered directly rather than through `pasteText`,
    // so no `bringIntoView` follows it.
    _nestedPastes++;
    _externalPlainPaste = null;
    try {
      await _controller.clipboardPaste();
    } finally {
      _nestedPastes--;
    }
    final paste = _externalPlainPaste;
    final family = _pasteFontFamily;
    _externalPlainPaste = null;
    if (!mounted || paste == null || family == null) return;
    setPastedFont(_controller, paste.start,
        _controller.document.length - paste.lengthWithout, family);
  }

  /// Where quill's chain is about to insert another app's plain text, and how
  /// long the document is without it. Null when it pasted anything else.
  ({int start, int lengthWithout})? _externalPlainPaste;

  /// quill asks this right before inserting plain text — only microtasks lie
  /// between it and `clipboardPaste()` returning, so no keystroke can move
  /// the range noted here. The text itself is left as it is.
  Future<String?> _notePlainTextPaste(String text) async {
    _externalPlainPaste =
        _isOwnCopy(text) ? null : _insertionAt(_controller.selection);
    return null;
  }

  ({int start, int lengthWithout}) _insertionAt(TextSelection selection) => (
        start: selection.start,
        lengthWithout: _controller.document.length -
            (selection.end - selection.start),
      );

  /// Whether the clipboard's [text] was copied in a note, by quill's own
  /// test: an internal copy is remembered, and only its text is on the
  /// clipboard.
  bool _isOwnCopy(String text) =>
      text.isNotEmpty && text == _controller.pastePlainText;

  /// The family pasted text is forced into, read at paste time for the same
  /// reason as [_pasteFormatting].
  String? get _pasteFontFamily => ref.read(settingsProvider).pasteFontFamily;

  /// The paste preference as it stands *now* — read rather than watched,
  /// because the controller's clipboard config is built once in [initState]
  /// and a preference changed since then still has to take effect.
  PasteFormatting get _pasteFormatting =>
      ref.read(settingsProvider).pasteFormatting;

  /// Replace the selection with the clipboard's plain text, dropping whatever
  /// formatting came with it.
  ///
  /// Returns false when there is no text at all, so an unhandled clipboard
  /// (a file, an image the image path declined) still reaches the editor's own
  /// paste handling.
  Future<bool> _pastePlainText() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text == null || text.isEmpty) return false;
    if (!mounted) return false;

    final paste = _insertionAt(_controller.selection);
    insertPlainText(_controller, text);
    final family = _pasteFontFamily;
    if (family != null && !_isOwnCopy(text)) {
      setPastedFont(_controller, paste.start,
          _controller.document.length - paste.lengthWithout, family);
    }
    return true;
  }

  /// Strip the pasted rich text down to what the user asked for.
  ///
  /// The forced paste font goes on last, over whatever the mode let through.
  /// The plain-text mode never
  /// gets here — [_handleClipboardPaste] has already claimed the paste — but
  /// it is answered anyway so a future path into rich paste cannot leak
  /// formatting past the preference.
  Future<Delta?> _handleRichTextPaste(Delta delta, bool isExternal) async {
    final kept = switch (_pasteFormatting) {
      PasteFormatting.keep => delta,
      PasteFormatting.stripStyling => stripAppearanceAttributes(delta),
      PasteFormatting.plainText => Delta()..insert(deltaToPlainText(delta)),
    };
    final family = _pasteFontFamily;
    return family == null ? kept : kept.compose(fontChange(kept, family));
  }

  void _updateContent(String? content, {bool resetCursor = true}) {
    _loadedContent = content;
    final delta = _parseContentDirect(content);

    if (!mounted) return;

    // Remember where the user was before the document is swapped out.
    final previousSelection = _controller.selection;
    final previousDelta = resetCursor ? null : _controller.document.toDelta();

    // Replace the document content. The changes stream lives on the Document
    // instance, so the old subscription is now stale — drop it and re-subscribe
    // to the new document's stream. The swap itself emits nothing on the new
    // stream (it is subscribed afterwards) and a selection move is not a
    // document change, so no notification has to be suppressed here.
    //
    // The swap is not a keystroke, and flutter_quill has to be told so: on a
    // controller change it otherwise behaves as if the user typed — on a phone
    // with the soft keyboard down that pops the keyboard, steals focus, and
    // skips refreshing the IME's copy of the text, after which real keystrokes
    // are diffed against stale text. With the flag set it refreshes the IME
    // and leaves focus alone.
    _changeSubscription?.cancel();
    _controller.ignoreFocusOnTextChange = true;
    try {
      _controller.document = Document.fromDelta(delta);
      _changeSubscription =
          _controller.document.changes.listen(_onDocumentChange);

      if (resetCursor) {
        _placeInitialCursor();
      } else {
        _restoreSelection(_shiftSelection(
            previousSelection, previousDelta!, _controller.document.toDelta()));
      }
    } finally {
      _controller.ignoreFocusOnTextChange = false;
    }
  }

  /// Moves [selection] from [before] to the same text in [after]: a merge or a
  /// remote edit that put text ahead of the caret would otherwise leave it
  /// that many characters early. Falls back to the raw offsets if the
  /// documents cannot be diffed.
  static TextSelection _shiftSelection(
      TextSelection selection, Delta before, Delta after) {
    try {
      final change = before.diff(after);
      if (change.isEmpty) return selection;
      return selection.copyWith(
        baseOffset: change.transformPosition(selection.baseOffset),
        extentOffset: change.transformPosition(selection.extentOffset),
      );
    } catch (_) {
      return selection;
    }
  }

  /// Re-applies [selection] to the freshly swapped document, clamped to its
  /// bounds.
  ///
  /// A refresh of the open task is usually the same text give or take a remote
  /// edit, so holding the offsets is much closer to the user's intent than
  /// snapping to the top. It also keeps an active selection alive — without it
  /// a sync landing mid-selection silently turns the next Ctrl+C into a no-op.
  void _restoreSelection(TextSelection selection) {
    // The document always ends with a trailing newline that the caret can't
    // sit past, hence length - 1.
    final maxOffset = _controller.document.length - 1;
    if (maxOffset <= 0) {
      _controller.moveCursorToStart();
      return;
    }
    _controller.updateSelection(
      TextSelection(
        baseOffset: selection.baseOffset.clamp(0, maxOffset),
        extentOffset: selection.extentOffset.clamp(0, maxOffset),
        affinity: selection.affinity,
      ),
      ChangeSource.local,
    );
  }

  /// Direct synchronous parsing - no async, no await, no event loop yield
  Delta _parseContentDirect(String? content) {
    if (content == null || content.isEmpty) {
      return Delta()..insert('\n');
    }
    return _parseContentSync(content);
  }

  void _onDocumentChange(DocChange change) {
    // An edit moves the text the hint was measured on; drop it rather than
    // let it frame the wrong words for the rest of its fade.
    if (_hintSelection != null) setState(_stopHint);
    // Notify parent immediately so content is always up-to-date
    widget.onContentChanged?.call(contentAsJson);
    // Only the user's own edits open the list of tasks: a `[[` that arrived
    // in a sync is not being typed.
    if (change.source == ChangeSource.local) _linkPicker.onTyped();
  }

  @override
  void dispose() {
    // Unregister only if the registration is still ours: a replacement wrapper
    // may already have published its own controller.
    if (_controllerRegistration?.value == _controller) {
      _controllerRegistration!.value = null;
    }
    _changeSubscription?.cancel();
    _linkPicker.dispose();
    widget.focusNode?.removeListener(_onFocusChanged);
    _hintController.dispose();
    _controller.dispose();
    _scrollController.dispose();
    _fallbackFocusNode?.dispose();
    super.dispose();
  }

  /// Builds the editor's text-selection context menu, anchored at the last
  /// right-click position when available (falling back to flutter_quill's
  /// selection-based anchors for keyboard/other triggers).
  /// Publish this note, or just the text selected in it.
  ///
  /// The note itself is published as stored — what was last saved — while a
  /// selection is taken from the editor as it stands, unsaved edits included.
  Future<void> _publishFromEditor({required bool selectionOnly}) async {
    final taskId = widget.taskId;
    if (taskId == null) return;
    if (!selectionOnly) {
      await showPublishDialog(context, PublishNoteTarget(taskId));
      return;
    }
    final selection = _controller.selection;
    final ops = [
      for (final op in _controller.document
          .toDelta()
          .slice(selection.start, selection.end)
          .toJson())
        (op as Map).cast<String, dynamic>(),
    ];
    final task = await ref.read(databaseProvider)?.getTaskById(taskId);
    if (!mounted) return;
    await showPublishDialog(
      context,
      PublishSelectionTarget(ops: ops, noteTitle: task?.title ?? ''),
    );
  }

  Widget _buildContextMenu(BuildContext context, QuillRawEditorState state) {
    // A right-click with nothing selected moves the caret to the pointer, and
    // quill still lists Copy and Cut for it — both silently do nothing on a
    // collapsed selection. Leave them out so the menu does not promise a copy
    // it cannot make.
    final collapsed = _controller.selection.isCollapsed;
    final buttonItems = state.contextMenuButtonItems
        .where((item) =>
            !collapsed ||
            (item.type != ContextMenuButtonType.copy &&
                item.type != ContextMenuButtonType.cut))
        .toList();

    // The URL under the caret, on a read-only note too: neither changes it.
    final url = urlAtSelection(_controller.document, _controller.selection);
    if (url != null) {
      buttonItems.addAll([
        ContextMenuButtonItem(
          label: context.l10n.editorCopyUrl,
          onPressed: () {
            state.hideToolbar();
            unawaited(Clipboard.setData(ClipboardData(text: url)));
          },
        ),
        ContextMenuButtonItem(
          label: context.l10n.editorOpenUrl,
          onPressed: () {
            state.hideToolbar();
            unawaited(_openLink(launchableUrl(url)));
          },
        ),
      ]);
    }

    // Our own two, after quill's. Both rewrite the selection, so neither has
    // anything to work on without one or in a read-only editor.
    if (!collapsed && !widget.readOnly) {
      final tableSeparatorLabel = ref.read(settingsProvider).tableSeparator.label;
      buttonItems.addAll([
        ContextMenuButtonItem(
          label: context.l10n.editorRemoveFormatting,
          onPressed: () {
            state.hideToolbar();
            clearFormatting(_controller);
          },
        ),
        ContextMenuButtonItem(
          // Names the separator, so a selection that did not turn into a
          // table says why: it was split on something else.
          label: context.l10n.editorFormatAsTable(tableSeparatorLabel),
          onPressed: () {
            state.hideToolbar();
            final settings = ref.read(settingsProvider);
            if (settings.tableFixedWidth) {
              formatSelectionAsTable(
                _controller,
                // A note already set in a console font keeps it.
                font: monospaceFontFor(settings.fontFamily),
                separator: settings.tableSeparator,
              );
            } else {
              fitSelectionAsTable(
                _controller,
                metrics: _tableGapMetrics,
                // The face the gaps are measured in, kept with the table.
                font: settings.fontFamily,
                separator: settings.tableSeparator,
              );
            }
          },
        ),
      ]);
    }

    // The bookmark is view state, not the note's content: offered on a
    // read-only note too, with or without a selection.
    final taskIdForBookmark = widget.taskId;
    if (taskIdForBookmark != null) {
      final bookmarked = ref.read(bookmarkProvider) == taskIdForBookmark;
      buttonItems.add(
        ContextMenuButtonItem(
          label: bookmarked
              ? context.l10n.bookmarkRemove
              : context.l10n.bookmarkSet,
          onPressed: () {
            state.hideToolbar();
            unawaited(ref.read(bookmarkProvider.notifier).toggle(taskIdForBookmark));
          },
        ),
      );
    }

    // Publishing reads the note, it does not change it, so a read-only note
    // offers it too: the selection when there is one, the note otherwise.
    if (widget.taskId != null) {
      buttonItems.add(
        ContextMenuButtonItem(
          label: collapsed
              ? context.l10n.publishMenuItem
              : context.l10n.publishSelectionMenuItem,
          onPressed: () {
            state.hideToolbar();
            unawaited(_publishFromEditor(selectionOnly: !collapsed));
          },
        ),
      );
    }

    // A view setting, so it is offered with or without a selection and on a
    // read-only note too. Also in Preferences → Editor and the status bar.
    final wordWrap = ref.read(settingsProvider).editorWordWrap;
    buttonItems.add(
      ContextMenuButtonItem(
        label: wordWrap
            ? context.l10n.editorWordWrapOff
            : context.l10n.editorWordWrapOn,
        onPressed: () {
          state.hideToolbar();
          unawaited(
            ref.read(settingsProvider.notifier).setEditorWordWrap(!wordWrap),
          );
        },
      ),
    );

    final position = _lastSecondaryTapDownPosition;
    // Both are global positions; the toolbar is laid out in the overlay's
    // coordinates, which the window zoom (AppZoom) scales.
    final anchors = overlayAnchors(
      context,
      position != null
          ? TextSelectionToolbarAnchors(primaryAnchor: position)
          : state.contextMenuAnchors,
    );

    return TextFieldTapRegion(
      child: AdaptiveTextSelectionToolbar.buttonItems(
        buttonItems: buttonItems,
        anchors: anchors,
      ),
    );
  }

  /// Handles Ctrl+Shift+V (Cmd+Shift+V on macOS): paste the clipboard's plain
  /// text whatever the paste preference says.
  ///
  /// Nothing binds this combination — Flutter's text shortcuts only claim
  /// Ctrl+V — so the editor is free to, and every other editor the user knows
  /// pastes without formatting on it. The paste itself is asynchronous while
  /// key handling is not, so it is started and the event claimed straight
  /// away; the alternative is letting Ctrl+V's handler run as well and pasting
  /// twice.
  KeyEventResult? _handlePastePlainKey(KeyEvent event) {
    if (event is! KeyDownEvent) return null;
    if (event.logicalKey != LogicalKeyboardKey.keyV) return null;
    if (!_editable) return null;

    final keyboard = HardwareKeyboard.instance;
    if (!keyboard.isShiftPressed) return null;
    if (!keyboard.isControlPressed && !keyboard.isMetaPressed) return null;

    unawaited(_pastePlainText());
    return KeyEventResult.handled;
  }

  /// Handles the Tab key so it inserts configurable whitespace instead of a
  /// literal tab. Runs before flutter_quill's own Tab handling (via
  /// [QuillEditorConfig.onKeyPressed]); returning null defers to the built-in
  /// behaviour, which we keep for list indentation and Shift+Tab outdent.
  KeyEventResult? _handleTabKey(
    KeyEvent event,
    Node? node,
    int tabWidth,
    bool tabAsSpaces,
  ) {
    if (event is! KeyDownEvent) return null;
    if (event.logicalKey != LogicalKeyboardKey.tab) return null;
    if (!_editable) return null;

    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return null;
    }
    // Let the editor handle Shift+Tab (list outdent) itself.
    if (keyboard.isShiftPressed) return null;

    final selection = _controller.selection;
    // For a non-collapsed selection, defer to the built-in behaviour, which
    // indents list items (and does nothing otherwise).
    if (selection.baseOffset != selection.extentOffset) return null;

    // Inside a list/checklist, keep the built-in Tab-to-indent behaviour.
    final parent = node?.parent;
    if (parent is Block) {
      final style = parent.style;
      if (style.containsKey(Attribute.ol.key) ||
          style.containsKey(Attribute.ul.key) ||
          style.containsKey(Attribute.checked.key)) {
        return null;
      }
    }

    final insert = tabAsSpaces ? ' ' * tabWidth : '\t';
    final base = selection.baseOffset;
    _controller.replaceText(base, 0, insert, null);
    _controller.updateSelection(
      TextSelection.collapsed(offset: base + insert.length),
      ChangeSource.local,
    );
    return KeyEventResult.handled;
  }

  /// Hands the editor keyboard focus the moment a mouse press lands in it.
  ///
  /// flutter_quill only asks for focus on tap-*up*, and Flutter's own gesture
  /// builder behaves the same way, so selecting text by *dragging* never
  /// focuses the editor. The selection is painted regardless of focus, which
  /// leaves the editor looking ready while Ctrl+C/Ctrl+X — routed by focus —
  /// go to whoever still holds it (usually the tree) and do nothing at all.
  /// See also `editorFocusProvider`, which covers the same trap when the
  /// search panel or the tree's inline rename takes focus away.
  ///
  /// Precise pointers only: on a touch screen a press that becomes a drag is a
  /// scroll, and focusing there would pop the soft keyboard open mid-scroll.
  /// Touch taps still focus the editor through flutter_quill's own tap-up path.
  void _focusOnPointerDown(PointerDownEvent event) {
    if (event.kind == PointerDeviceKind.touch) return;
    final node = _effectiveFocusNode;
    if (!node.hasFocus && node.canRequestFocus) node.requestFocus();
  }

  /// Puts focus back in the editor after a toolbar button that took it away.
  ///
  /// Pressing Italic/Bold with an empty selection only *arms* the style: quill
  /// parks it in `toggledStyle` and applies it to the next character typed.
  /// Any selection update wipes `toggledStyle`, so when the press costs the
  /// editor its focus, the click the user needs to get back into the text
  /// disarms the button again and they carry on typing in the plain font.
  ///
  /// The toolbar sits in a [TextFieldTapRegion] so an ordinary button press no
  /// longer unfocuses the editor at all; this covers the buttons that open a
  /// route of their own — the header dropdown, the link dialog, the image
  /// picker — which take focus with them regardless.
  void _returnFocusToEditor() {
    // Only ever reclaim focus that was ours: grabbing it from a user who never
    // put the caret in the text would pop the soft keyboard open on a phone.
    if (!_editorHadFocus) return;
    final node = _effectiveFocusNode;
    if (!node.hasFocus && node.canRequestFocus) node.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(editorRevealProvider, (_, next) {
      if (next != null) _scheduleReveal();
    });
    final theme = Theme.of(context);
    final settings = ref.watch(settingsProvider);
    final recentFonts = ref.watch(recentEditorFontsProvider);
    final taskId = widget.taskId;
    // Watched, not read: the mic button is a stop button while recording.
    final recordingMemo = ref.watch(voiceMemoProvider).isRecording;
    final tabWidth = settings.editorTabWidth;
    final tabAsSpaces = settings.editorTabAsSpaces;
    final userFontStyle = fontSettingsToStyle(
      settings,
      base: theme.textTheme.bodyMedium,
    );
    // Letter spacing is not scaled with the text, so the unit is.
    _tableGapUnit = MediaQuery.textScalerOf(context)
        .scale(userFontStyle.fontSize ?? 14);
    // Inline code and code blocks are set in the bundled console font. quill's
    // own styles name Roboto Mono, which is bundled nowhere this app runs, so
    // the Code button changed nothing visible — the text fell back to the
    // paragraph face. The background follows the theme rather than quill's
    // fixed light grey, which was unreadable in the dark theme.
    final codeStyle = userFontStyle.copyWith(
      fontFamily: kMonospaceFont,
      fontWeight: FontWeight.normal,
      fontStyle: FontStyle.normal,
    );
    final inlineCodeStyle = codeStyle.copyWith(
      color: theme.colorScheme.primary.withValues(alpha: 0.9),
    );
    final defaultStyles = DefaultStyles.getInstance(context).merge(
      DefaultStyles(
        paragraph: DefaultTextBlockStyle(
          userFontStyle,
          const HorizontalSpacing(0, 0),
          const VerticalSpacing(6, 0),
          const VerticalSpacing(0, 0),
          null,
        ),
        inlineCode: InlineCodeStyle(
          style: inlineCodeStyle,
          header1: inlineCodeStyle.copyWith(fontSize: 32),
          header2: inlineCodeStyle.copyWith(fontSize: 22),
          header3: inlineCodeStyle.copyWith(fontSize: 18),
          backgroundColor: theme.colorScheme.surfaceContainerHighest,
          radius: const Radius.circular(3),
        ),
        code: DefaultTextBlockStyle(
          codeStyle.copyWith(height: 1.3),
          const HorizontalSpacing(0, 0),
          const VerticalSpacing(6, 0),
          const VerticalSpacing(0, 0),
          BoxDecoration(
            color: theme.colorScheme.surfaceContainerHigh,
            borderRadius: NooChrome.of(context).smallRadius,
          ),
        ),
      ),
    );
    final hidden = settings.editorToolbarHidden;
    bool shows(EditorToolbarButton button) => !hidden.contains(button);

    final compact = isCompactLayout(context);
    final divider = BorderSide(color: theme.dividerColor);
    final floatingActions =
        settings.editorFloatingActions && taskId != null && _editable;

    // Hidden rather than removed when [_showToolbar] says so: a dropdown's
    // button awaits the menu it opened and applies the pick to the controller
    // afterwards, which it cannot do from a disposed State.
    final toolbar = Visibility(
      visible: _showToolbar(context),
      maintainState: true,
      child:
        // Toolbar. Inside a TextFieldTapRegion so that pressing a button
        // doesn't register as a tap outside the editor — which unfocuses it
        // and costs the user the style they just armed. See
        // _returnFocusToEditor.
        TextFieldTapRegion(
          child: Container(
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLow,
              // The edge that meets the text: below the toolbar on a desktop,
              // above it on a phone, where the toolbar sits under the text.
              border:
                  compact ? Border(top: divider) : Border(bottom: divider),
            ),
            child: QuillSimpleToolbar(
              controller: _controller,
              // Each `show…` below is a button the user can take off the
              // toolbar in Preferences (EditorToolbarButton); the ones that
              // are plain `false` are never offered.
              config: QuillSimpleToolbarConfig(
                showUndo: shows(EditorToolbarButton.undoRedo),
                showRedo: shows(EditorToolbarButton.undoRedo),
                showFontFamily: shows(EditorToolbarButton.fontFamily),
                showFontSize: shows(EditorToolbarButton.fontSize),
                showBoldButton: shows(EditorToolbarButton.bold),
                showItalicButton: shows(EditorToolbarButton.italic),
                showUnderLineButton: shows(EditorToolbarButton.underline),
                showStrikeThrough: shows(EditorToolbarButton.strikeThrough),
                showInlineCode: shows(EditorToolbarButton.inlineCode),
                showColorButton: shows(EditorToolbarButton.textColor),
                showBackgroundColorButton:
                    shows(EditorToolbarButton.highlightColor),
                showClearFormat: shows(EditorToolbarButton.clearFormat),
                showHeaderStyle: shows(EditorToolbarButton.headings),
                showListNumbers: shows(EditorToolbarButton.numberedList),
                showListBullets: shows(EditorToolbarButton.bulletedList),
                showListCheck: shows(EditorToolbarButton.checklist),
                showCodeBlock: shows(EditorToolbarButton.codeBlock),
                showQuote: shows(EditorToolbarButton.quote),
                showIndent: shows(EditorToolbarButton.indent),
                showLink: shows(EditorToolbarButton.link),
                showSubscript: false,
                showSuperscript: false,
                showSearchButton: false,
                showClipboardCut: false,
                showClipboardCopy: false,
                showClipboardPaste: false,
                multiRowsDisplay: false,
                toolbarIconCrossAlignment: WrapCrossAlignment.center,
                customButtons: [
                  if (taskId != null &&
                      !widget.readOnly &&
                      shows(EditorToolbarButton.insertImage))
                    QuillToolbarCustomButtonOptions(
                      icon: const Icon(Icons.image_outlined, size: 18),
                      tooltip: context.l10n.editorInsertImage,
                      onPressed: () =>
                          insertImagesFromPicker(ref, _controller, taskId),
                    ),
                  if (taskId != null &&
                      !widget.readOnly &&
                      shows(EditorToolbarButton.voiceMemo))
                    QuillToolbarCustomButtonOptions(
                      icon: Icon(
                        recordingMemo ? Icons.stop_circle_outlined : Icons.mic_none,
                        size: 18,
                        color: recordingMemo ? theme.colorScheme.error : null,
                      ),
                      tooltip: recordingMemo
                          ? context.l10n.editorStopRecording
                          : context.l10n.editorRecordVoiceMemo,
                      onPressed: () =>
                          toggleVoiceMemo(context, ref, taskId),
                    ),
                ],
                buttonOptions: QuillSimpleToolbarButtonOptions(
                  base: QuillToolbarBaseButtonOptions(
                    iconSize: 18,
                    iconButtonFactor: 1.2,
                    afterButtonPressed: _returnFocusToEditor,
                  ),
                  // Neither dropdown may be given a `width`: that switches its
                  // label to an Expanded inside a Row, and the single-row
                  // toolbar lays out unbounded, which asserts.
                  // Both drawn by editor_font_buttons.dart, which name the
                  // font and size the text is in — quill's read "Font" and
                  // "Size" for anything without the attribute, which is most
                  // text. The builders are untyped on purpose: quill's options
                  // resolver casts them to `(dynamic, dynamic) => Widget`,
                  // which a typed closure is not.
                  fontFamily: QuillToolbarFontFamilyButtonOptions(
                    childBuilder: (dynamic options, dynamic extra) =>
                        EditorFontFamilyButton(
                      controller: _controller,
                      items: editorFontFamilies(
                          monospaceOnly: settings.monospaceFontsOnly),
                      contentFamily: settings.fontFamily,
                      recent: recentFonts,
                      onUsed: (family) => ref
                          .read(recentEditorFontsProvider.notifier)
                          .used(family),
                      afterPressed: _returnFocusToEditor,
                    ),
                  ),
                  fontSize: QuillToolbarFontSizeButtonOptions(
                    childBuilder: (dynamic options, dynamic extra) =>
                        EditorFontSizeButton(
                      controller: _controller,
                      items: kEditorFontSizes,
                      styles: defaultStyles,
                      afterPressed: _returnFocusToEditor,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
    );

    return Column(
      children: [
        // On a phone the toolbar goes at the bottom instead — see below.
        if (!compact) toolbar,
        // Recording strip. Draws nothing unless a memo is being recorded or
        // the last attempt failed, and sits outside the editor so collapsing
        // the attachments panel cannot take a recording with it.
        if (!widget.readOnly)
          const VoiceMemoBar(),
        // Editor, with the floating buttons over its bottom-right corner when
        // they are turned on.
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: _buildEditor(
                  compact,
                  defaultStyles,
                  tabWidth,
                  tabAsSpaces,
                  bottomInset: floatingActions
                      ? EditorFloatingActions.reservedHeight(context)
                      : 0,
                  wrapLines: settings.editorWordWrap,
                ),
              ),
              if (_hintSelection != null)
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      key: _hintKey,
                      painter: SearchHintPainter(
                        progress: _hintController,
                        scroll: _scrollController,
                        rects: _hintRects,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                ),
              if (floatingActions)
                Positioned(
                  right: compact ? 12 : 20,
                  bottom: compact ? 12 : 16,
                  child: EditorFloatingActions(taskId: taskId),
                ),
            ],
          ),
        ),
        // At the bottom on a phone, where the Scaffold's keyboard inset puts
        // it directly on top of the soft keyboard: under the thumb, beside the
        // keyboard's own row of suggestions.
        if (compact) toolbar,
      ],
    );
  }

  Widget _buildEditor(
    bool compact,
    DefaultStyles defaultStyles,
    int tabWidth,
    bool tabAsSpaces, {
    required double bottomInset,
    required bool wrapLines,
  }) {
    return Padding(
      // Half on a phone, where 32dp of margin is text that does not fit.
      padding: EdgeInsets.all(compact ? 8 : 16),
      // Capture the right-click position before the editor builds its
      // context menu, so we can anchor the menu at the pointer.
      child: Listener(
        onPointerDown: (event) {
          if (event.buttons == kSecondaryButton) {
            _lastSecondaryTapDownPosition = event.position;
          } else if (event.buttons == kPrimaryButton) {
            // A left-click means the next toolbar (e.g. after a keyboard
            // selection) should anchor to the selection, not a stale
            // right-click spot.
            _lastSecondaryTapDownPosition = null;
            _focusOnPointerDown(event);
          }
        },
        // Ctrl+Right in the last word of the document walks off the end
        // inside quill and comes back measured in the first line; this
        // stops it at the end of the text. See WordNavigationActions.
        child: WordNavigationActions(
          controller: _controller,
          child: QuillEditor(
            key: _quillKey,
            controller: _controller,
            scrollController: _scrollController,
            focusNode: _effectiveFocusNode,
            config: QuillEditorConfig(
              placeholder: widget.hintText ?? context.l10n.editorStartTyping,
              readOnlyMouseCursor: SystemMouseCursors.text,
              // quill paints the caret *under* the line everywhere but on
              // Apple platforms, so a highlight (a text span's background) is
              // drawn over it and hides all but the 2px that stick out above
              // the line.
              paintCursorAboveText: true,
              // Room under the last line to scroll it clear of the
              // floating buttons, which would otherwise sit on it.
              padding: EdgeInsets.only(bottom: bottomInset),
              expands: true,
              autoFocus: false,
              scrollable: true,
              // Off: lines run on and the editor scrolls sideways (the fork's
              // QuillEditorConfig.wrapLines; quill has no such mode).
              wrapLines: wrapLines,
              customStyles: defaultStyles,
              // The column gaps of a fitted table (Format as table).
              customStyleBuilder: (attribute) =>
                  tableGapStyle(attribute, _tableGapUnit),
              embedBuilders: [
                AttachmentImageEmbedBuilder(taskId: widget.taskId),
              ],
              contextMenuBuilder: _buildContextMenu,
              // Links between notes: without the prefix quill takes the
              // reference for a bare host name and puts https:// before it.
              onLaunchUrl: _openLink,
              customLinkPrefixes: const [kTaskLinkPrefix],
              onKeyPressed: (event, node) =>
                  _linkPicker.handleKey(event) ??
                  _handlePastePlainKey(event) ??
                  _handleTabKey(event, node, tabWidth, tabAsSpaces),
            ),
          ),
        ),
      ),
    );
  }
}
