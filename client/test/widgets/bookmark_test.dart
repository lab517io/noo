import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noo/data/database/database.dart';
import 'package:noo/presentation/providers/bookmark_provider.dart';
import 'package:noo/presentation/providers/providers.dart';
import 'package:noo/presentation/screens/main_screen.dart';
import 'package:noo/presentation/screens/task_editor_screen.dart';
import 'package:noo/presentation/widgets/task_tree/task_tree_panel.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The bookmark: set and removed from the tree's context menu, kept per
/// database, and reached from a toolbar button that exists only while there
/// is a bookmark.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late NooDatabase db;
  late int alphaId;
  late int betaId;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = NooDatabase.memory();
    alphaId = await db.createTask(worldId: 'w-alpha', title: 'Alpha', orderId: 0);
    betaId = await db.createTask(worldId: 'w-beta', title: 'Beta', orderId: 1);
  });
  tearDown(() async => db.close());

  group('bookmarkProvider', () {
    Future<ProviderContainer> containerWithLoadedState() async {
      final c = ProviderContainer(overrides: [databaseProvider.overrideWithValue(db)]);
      c.read(bookmarkProvider);
      // Let the stored bookmark load.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      return c;
    }

    test('is stored by worldId and survives a restart', () async {
      final first = await containerWithLoadedState();
      expect(first.read(bookmarkProvider), isNull);
      await first.read(bookmarkProvider.notifier).set(betaId);
      expect(first.read(bookmarkProvider), betaId);
      expect(await db.getProperty(BookmarkNotifier.propertyKey), 'w-beta');
      first.dispose();

      final second = await containerWithLoadedState();
      expect(second.read(bookmarkProvider), betaId);

      await second.read(bookmarkProvider.notifier).toggle(betaId);
      expect(second.read(bookmarkProvider), isNull);
      second.dispose();

      final third = await containerWithLoadedState();
      expect(third.read(bookmarkProvider), isNull);
      third.dispose();
    });

    test('toggling another note moves the bookmark', () async {
      final c = await containerWithLoadedState();
      await c.read(bookmarkProvider.notifier).set(alphaId);
      await c.read(bookmarkProvider.notifier).toggle(betaId);
      expect(c.read(bookmarkProvider), betaId);
      c.dispose();
    });

    test('a deleted note leaves no bookmark', () async {
      final c = await containerWithLoadedState();
      await c.read(bookmarkProvider.notifier).set(betaId);
      await db.deleteTask(betaId);
      expect(await c.read(bookmarkProvider.notifier).resolve(), isNull);
      expect(c.read(bookmarkProvider), isNull);
      c.dispose();

      // Nor after a restart.
      await db.setProperty(BookmarkNotifier.propertyKey, 'w-beta');
      final again = await containerWithLoadedState();
      expect(again.read(bookmarkProvider), isNull);
      again.dispose();
    });
  });

  Future<ProviderContainer> pumpTree(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    container.read(selectedTaskIdProvider.notifier).value = alphaId;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        localizationsDelegates: [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          FlutterQuillLocalizations.delegate,
        ],
        supportedLocales: [Locale('en')],
        home: Scaffold(body: SizedBox(width: 300, child: TaskTreePanel())),
      ),
    ));
    await tester.pumpAndSettle();
    return container;
  }

  Future<void> rightClick(WidgetTester tester, String title) async {
    await tester.runAsync(() async {
      final gesture = await tester.startGesture(
        tester.getCenter(find.text(title)),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryButton,
      );
      await gesture.up();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
  }

  Future<void> tapMenu(WidgetTester tester, String label) async {
    await tester.runAsync(() async {
      await tester.tap(find.text(label));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
  }

  testWidgets('set from the tree menu, the button appears and goes to the note',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final container = await pumpTree(tester);
      expect(find.byIcon(Icons.bookmark), findsNothing,
          reason: 'no bookmark, no button');

      await rightClick(tester, 'Beta');
      expect(find.text('Set Bookmark'), findsOneWidget);
      await tapMenu(tester, 'Set Bookmark');
      expect(container.read(bookmarkProvider), betaId);
      expect(find.byTooltip('Go to bookmark: Beta'), findsOneWidget);

      expect(container.read(selectedTaskIdProvider), alphaId);
      await tester.runAsync(() async {
        await tester.tap(find.byIcon(Icons.bookmark));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(container.read(selectedTaskIdProvider), betaId);

      await rightClick(tester, 'Beta');
      expect(find.text('Remove Bookmark'), findsOneWidget);
      await tapMenu(tester, 'Remove Bookmark');
      expect(container.read(bookmarkProvider), isNull);
      expect(find.byIcon(Icons.bookmark), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('on a phone the button is in the app bar and opens the note',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        localizationsDelegates: [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          FlutterQuillLocalizations.delegate,
        ],
        supportedLocales: [Locale('en')],
        home: MainScreen(),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    final inAppBar = find.descendant(
        of: find.byType(AppBar), matching: find.byIcon(Icons.bookmark));
    expect(inAppBar, findsNothing);

    await tester.runAsync(() => container.read(bookmarkProvider.notifier).set(betaId));
    await tester.pump(const Duration(milliseconds: 300));
    expect(inAppBar, findsOneWidget);
    // Not twice: the tree toolbar leaves it to the app bar on a phone.
    expect(find.byIcon(Icons.bookmark), findsOneWidget);

    await tester.runAsync(() async {
      await tester.tap(inAppBar);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(container.read(selectedTaskIdProvider), betaId);
    expect(find.byType(TaskEditorScreen), findsOneWidget);
  });
}
