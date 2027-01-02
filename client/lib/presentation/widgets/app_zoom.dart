import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/menu_shortcuts.dart';
import '../providers/settings_provider.dart';

/// Whole-window zoom, the way a browser, VSCode or Electron app zooms: every
/// pixel of the app — text, icons, padding, row heights, the title bar,
/// dialogs and menus — grows or shrinks together.
///
/// Flutter has no page zoom, and scaling text alone ([TextScaler]) would not
/// do it here: quill never reads the text scaler, so the note would stay put,
/// and the icons and the fixed-height rows would not follow. Instead the app
/// is laid out in a box `1 / zoom` the window's size and painted scaled by
/// `zoom` ([_RenderZoom]). The [MediaQuery] below is rewritten to match — the
/// smaller size, and a device pixel ratio `zoom` times the window's, so images
/// are decoded for the pixels they will actually cover.
///
/// Why a transform and not a larger device pixel ratio for the whole view
/// (a `RendererBinding.createViewConfigurationFor` override, which is how a
/// browser does it): the gesture binding converts pointer positions with the
/// *window's* ratio, privately, and the text input connection reports the
/// caret to the IME in logical pixels the engine multiplies by that same
/// ratio — both would be off by the zoom. Under a transform every
/// `localToGlobal` includes the scale, so hit testing, the IME caret, drag and
/// drop and tooltips are right without being told.
///
/// What a transform does not fix: code that takes a *global* position for a
/// position in the overlay. The overlay sits under the zoom, so its
/// coordinates are the global ones divided by it. Flutter's own text
/// selection toolbar does exactly that with [EditableTextState.contextMenuAnchors];
/// [overlayAnchors] converts them, and every menu opened at a pointer
/// position has to go through [Overlay]'s `globalToLocal`.
///
/// Mounted for desktops only (`app.dart`), inside the mini tracker host,
/// which sizes the native window itself and must not be zoomed. The tree
/// shape is the same at every factor, 1.0 included, so a zoom step never
/// remounts the app beneath it.
class AppZoom extends StatelessWidget {
  const AppZoom({super.key, required this.factor, required this.child});

  final double factor;
  final Widget child;

  /// The zoom in force at [context], 1.0 outside any [AppZoom].
  static double factorOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ZoomScope>()?.factor ?? 1.0;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final f = factor;
    return _ZoomScope(
      factor: f,
      child: _Zoom(
        factor: f,
        child: MediaQuery(
          data: f == 1.0
              ? media
              : media.copyWith(
                  size: media.size / f,
                  devicePixelRatio: media.devicePixelRatio * f,
                  padding: media.padding / f,
                  viewPadding: media.viewPadding / f,
                  viewInsets: media.viewInsets / f,
                  systemGestureInsets: media.systemGestureInsets / f,
                ),
          child: child,
        ),
      ),
    );
  }
}

/// The steps Ctrl+= and Ctrl+- walk, a browser's: fine around 100 %, coarser
/// further out.
const List<double> kUiZoomSteps = [
  0.5, 0.67, 0.75, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, //
];

/// The step after [current] in [direction] (+1 in, -1 out), or [current] at
/// either end. A value between steps (a hand-edited preference) goes to the
/// nearest step in that direction.
double nextUiZoom(double current, int direction) {
  const eps = 1e-6;
  if (direction > 0) {
    for (final step in kUiZoomSteps) {
      if (step > current + eps) return step;
    }
  } else {
    for (final step in kUiZoomSteps.reversed) {
      if (step < current - eps) return step;
    }
  }
  return current;
}

/// [AppZoom] at the stored zoom, plus the keys that change it: Ctrl+= (or
/// Ctrl++, Ctrl+numpad +) in, Ctrl+- out, Ctrl+0 back to 100 % — ⌘ on macOS.
///
/// The keys are taken on a focus node above the navigator, so they reach it
/// by bubbling up from whatever has focus, a dialog included. A focused
/// widget that binds one of them itself keeps it: quill's Ctrl+0 ("normal
/// paragraph") still works in the note, and Ctrl+0 resets the zoom from
/// anywhere else.
class AppZoomHost extends ConsumerWidget {
  const AppZoomHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zoom = ref.watch(settingsProvider.select((s) => s.uiZoom));
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (node, event) {
        final direction = uiZoomKeyDirection(event);
        if (direction == null) return KeyEventResult.ignored;
        final notifier = ref.read(settingsProvider.notifier);
        final current = ref.read(settingsProvider).uiZoom;
        final next = direction == 0 ? 1.0 : nextUiZoom(current, direction);
        notifier.setUiZoom(next);
        return KeyEventResult.handled;
      },
      child: AppZoom(factor: zoom, child: child),
    );
  }
}

/// +1 zoom in, -1 out, 0 reset, null when [event] is none of the zoom keys.
///
/// Shift is let through: on a US layout `+` *is* Shift+=, and Ctrl+Shift+=
/// is what "Ctrl++" means there. Layouts with a key of its own for `+` report
/// it as [LogicalKeyboardKey.add].
@visibleForTesting
int? uiZoomKeyDirection(KeyEvent event) {
  if (event is KeyUpEvent) return null;
  final keyboard = HardwareKeyboard.instance;
  final primary = usesCommandModifier
      ? keyboard.isMetaPressed
      : keyboard.isControlPressed;
  final other = usesCommandModifier
      ? keyboard.isControlPressed
      : keyboard.isMetaPressed;
  if (!primary || other || keyboard.isAltPressed) return null;
  final key = event.logicalKey;
  if (key == LogicalKeyboardKey.equal ||
      key == LogicalKeyboardKey.add ||
      key == LogicalKeyboardKey.numpadAdd) {
    return 1;
  }
  if (key == LogicalKeyboardKey.minus ||
      key == LogicalKeyboardKey.numpadSubtract) {
    return -1;
  }
  if (event is KeyRepeatEvent) return null;
  if (key == LogicalKeyboardKey.digit0 || key == LogicalKeyboardKey.numpad0) {
    return 0;
  }
  return null;
}

/// [anchors], which Flutter's text fields give in global coordinates, in the
/// coordinates of the root overlay the context menu is shown in. The same
/// thing outside a zoom; under one, without it the menu opens `zoom` times
/// as far from the window's corner as the pointer is.
TextSelectionToolbarAnchors overlayAnchors(
  BuildContext context,
  TextSelectionToolbarAnchors anchors,
) {
  final overlay =
      Overlay.maybeOf(context, rootOverlay: true)?.context.findRenderObject()
          as RenderBox?;
  if (overlay == null || !overlay.hasSize) return anchors;
  return TextSelectionToolbarAnchors(
    primaryAnchor: overlay.globalToLocal(anchors.primaryAnchor),
    secondaryAnchor: anchors.secondaryAnchor == null
        ? null
        : overlay.globalToLocal(anchors.secondaryAnchor!),
  );
}

/// Flutter's default context menu for a text field, at the right place under
/// a zoom. For `TextField.contextMenuBuilder`.
Widget zoomAwareContextMenu(
  BuildContext context,
  EditableTextState editableTextState,
) {
  return AdaptiveTextSelectionToolbar.buttonItems(
    buttonItems: editableTextState.contextMenuButtonItems,
    anchors: overlayAnchors(context, editableTextState.contextMenuAnchors),
  );
}

class _ZoomScope extends InheritedWidget {
  const _ZoomScope({required this.factor, required super.child});

  final double factor;

  @override
  bool updateShouldNotify(_ZoomScope oldWidget) => factor != oldWidget.factor;
}

class _Zoom extends SingleChildRenderObjectWidget {
  const _Zoom({required this.factor, super.child});

  final double factor;

  @override
  _RenderZoom createRenderObject(BuildContext context) => _RenderZoom(factor);

  @override
  void updateRenderObject(BuildContext context, _RenderZoom renderObject) {
    renderObject.zoom = factor;
  }
}

/// Lays its child out at `1 / zoom` of the space it is given and paints it
/// `zoom` times larger, so the child fills that space exactly.
class _RenderZoom extends RenderProxyBox {
  _RenderZoom(this._zoom);

  double _zoom;
  set zoom(double value) {
    if (value == _zoom) return;
    _zoom = value;
    markNeedsLayout();
  }

  Matrix4 get _transform => Matrix4.diagonal3Values(_zoom, _zoom, 1);

  double _in(double v) => v.isFinite ? v / _zoom : v;

  BoxConstraints _inner(BoxConstraints c) => BoxConstraints(
    minWidth: _in(c.minWidth),
    maxWidth: _in(c.maxWidth),
    minHeight: _in(c.minHeight),
    maxHeight: _in(c.maxHeight),
  );

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(_inner(constraints), parentUsesSize: true);
    size = constraints.constrain(child.size * _zoom);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final child = this.child;
    if (child == null) return constraints.smallest;
    return constraints.constrain(
      child.getDryLayout(_inner(constraints)) * _zoom,
    );
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      (child?.getMinIntrinsicWidth(_in(height)) ?? 0) * _zoom;
  @override
  double computeMaxIntrinsicWidth(double height) =>
      (child?.getMaxIntrinsicWidth(_in(height)) ?? 0) * _zoom;
  @override
  double computeMinIntrinsicHeight(double width) =>
      (child?.getMinIntrinsicHeight(_in(width)) ?? 0) * _zoom;
  @override
  double computeMaxIntrinsicHeight(double width) =>
      (child?.getMaxIntrinsicHeight(_in(width)) ?? 0) * _zoom;

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;
    if (_zoom == 1.0) {
      layer = null;
      context.paintChild(child, offset);
      return;
    }
    layer = context.pushTransform(
      needsCompositing,
      offset,
      _transform,
      (context, offset) => context.paintChild(child, offset),
      oldLayer: layer is TransformLayer ? layer as TransformLayer : null,
    );
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final child = this.child;
    if (child == null) return false;
    return result.addWithPaintTransform(
      transform: _transform,
      position: position,
      hitTest: (result, position) => child.hitTest(result, position: position),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    transform.multiply(_transform);
  }
}
