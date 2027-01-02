import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';

import '../../../core/constants/fonts.dart';
import '../../../l10n/l10n.dart';

/// The editor toolbar's Font and Size menus, drawn in place of flutter_quill's
/// own through their options' `childBuilder`.
///
/// quill's buttons name a value only when the text under the caret carries
/// the attribute itself, with a value that is one of the menu's items, and
/// read "Font" / "Size" otherwise. Most text carries neither attribute — it is
/// in the content font from Preferences — so moving through a note mostly
/// showed the placeholders, and a family or size set by a paste (or a family
/// hidden by *Monospace fonts only*) did too. These name what the text is
/// actually drawn in.

/// The Font menu: the `font` attribute's family, whatever it is, and
/// otherwise [contentFamily].
class EditorFontFamilyButton extends StatelessWidget {
  const EditorFontFamilyButton({
    super.key,
    required this.controller,
    required this.items,
    required this.contentFamily,
    this.recent = const [],
    this.onUsed,
    this.afterPressed,
  });

  final QuillController controller;

  /// Menu entries, label → stored `font` value; `Clear` removes the attribute.
  final Map<String, String> items;

  /// The content font from Preferences: what text without a `font`
  /// attribute is drawn in. Null only when the user chose "System default"
  /// there — a fresh install names `AppSettings.kDefaultFontFamily`.
  final String? contentFamily;

  /// Families picked here before, most recent first. Those [items] offers
  /// are listed on top of the menu, ahead of the groups.
  final List<String> recent;

  /// Told the family each time one is picked, so the caller can keep
  /// [recent].
  final ValueChanged<String>? onUsed;

  final VoidCallback? afterPressed;

  _DropdownItem _family(String label, String value, {String? keyPrefix}) =>
      _DropdownItem(
        label: label,
        keyName: keyPrefix == null ? label : '$keyPrefix:$label',
        // The menu labels render in their own family, which is the only
        // preview of a font the user gets.
        fontFamily: value,
        onSelected: () {
          controller.formatSelection(
              Attribute.fromKeyValue(Attribute.font.key, value));
          onUsed?.call(value);
        },
      );

  /// Recently used on top, then the families by kind — a submenu each, or
  /// the families themselves when only one kind is on offer (*Monospace
  /// fonts only*) — then Clear.
  List<_DropdownItem> _menu(BuildContext context) {
    final labels = {
      for (final entry in items.entries)
        if (entry.value != 'Clear') entry.value: entry.key,
    };
    final groups = [
      for (final group in kEditorFontGroups)
        (
          group,
          [
            for (final family in group.families)
              if (labels.containsKey(family)) family,
          ],
        ),
    ].where((g) => g.$2.isNotEmpty).toList();
    final grouped = {for (final g in groups) ...g.$2};
    final recents = [
      for (final family in recent)
        if (labels.containsKey(family)) family,
    ];
    return [
      if (recents.isNotEmpty) ...[
        _DropdownItem.header(context.l10n.editorFontRecent),
        for (final family in recents)
          _family(labels[family]!, family, keyPrefix: 'recent'),
        const _DropdownItem.divider(),
      ],
      if (groups.length == 1)
        for (final family in groups.single.$2) _family(labels[family]!, family)
      else
        for (final (group, families) in groups)
          _DropdownItem.submenu(
            label: group.label,
            children: [
              for (final family in families) _family(labels[family]!, family),
            ],
          ),
      // Anything the caller offers that no group knows still gets an entry.
      for (final entry in labels.entries)
        if (!grouped.contains(entry.key)) _family(entry.value, entry.key),
      if (items.containsValue('Clear')) ...[
        const _DropdownItem.divider(),
        _DropdownItem(
          label: 'Clear',
          isClear: true,
          onSelected: () => controller.formatSelection(
              Attribute.fromKeyValue(Attribute.font.key, null)),
        ),
      ],
    ];
  }

  String _label() {
    final value =
        controller.getSelectionStyle().attributes[Attribute.font.key]?.value;
    if (value is String && value.isNotEmpty) {
      for (final entry in items.entries) {
        if (entry.value == value) return entry.key;
      }
      return fontFamilyLabel(value);
    }
    return fontFamilyLabel(contentFamily);
  }

  @override
  Widget build(BuildContext context) => _ToolbarDropdown(
        controller: controller,
        tooltip: context.l10n.editorFontFamily,
        label: _label,
        maxLabelWidth: 140,
        afterPressed: afterPressed,
        items: _menu(context),
      );
}

/// The Size menu: the `size` attribute's size, whatever it is; on a heading
/// line the heading's size; and otherwise the paragraph size, which is the
/// content font size from Preferences. All of it is read from [styles], the
/// styles the editor itself renders with, so the label cannot disagree with
/// the text.
class EditorFontSizeButton extends StatelessWidget {
  const EditorFontSizeButton({
    super.key,
    required this.controller,
    required this.items,
    required this.styles,
    this.afterPressed,
  });

  final QuillController controller;

  /// Menu entries, label → stored `size` value; `0` removes the attribute.
  final Map<String, String> items;

  final DefaultStyles styles;

  final VoidCallback? afterPressed;

  String _label() {
    final attributes = controller.getSelectionStyle().attributes;
    final value = attributes[Attribute.size.key]?.value;
    switch (value) {
      case 'small':
        return _named(appL10n.editorSizeSmall, styles.sizeSmall?.fontSize);
      case 'large':
        return _named(appL10n.editorSizeLarge, styles.sizeLarge?.fontSize);
      case 'huge':
        return _named(appL10n.editorSizeHuge, styles.sizeHuge?.fontSize);
      case num():
        return formatFontSize(value.toDouble());
      case String() when double.tryParse(value) != null:
        return formatFontSize(double.parse(value));
    }
    final header = switch (attributes[Attribute.header.key]?.value) {
      1 => styles.h1,
      2 => styles.h2,
      3 => styles.h3,
      4 => styles.h4,
      5 => styles.h5,
      6 => styles.h6,
      _ => null,
    };
    final size = (header ?? styles.paragraph)?.style.fontSize;
    return size == null ? appL10n.editorSizeLabel : formatFontSize(size);
  }

  /// quill's named sizes are a size of their own in the editor's styles;
  /// the number is what the user can compare against the menu.
  static String _named(String name, double? size) =>
      size == null ? name : formatFontSize(size);

  @override
  Widget build(BuildContext context) => _ToolbarDropdown(
        controller: controller,
        tooltip: context.l10n.editorFontSize,
        label: _label,
        afterPressed: afterPressed,
        items: [
          for (final entry in items.entries)
            _DropdownItem(
              label: entry.key,
              isClear: entry.value == '0',
              onSelected: () => controller.formatSelection(
                Attribute.fromKeyValue(
                  Attribute.size.key,
                  // Stored as a number, as quill's own button stores it.
                  entry.value == '0' ? null : double.parse(entry.value),
                ),
              ),
            ),
        ],
      );
}

/// A point size as the toolbar writes it: `14`, not `14.0`; `10.5` as is.
String formatFontSize(double size) => size == size.roundToDouble()
    ? size.round().toString()
    : size.toStringAsFixed(1);

enum _ItemKind { action, submenu, header, divider }

class _DropdownItem {
  const _DropdownItem({
    required this.label,
    required VoidCallback this.onSelected,
    String? keyName,
    this.isClear = false,
    this.fontFamily,
  })  : kind = _ItemKind.action,
        keyName = keyName ?? label,
        children = const [];

  /// A branch: [children] open beside it.
  const _DropdownItem.submenu({required this.label, required this.children})
      : kind = _ItemKind.submenu,
        keyName = 'group:$label',
        onSelected = null,
        isClear = false,
        fontFamily = null;

  /// A caption over the entries that follow; not selectable.
  const _DropdownItem.header(this.label)
      : kind = _ItemKind.header,
        keyName = 'header:$label',
        onSelected = null,
        isClear = false,
        fontFamily = null,
        children = const [];

  const _DropdownItem.divider()
      : kind = _ItemKind.divider,
        label = '',
        keyName = '',
        onSelected = null,
        isClear = false,
        fontFamily = null,
        children = const [];

  final _ItemKind kind;
  final String label;

  /// Names the entry's key. The label alone is not enough: a recently used
  /// family is listed a second time in its group, and the generic families
  /// share their name with the group they are in.
  final String keyName;
  final VoidCallback? onSelected;
  final bool isClear;
  final String? fontFamily;
  final List<_DropdownItem> children;
}

/// The shell both menus share: a label that follows the caret, and a menu.
class _ToolbarDropdown extends StatefulWidget {
  const _ToolbarDropdown({
    required this.controller,
    required this.tooltip,
    required this.label,
    required this.items,
    this.maxLabelWidth,
    this.afterPressed,
  });

  final QuillController controller;
  final String tooltip;

  /// Recomputed whenever the controller changes — selection or content.
  final String Function() label;
  final List<_DropdownItem> items;

  /// Bounds a long label, so it cannot push the rest of the single-row
  /// toolbar around as the caret moves.
  final double? maxLabelWidth;
  final VoidCallback? afterPressed;

  @override
  State<_ToolbarDropdown> createState() => _ToolbarDropdownState();
}

class _ToolbarDropdownState extends State<_ToolbarDropdown> {
  static const double _iconSize = 18;
  static const double _iconButtonFactor = 1.2;

  final _menuController = MenuController();

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant _ToolbarDropdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _toggleMenu() {
    if (_menuController.isOpen) {
      _menuController.close();
    } else {
      _menuController.open();
    }
    widget.afterPressed?.call();
  }

  Widget _menuEntry(BuildContext context, _DropdownItem item) =>
      switch (item.kind) {
        _ItemKind.divider => const Divider(height: 9),
        _ItemKind.header => Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
            child: Text(
              item.label,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ),
        _ItemKind.submenu => SubmenuButton(
            key: ValueKey(item.keyName),
            menuChildren: [
              for (final child in item.children) _menuEntry(context, child),
            ],
            child: Text(item.label),
          ),
        _ItemKind.action => MenuItemButton(
            key: ValueKey(item.keyName),
            onPressed: () {
              item.onSelected!();
              widget.afterPressed?.call();
            },
            // The key stays on the stored label; only the shown text of
            // the clear entry is translated.
            child: Text(
              item.isClear ? context.l10n.commonClear : item.label,
              style: TextStyle(
                fontFamily: item.fontFamily,
                color: item.isClear ? Colors.red : null,
              ),
            ),
          ),
      };

  @override
  Widget build(BuildContext context) {
    Widget label = Text(
      widget.label(),
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: _iconSize / 1.15),
    );
    if (widget.maxLabelWidth != null) {
      label = ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.maxLabelWidth!),
        child: label,
      );
    }
    return Tooltip(
      message: widget.tooltip,
      child: MenuAnchor(
        controller: _menuController,
        menuChildren: [
          for (final item in widget.items) _menuEntry(context, item),
        ],
        child: QuillToolbarIconButton(
          isSelected: false,
          iconTheme: null,
          onPressed: _toggleMenu,
          icon: Padding(
            padding: const EdgeInsets.only(left: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                label,
                const Icon(
                  Icons.arrow_drop_down,
                  size: _iconSize * _iconButtonFactor,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
