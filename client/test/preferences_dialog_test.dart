import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noo/core/constants/table_separator.dart';
import 'package:noo/core/theme/app_theme.dart';
import 'package:noo/presentation/providers/audio_device_provider.dart';
import 'package:noo/presentation/providers/voice_memo_provider.dart';
import 'package:noo/presentation/providers/settings_provider.dart';
import 'package:noo/presentation/widgets/dialogs/classic_form.dart';
import 'package:noo/presentation/widgets/dialogs/preferences_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'data/audio/audio_fakes.dart';
import 'package:noo/core/theme/ui_style.dart';
import 'package:noo/presentation/widgets/window_title_bar.dart';

/// Covers the preferences dialog's layout at both the default UI font size and
/// the largest scale Appearance offers (failing on any overflow), and its
/// OK / Cancel semantics — edits apply live, so Cancel has to roll them back.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The sync server password lives in the keychain, so Cancel's rollback goes
  // through this channel. Left unmocked it never answers inside fake async,
  // and the rollback — plus the pop that follows it — hangs forever.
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

  Future<void> pumpDialog(
    WidgetTester tester, {
    required int tab,
    double fontSizeFactor = 1.0,
    Size size = const Size(1280, 900),
    FakeTranscription? transcriber,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          // Otherwise the Voice memos tab reaches for the real audio engine,
          // which has no native library under `flutter test`, and the device
          // rows would only ever be exercised in their error state.
          audioDeviceSourceProvider.overrideWithValue(FakeAudioDeviceSource()),
          // The real service reaches `path_provider` when the
          // container is disposed, which throws at teardown here — and a test
          // that pressed Download would otherwise fetch 141MB from HuggingFace.
          transcriptionServiceProvider
              .overrideWithValue(transcriber ?? FakeTranscription(present: false)),
        ],
        child: MaterialApp(
          theme: chromeScaledTheme(
            AppTheme.light,
            family: null,
            scale: fontSizeFactor,
          ),
          home: Scaffold(
            body: PreferencesDialog(initialTab: tab),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Drag the Sync tab down to the storage group, which sits below the fold.
  Future<void> scrollToServerStorage(WidgetTester tester) async {
    await tester.dragUntilVisible(
      find.text('Server storage'),
      find.byType(SingleChildScrollView).last,
      const Offset(0, -100),
    );
    await tester.pumpAndSettle();
  }

  for (final factor in [1.0, 1.5]) {
    testWidgets('Appearance tab lays out at ${factor}x', (tester) async {
      await pumpDialog(tester, tab: 0, fontSizeFactor: factor);
      expect(find.text('Theme'), findsOneWidget);
      expect(find.text('Mode:'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Behavior tab lays out at ${factor}x', (tester) async {
      await pumpDialog(tester, tab: 1, fontSizeFactor: factor);
      expect(find.text('Editor'), findsOneWidget);
      expect(find.text('Insert tabs as spaces'), findsOneWidget);
      expect(find.text('Paste:'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Voice memos tab lays out at ${factor}x', (tester) async {
      final voice = FakeTranscription(present: false);
      await pumpDialog(tester,
          tab: 2, fontSizeFactor: factor, transcriber: voice);
      expect(find.text('Devices'), findsOneWidget);
      expect(find.text('Microphone:'), findsOneWidget);
      expect(find.text('Speaker:'), findsOneWidget);
      expect(find.text('Transcription'), findsOneWidget);
      expect(find.text('Model:'), findsOneWidget);
      expect(find.text('Language:'), findsOneWidget);
      expect(find.text('Check'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Test'), findsOneWidget);
      expect(find.text('Transcribe after recording'), findsOneWidget);
      // Nothing downloads by itself: there is a button for it.
      expect(find.text('Download'), findsOneWidget);
      expect(voice.downloads, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Sync tab lays out at ${factor}x', (tester) async {
      await pumpDialog(tester, tab: 3, fontSizeFactor: factor);
      // Identity is what every sync path needs; the server is the optional
      // extra on top of it, and says so.
      expect(find.text('Identity'), findsOneWidget);
      expect(find.text('User name:'), findsOneWidget);
      expect(find.text('Sync server (optional)'), findsOneWidget);
      expect(find.text('Server URL:'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Storage lives further down the tab; scrolling there is also what
      // catches an overflow in the rows it adds.
      await scrollToServerStorage(tester);
      expect(find.text('Server storage'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('MCP tab lays out at ${factor}x', (tester) async {
      await pumpDialog(tester, tab: 4, fontSizeFactor: factor);
      expect(find.text('Agent access'), findsOneWidget);
      expect(find.text('Port:'), findsOneWidget);
      // The token row carries two icon buttons inside a dense field, which is
      // the most plausible thing here to overflow at the largest UI scale.
      expect(tester.takeException(), isNull);
    });
  }

  // ---------- Phone widths ----------
  //
  // The dialog goes full-screen below 600dp, but full-screen only helps if the
  // content stops assuming a 520dp property sheet: a group box on a 360dp
  // phone is ~290dp wide, which is barely more than the label column plus a
  // control. These pump every tab at the narrowest phones and at the largest
  // UI scale on top, and fail on any overflow.
  //
  // Note the bar is stricter than a real device: `flutter test` renders with a
  // font whose every glyph is a full em, so captions here are wider than the
  // ones a phone actually draws.
  for (final width in [320.0, 360.0]) {
    for (final factor in [1.0, 1.5]) {
      testWidgets('Sync tab fits a ${width}dp screen at ${factor}x', (
        tester,
      ) async {
        await pumpDialog(
          tester,
          tab: 3,
          fontSizeFactor: factor,
          size: Size(width, 800),
        );

        // Stacked or not, the rows keep their captions, so the same finders
        // work at every width.
        expect(find.text('User name:'), findsOneWidget);
        expect(find.text('Server URL:'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await scrollToServerStorage(tester);
        expect(find.text('Server storage'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('every tab fits a ${width}dp screen at ${factor}x', (
        tester,
      ) async {
        for (final tab in [0, 1, 2, 4]) {
          await pumpDialog(
            tester,
            tab: tab,
            fontSizeFactor: factor,
            size: Size(width, 800),
          );
          // Drag well past the end so the rows below the fold lay out too.
          await tester.drag(
            find.byType(SingleChildScrollView).last,
            const Offset(0, -2000),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull,
              reason: 'tab $tab overflowed at ${width}dp / ${factor}x');
        }
      });
    }
  }

  // The rows that only exist mid-action — a download in flight, a model on
  // disk — are the ones a plain pump never reaches, and the download row is
  // where Cancel ran off the side of a phone.
  testWidgets('a download in flight keeps Cancel on a 360dp screen', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'voice_memo_model': 'base'});
    final transcriber = FakeTranscription(present: false);

    await pumpDialog(
      tester,
      tab: 2,
      size: const Size(360, 800),
      transcriber: transcriber,
    );

    await tester.dragUntilVisible(
      find.widgetWithText(FilledButton, 'Download'),
      find.byType(SingleChildScrollView).last,
      const Offset(0, -100),
    );
    await tester.pumpAndSettle();

    // The fake reports progress and then hangs, which is exactly the state the
    // row has to render.
    await tester.tap(find.widgetWithText(FilledButton, 'Download'));
    await tester.pumpAndSettle();

    final cancel = find.widgetWithText(OutlinedButton, 'Cancel');
    expect(cancel, findsOneWidget);
    expect(tester.takeException(), isNull);
    // The complaint was not that it overflowed a Row — it was that the button
    // was off the screen, so check the screen.
    expect(tester.getRect(cancel).right, lessThanOrEqualTo(360.0));

    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(transcriber.downloadCancelled, isTrue);
  });

  testWidgets('a model already on disk offers Remove on a 360dp screen', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'voice_memo_model': 'base'});

    await pumpDialog(
      tester,
      tab: 2,
      size: const Size(360, 800),
      transcriber: FakeTranscription(present: true),
    );

    final remove = find.widgetWithText(OutlinedButton, 'Remove');
    await tester.dragUntilVisible(
      remove,
      find.byType(SingleChildScrollView).last,
      const Offset(0, -100),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(tester.getRect(remove).right, lessThanOrEqualTo(360.0));
  });

  testWidgets('Server storage explains itself when there is no server', (
    tester,
  ) async {
    await pumpDialog(tester, tab: 3);
    await scrollToServerStorage(tester);

    // Nothing is stored remotely in a LAN-only setup, so the tab says so
    // rather than offering a command with nothing to talk to.
    expect(find.textContaining('Nothing is stored on a server'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Compact data on server'),
        findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Server storage offers compaction once a server is configured', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'sync_enabled': true,
      'sync_server_url': 'https://sync.example.com',
      'sync_username': 'alice',
      'sync_device_id': 'device-a',
      // The legacy plain-text key; the notifier migrates it into the keychain
      // on load, which the mocked channel accepts without storing anything.
      'sync_password': 'server-pw',
    });

    await pumpDialog(tester, tab: 3);
    await scrollToServerStorage(tester);

    // Usage costs a round trip, so it is read on demand, not on open.
    expect(find.text('Press Refresh to read the current usage.'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Compact data on server'),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Scrolling the Appearance tab reaches the last group', (
    tester,
  ) async {
    await pumpDialog(tester, tab: 0);
    // Three font groups now — editor, tree, interface — so the drag has to
    // carry further than it once did, and each group has its own Preview.
    await tester.drag(find.text('Preview:').first, const Offset(0, -700));
    await tester.pumpAndSettle();
    expect(find.text('Scale:'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // ---------- OK / Cancel ----------

  /// Opens the dialog from a host app so it lives on a real dialog route, and
  /// hands back the container the settings can be read from.
  Future<ProviderContainer> showDialogFrom(WidgetTester tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => const PreferencesDialog(),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return container;
  }

  /// Taps the Dark theme radio, which applies immediately.
  Future<void> selectDarkTheme(WidgetTester tester) async {
    await tester.tap(find.byType(Radio<ThemeMode>).at(2));
    await tester.pumpAndSettle();
  }

  testWidgets('OK keeps the live-applied edit', (tester) async {
    final container = await showDialogFrom(tester);
    expect(container.read(settingsProvider).themeMode, ThemeMode.system);

    await selectDarkTheme(tester);
    expect(container.read(settingsProvider).themeMode, ThemeMode.dark);

    await tester.tap(find.widgetWithText(FilledButton, 'OK'));
    await tester.pumpAndSettle();

    expect(find.byType(PreferencesDialog), findsNothing);
    expect(container.read(settingsProvider).themeMode, ThemeMode.dark);
    expect(
      (await SharedPreferences.getInstance()).getInt(SettingsKeys.themeMode),
      ThemeMode.dark.index,
    );
  });

  /// The editor-font size spin box: the first field showing the default size.
  Finder editorSizeField() => find.widgetWithText(TextField, '14').first;

  testWidgets('typed size then OK is kept', (tester) async {
    final container = await showDialogFrom(tester);
    expect(container.read(settingsProvider).fontSize, 14);

    // Typed, never confirmed with Enter — the field still has focus when OK
    // is pressed, which is how most people leave a spin box.
    await tester.enterText(editorSizeField(), '18');
    await tester.pump();

    await tester.tap(find.widgetWithText(FilledButton, 'OK'));
    await tester.pumpAndSettle();

    expect(find.byType(PreferencesDialog), findsNothing);
    expect(container.read(settingsProvider).fontSize, 18);
  });

  testWidgets('a typed size commits when the field loses focus',
      (tester) async {
    final container = await showDialogFrom(tester);

    await tester.enterText(editorSizeField(), '20');
    await tester.pump();
    expect(container.read(settingsProvider).fontSize, 14,
        reason: 'typing alone does not apply; blur or OK does');

    // Click into the tree-font size field, which takes focus away. It sits
    // below the theme groups, so scroll it into view first.
    final treeSize = find.widgetWithText(TextField, '14').last;
    await tester.ensureVisible(treeSize);
    await tester.pumpAndSettle();
    await tester.tap(treeSize);
    await tester.pumpAndSettle();

    expect(container.read(settingsProvider).fontSize, 20);
  });

  testWidgets('a typed custom family then OK is kept', (tester) async {
    final container = await showDialogFrom(tester);

    // Switch the editor family to Custom…, which reveals the name field.
    await tester.tap(find.byType(DropdownButton<String?>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Custom…').last);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, 'e.g. Consolas').first,
      'Fira Code',
    );
    await tester.pump();
    expect(container.read(settingsProvider).fontFamily,
        AppSettings.kDefaultFontFamily,
        reason: 'nothing is committed until Enter, blur or OK');

    await tester.tap(find.widgetWithText(FilledButton, 'OK'));
    await tester.pumpAndSettle();

    expect(container.read(settingsProvider).fontFamily, 'Fira Code');
  });

  testWidgets('Cancel rolls the edit back, in memory and on disk',
      (tester) async {
    final container = await showDialogFrom(tester);

    await selectDarkTheme(tester);
    expect(container.read(settingsProvider).themeMode, ThemeMode.dark);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(find.byType(PreferencesDialog), findsNothing);
    expect(container.read(settingsProvider).themeMode, ThemeMode.system);
    expect(
      (await SharedPreferences.getInstance()).getInt(SettingsKeys.themeMode),
      ThemeMode.system.index,
    );
  });

  testWidgets('The paste mode applies live and rolls back on Cancel',
      (tester) async {
    final container = await showDialogFrom(tester);
    expect(container.read(settingsProvider).pasteFormatting,
        PasteFormatting.keep);

    await tester.tap(find.text('Behavior'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byType(ClassicDropdown<PasteFormatting>));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ClassicDropdown<PasteFormatting>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Plain text only').last);
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).pasteFormatting,
        PasteFormatting.plainText);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(container.read(settingsProvider).pasteFormatting,
        PasteFormatting.keep);
    expect(
      (await SharedPreferences.getInstance())
          .getString(SettingsKeys.editorPasteFormatting),
      PasteFormatting.keep.name,
    );
  });

  testWidgets('The pasted font applies live and rolls back on Cancel',
      (tester) async {
    final container = await showDialogFrom(tester);
    expect(container.read(settingsProvider).pasteFontFamily, isNull);

    await tester.tap(find.text('Behavior'));
    await tester.pumpAndSettle();

    final dropdown = find.byKey(const ValueKey('paste-font'));
    await tester.ensureVisible(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Noto Serif').last);
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).pasteFontFamily, 'Noto Serif');

    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(container.read(settingsProvider).pasteFontFamily, isNull);
    expect(
      (await SharedPreferences.getInstance())
          .getString(SettingsKeys.editorPasteFont),
      '',
    );
  });

  testWidgets('The table separator applies live and rolls back on Cancel',
      (tester) async {
    final container = await showDialogFrom(tester);
    expect(container.read(settingsProvider).tableSeparator,
        TableSeparator.colon);

    await tester.tap(find.text('Behavior'));
    await tester.pumpAndSettle();

    final dropdown = find.byType(ClassicDropdown<TableSeparator>);
    await tester.ensureVisible(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Vertical bar  ( | )').last);
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).tableSeparator,
        TableSeparator.pipe);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(container.read(settingsProvider).tableSeparator,
        TableSeparator.colon);
    expect(
      (await SharedPreferences.getInstance())
          .getString(SettingsKeys.editorTableSeparator),
      TableSeparator.colon.name,
    );
  });

  testWidgets('The interface language applies live and rolls back on Cancel',
      (tester) async {
    final container = await showDialogFrom(tester);
    expect(container.read(settingsProvider).appLanguage, '');

    final dropdown = find.byType(ClassicDropdown<String>).first;
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    // Every language is offered under its own name.
    expect(find.text('Русский').last, findsOneWidget);
    await tester.tap(find.text('Deutsch').last);
    await tester.pumpAndSettle();

    expect(container.read(settingsProvider).appLanguage, 'de');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(SettingsKeys.appLanguage), 'de');

    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(container.read(settingsProvider).appLanguage, '');
    expect(prefs.getString(SettingsKeys.appLanguage), '');
  });

  testWidgets('Esc cancels rather than keeping the edit', (tester) async {
    final container = await showDialogFrom(tester);

    await selectDarkTheme(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.byType(PreferencesDialog), findsNothing);
    expect(container.read(settingsProvider).themeMode, ThemeMode.system);
  });

  testWidgets('Cancel rolls back the MCP settings too', (tester) async {
    final container = await showDialogFrom(tester);
    expect(container.read(settingsProvider).mcpEnabled, isFalse);

    await tester.tap(find.text('MCP'));
    await tester.pumpAndSettle();
    // The label, not the ClassicCheckbox: that widget is a narrow tappable row
    // stacked above a wider hint, so its centre lands in the hint and misses.
    await tester.tap(find.text('Enable MCP server'));
    await tester.pumpAndSettle();

    final edited = container.read(settingsProvider);
    expect(edited.mcpEnabled, isTrue);
    // Enabling mints a token, so the common path is one click rather than a
    // toggle plus a button.
    expect(edited.mcpToken, isNotNull);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();

    // Both halves matter: a setting missing from restorePreferences rolls back
    // in memory via the snapshot but stays written to disk, and nothing else
    // fails loudly when it does.
    expect(container.read(settingsProvider).mcpEnabled, isFalse);
    expect(
      (await SharedPreferences.getInstance()).getBool(SettingsKeys.mcpEnabled),
      isFalse,
    );
  });

  testWidgets('Cancel also restores font settings', (tester) async {
    final container = await showDialogFrom(tester);
    final before = container.read(settingsProvider);

    // The first Bold and the first stepper are the editor font's; the tree
    // font below has its own.
    await tester.tap(find.widgetWithText(ClassicCheckbox, 'Bold').first);
    await tester.tap(find.byIcon(Icons.arrow_drop_up).first);
    await tester.pumpAndSettle();

    final edited = container.read(settingsProvider);
    expect(edited.fontBold, isTrue);
    expect(edited.fontSize, before.fontSize + 1);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();

    final after = container.read(settingsProvider);
    expect(after.fontBold, before.fontBold);
    expect(after.fontSize, before.fontSize);
  });

  /// Ticks the editor's Monospace-fonts-only box, which lives on Behavior.
  ///
  /// The label is tapped rather than the widget: this checkbox carries a hint
  /// under it, so its centre falls between the two and misses the row.
  Future<void> tickMonospaceOnly(WidgetTester tester) async {
    await tester.tap(find.text('Behavior'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Monospace fonts only'));
    await tester.pumpAndSettle();
  }

  testWidgets('Monospace fonts only leaves the content font alone',
      (tester) async {
    final container = await showDialogFrom(tester);
    final before = container.read(settingsProvider);

    await tickMonospaceOnly(tester);

    expect(container.read(settingsProvider).monospaceFontsOnly, isTrue);
    expect(container.read(settingsProvider).fontFamily, before.fontFamily,
        reason: 'the content font dresses the tree too, and the tree has no '
            'columns to line up');
  });

  testWidgets('Cancel rolls the editor font preference back', (tester) async {
    final container = await showDialogFrom(tester);
    final before = container.read(settingsProvider);

    await tickMonospaceOnly(tester);
    expect(container.read(settingsProvider).monospaceFontsOnly, isTrue);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();

    final after = container.read(settingsProvider);
    expect(after.monospaceFontsOnly, before.monospaceFontsOnly);
    expect(after.fontFamily, before.fontFamily);
  });

  testWidgets('Tables in a fixed-width font is off by default and Cancel '
      'rolls it back', (tester) async {
    final container = await showDialogFrom(tester);
    expect(container.read(settingsProvider).tableFixedWidth, isFalse);

    await tester.tap(find.text('Behavior'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Tables in a fixed-width font'));
    await tester.tap(find.text('Tables in a fixed-width font'));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).tableFixedWidth, isTrue);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).tableFixedWidth, isFalse);
    expect(
      (await SharedPreferences.getInstance())
          .getBool(SettingsKeys.editorTableFixedWidth),
      isFalse,
    );
  });

  testWidgets('Floating buttons are on by default and Cancel rolls them back',
      (tester) async {
    final container = await showDialogFrom(tester);
    expect(container.read(settingsProvider).editorFloatingActions, isTrue);

    await tester.tap(find.text('Behavior'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Floating buttons'));
    await tester.tap(find.text('Floating buttons'));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).editorFloatingActions, isFalse);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(container.read(settingsProvider).editorFloatingActions, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(SettingsKeys.editorFloatingActions), isTrue,
        reason: 'Cancel has to put the stored value back too');
  });

  testWidgets('Style and accent apply live and roll back on Cancel',
      (tester) async {
    final container = await showDialogFrom(tester);

    await tester.tap(find.byType(Radio<UiStyle>).at(1));
    await tester.pumpAndSettle();
    final red = find.byKey(const ValueKey('accent-red'));
    await tester.ensureVisible(red);
    await tester.tap(red);
    await tester.pumpAndSettle();

    var settings = container.read(settingsProvider);
    expect(settings.uiStyle, UiStyle.classic);
    expect(settings.accentColor, AccentColor.red);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(SettingsKeys.uiStyle), 'classic');
    expect(prefs.getString(SettingsKeys.accentColor), 'red');

    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();

    settings = container.read(settingsProvider);
    expect(settings.uiStyle, UiStyle.modern);
    expect(settings.accentColor, AccentColor.teal);
    expect(prefs.getString(SettingsKeys.uiStyle), 'modern');
    expect(prefs.getString(SettingsKeys.accentColor), 'teal');
  });

  testWidgets('The system title bar choice is stored and rolls back',
      (tester) async {
    final container = await showDialogFrom(tester);
    final box = find.widgetWithText(ClassicCheckbox, 'Use the system title bar');
    if (!offersSystemTitleBarChoice) {
      expect(box, findsNothing);
      return;
    }

    final caption = find.text('Use the system title bar');
    await tester.ensureVisible(caption);
    await tester.pumpAndSettle();
    await tester.tap(caption);
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).useSystemTitleBar, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(SettingsKeys.useSystemTitleBar), isTrue);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).useSystemTitleBar, isFalse);
    expect(prefs.getBool(SettingsKeys.useSystemTitleBar), isFalse);
  });
}
