import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noo/data/database/database.dart';
import 'package:noo/presentation/providers/providers.dart';
import 'package:noo/presentation/providers/settings_provider.dart';
import 'package:noo/presentation/widgets/task_editor/editor_commands.dart';
import 'package:noo/presentation/widgets/task_editor/quill_editor_wrapper.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Format as table in the editor's own layout: the columns are measured
/// there, and the gap attribute is drawn there, so only the real editor can
/// say that the two agree — that after the command the columns start at the
/// same x on every row.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late NooDatabase db;
  late int taskId;

  setUp(() async {
    db = NooDatabase.memory();
    taskId = await db.createTask(worldId: 'task-world-id', title: 'Task');
  });

  tearDown(() async => db.close());

  Future<ProviderContainer> pumpEditor(
    WidgetTester tester,
    List<Map<String, Object?>> delta,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: const [FlutterQuillLocalizations.delegate],
          home: Scaffold(
            body: SizedBox(
              width: 700,
              height: 400,
              child: QuillEditorWrapper(
                contentKey: taskId,
                taskId: taskId,
                initialContent: jsonEncode(delta),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  QuillController controllerOf(WidgetTester tester) =>
      tester.widget<QuillEditor>(find.byType(QuillEditor)).controller;

  /// Selects the whole note and picks Format as table from the menu.
  Future<void> formatAsTable(WidgetTester tester) async {
    final box = tester.getRect(find.byType(QuillEditor));
    final at = Offset(box.left + 20, box.top + 10);
    var gesture = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await gesture.up();
    await tester.pumpAndSettle();

    final controller = controllerOf(tester);
    controller.updateSelection(
      TextSelection(
        baseOffset: 0,
        extentOffset: controller.document.length - 1,
      ),
      ChangeSource.local,
    );
    await tester.pumpAndSettle();

    gesture = await tester.startGesture(
      at,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Format as table (:)'));
    await tester.pumpAndSettle();
  }

  /// Where the caret stands at [offset], left edge.
  double caretX(WidgetTester tester, int offset) {
    final render = tester
        .state<QuillEditorState>(find.byType(QuillEditor))
        .editableTextKey
        .currentState!
        .renderEditor;
    return render.getLocalRectForCaret(TextPosition(offset: offset)).left;
  }

  Future<void> onDesktop(Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  testWidgets('the columns start at the same place on every row', (
    tester,
  ) async {
    await onDesktop(() async {
      await pumpEditor(tester, [
        {'insert': 'Name:Dmytro:x\n'},
        {
          'insert': 'Occupation',
          'attributes': {'bold': true},
        },
        {'insert': ':developer:y\nA:'},
        {
          'insert': 'big',
          'attributes': {'size': '24'},
        },
        {'insert': ':z\n'},
      ]);

      await formatAsTable(tester);

      final controller = controllerOf(tester);
      final text = controller.document.toPlainText();
      expect(text, 'Name: Dmytro: x\nOccupation: developer: y\nA: big: z\n');

      final rows = text.trimRight().split('\n');
      final starts = <int>[0, rows[0].length + 1];
      starts.add(starts[1] + rows[1].length + 1);
      // The offset each column starts at: after the space after each colon.
      List<int> columns(int row) => [
        for (final match in ': '.allMatches(rows[row]))
          starts[row] + match.end,
      ];

      final first = [for (final c in columns(0)) caretX(tester, c)];
      for (final row in [1, 2]) {
        final xs = [for (final c in columns(row)) caretX(tester, c)];
        expect(xs[0], moreOrLessEquals(first[0], epsilon: 0.1));
        expect(xs[1], moreOrLessEquals(first[1], epsilon: 0.1));
      }
      expect(
        caretX(tester, columns(0)[0]) - caretX(tester, columns(0)[0] - 1),
        greaterThan(50),
        reason: 'the short row got there by a wider gap',
      );

      controller.undo();
      await tester.pumpAndSettle();
      expect(
        controller.document.toPlainText(),
        'Name:Dmytro:x\nOccupation:developer:y\nA:big:z\n',
        reason: 'one undo takes the whole table back',
      );
    });
  });

  testWidgets('the gaps are kept in the saved content', (tester) async {
    await onDesktop(() async {
      await pumpEditor(tester, [
        {'insert': 'Name:Dmytro\nOccupation:developer\n'},
      ]);

      await formatAsTable(tester);

      final ops = controllerOf(tester).document.toDelta().toJson();
      final gaps = [
        for (final op in ops)
          if ((op['attributes'] as Map?)?.containsKey(kTableGapKey) ?? false)
            op,
      ];
      expect(gaps, hasLength(1));
      expect(gaps.single['insert'], ' ');
    });
  });

  testWidgets('with the preference on, the fixed-width table is made', (
    tester,
  ) async {
    await onDesktop(() async {
      final container = await pumpEditor(tester, [
        {'insert': 'Name:Dmytro\nOccupation:developer\n'},
      ]);
      await tester.runAsync(
        () => container
            .read(settingsProvider.notifier)
            .setTableFixedWidth(true),
      );
      await tester.pumpAndSettle();

      await formatAsTable(tester);

      expect(
        controllerOf(tester).document.toPlainText(),
        'Name:       Dmytro\nOccupation: developer\n',
      );
    });
  });
}
