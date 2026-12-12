import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noo/presentation/providers/settings_provider.dart';
import 'package:noo/presentation/widgets/app_zoom.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Whole-window zoom: the app is laid out smaller and painted larger, so it
/// fills the window at every factor, and taps land where they are drawn.
void main() {
  const secureStorageChannel =
      MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (call) async {
      return switch (call.method) {
        'readAll' => <String, String>{},
        'containsKey' => false,
        _ => null,
      };
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, null);
  });

  test('steps walk the browser ladder and stop at the ends', () {
    expect(nextUiZoom(1.0, 1), 1.1);
    expect(nextUiZoom(1.0, -1), 0.9);
    expect(nextUiZoom(2.0, 1), 2.0);
    expect(nextUiZoom(0.5, -1), 0.5);
    expect(nextUiZoom(1.2, 1), 1.25, reason: 'off-ladder goes to the next');
    expect(nextUiZoom(1.2, -1), 1.1);
  });

  for (final zoom in [0.5, 1.0, 1.5, 2.0]) {
    testWidgets('at $zoom the app fills the window and is hit where drawn',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Size? seen;
      var taps = 0;
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(size: Size(800, 600)),
          child: AppZoom(
            factor: zoom,
            child: Builder(builder: (context) {
              seen = MediaQuery.sizeOf(context);
              return Directionality(
                textDirection: TextDirection.ltr,
                child: Stack(children: [
                  Positioned(
                    left: 100,
                    top: 100,
                    width: 50,
                    height: 50,
                    child: GestureDetector(
                      key: const Key('target'),
                      onTap: () => taps++,
                      child: const ColoredBox(color: Color(0xFF000000)),
                    ),
                  ),
                ]),
              );
            }),
          ),
        ),
      );

      expect(seen, Size(800 / zoom, 600 / zoom));
      final rect = tester.getRect(find.byKey(const Key('target')));
      expect(rect, Rect.fromLTWH(100 * zoom, 100 * zoom, 50 * zoom, 50 * zoom));

      // Inside the drawn box, but outside the unscaled one (or the reverse).
      await tester.tapAt(rect.bottomRight - const Offset(2, 2));
      expect(taps, 1);
      if (zoom != 1.0) {
        // Where the box would be unzoomed: nothing is drawn there now.
        await tester.tapAt(const Offset(125, 125));
        expect(taps, 1,
            reason: 'a tap lands on what is drawn there, not what is laid out');
      }
    });
  }

  testWidgets('Ctrl+= / Ctrl+- / Ctrl+0 change the stored zoom',
      (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(settingsProvider);
    await tester.runAsync(() async {
      for (var i = 0; i < 3; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });

    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: (context, child) => AppZoomHost(child: child!),
          home: Scaffold(body: TextField(focusNode: focus, autofocus: true)),
        ),
      ),
    );
    await tester.pump();
    expect(focus.hasFocus, isTrue);

    Future<void> chord(LogicalKeyboardKey key) async {
      await tester.runAsync(() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      });
      await tester.pump();
    }

    double zoom() => container.read(settingsProvider).uiZoom;

    await chord(LogicalKeyboardKey.equal);
    expect(zoom(), 1.1, reason: 'bubbles up from a focused text field');
    await chord(LogicalKeyboardKey.numpadAdd);
    expect(zoom(), 1.25);
    await chord(LogicalKeyboardKey.minus);
    expect(zoom(), 1.1);
    await chord(LogicalKeyboardKey.digit0);
    expect(zoom(), 1.0);
  });
}
