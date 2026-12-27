import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:noo/data/database/database.dart';
import 'package:noo/data/services/sync_api_client.dart';
import 'package:noo/domain/entities/sync_config.dart';
import 'package:noo/presentation/providers/providers.dart';
import 'package:noo/presentation/widgets/dialogs/publish_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The Publish dialog, against a relay played by a MockClient.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late NooDatabase db;
  late List<http.Request> requests;
  late List<Map<String, dynamic>> published;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    db = NooDatabase.memory();
    requests = [];
    published = [];
  });
  tearDown(() => db.close());

  Map<String, dynamic> pubJson(String source, String title) => {
        'source': source,
        'slug': 'abcdefghijklmnopqrstuvwxyz',
        'title': title,
        'path': '/pub/abcdefghijklmnopqrstuvwxyz/',
        'updated_at': '2026-12-06T10:00:00Z',
        'bytes': 100,
        'assets': 0,
      };

  SyncApiClient relay() => SyncApiClient(
        config: const SyncConfig(
          enabled: true,
          serverUrl: 'https://relay.test',
          username: 'u',
          password: 'p',
          deviceId: 'd',
          deviceName: 'n',
        ),
        client: MockClient((request) async {
          requests.add(request);
          final path = request.url.path;
          if (path.startsWith('/api/v2/auth/login')) {
            return http.Response(jsonEncode({'access_token': 'a', 'refresh_token': 'r'}), 200);
          }
          if (path == '/api/v2/publications' && request.method == 'GET') {
            return http.Response(jsonEncode(published), 200);
          }
          if (path.startsWith('/api/v2/publications/') && request.method == 'PUT') {
            final source = Uri.decodeComponent(path.split('/').last);
            final body = pubJson(source, 'T');
            published = [body];
            return http.Response(jsonEncode(body), 200);
          }
          if (path.startsWith('/api/v2/publications/') && request.method == 'DELETE') {
            published = [];
            return http.Response('{"deleted":true}', 200);
          }
          return http.Response('{"detail":"Not Found"}', 404);
        }),
      );

  Future<void> open(WidgetTester tester, PublishTarget target, {SyncApiClient? client}) async {
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      syncApiClientProvider.overrideWithValue(client),
    ]);
    addTearDown(container.dispose);
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showPublishDialog(context, target),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('without a relay account it says what is needed', (tester) async {
    final id = await db.createTask(worldId: 'w1', title: 'Note');
    await open(tester, PublishNoteTarget(id));
    expect(find.textContaining('sync server account'), findsOneWidget);
  });

  testWidgets('publishes a note with a branch left out, then shows the link', (tester) async {
    final root = await db.createTask(worldId: 'w-root', title: 'Root',
        content: jsonEncode([{'insert': 'root text\n'}]));
    await db.createTask(parentId: root, worldId: 'w-a', title: 'Keep me', orderId: 1);
    await db.createTask(parentId: root, worldId: 'w-b', title: 'Leave me', orderId: 2);

    await open(tester, PublishNoteTarget(root), client: relay());

    expect(find.text('With sub-notes (2)'), findsOneWidget);
    expect(find.text('Keep me'), findsOneWidget);
    await tester.tap(find.text('Leave me'));
    await tester.pump();

    await tester.tap(find.widgetWithText(FilledButton, 'Publish'));
    await tester.pumpAndSettle();

    expect(find.text('Published'), findsOneWidget);
    expect(find.text('https://relay.test/pub/abcdefghijklmnopqrstuvwxyz/'), findsOneWidget);

    final put = requests.singleWhere((r) => r.method == 'PUT');
    expect(put.url.path, '/api/v2/publications/w-root');
    final body = utf8.decode(put.bodyBytes, allowMalformed: true);
    expect(body, contains('root text'));
    expect(body, contains('Keep me'));
    expect(body, isNot(contains('Leave me')));
  });

  testWidgets('an already published note offers Update and Unpublish', (tester) async {
    final id = await db.createTask(worldId: 'w-pub', title: 'Out there');
    published = [pubJson('w-pub', 'Out there')];

    await open(tester, PublishNoteTarget(id), client: relay());
    expect(find.widgetWithText(FilledButton, 'Update'), findsOneWidget);
    expect(find.textContaining('Already published'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Unpublish'));
    await tester.pumpAndSettle();
    // The confirmation.
    await tester.tap(find.widgetWithText(TextButton, 'Unpublish').last);
    await tester.pumpAndSettle();

    expect(requests.where((r) => r.method == 'DELETE'), hasLength(1));
    expect(find.text('Out there'), findsNothing, reason: 'dialog closed');
  });

  testWidgets('a selection is published under a fresh id', (tester) async {
    await open(
      tester,
      const PublishSelectionTarget(ops: [{'insert': 'just this'}], noteTitle: 'Big note'),
      client: relay(),
    );
    expect(find.text('From “Big note”'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Publish'));
    await tester.pumpAndSettle();

    final put = requests.singleWhere((r) => r.method == 'PUT');
    expect(put.url.path, startsWith('/api/v2/publications/sel-'));
    expect(utf8.decode(put.bodyBytes, allowMalformed: true), contains('just this'));
  });
}
