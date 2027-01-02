import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noo/data/services/audio/model_download_client.dart';
import 'package:noo/data/services/audio/tiny_asr_service.dart';
import 'package:tinyasr_native/tinyasr_native.dart';

/// Models to run the engine itself with: a directory holding `en-ru-uk`,
/// `ja`, the VAD and the language detector as `TinyAsrStore` names them, and
/// `en.wav`, `ru.wav`, `ja.wav`. Those tests are skipped without it.
final String? _models = Platform.environment['NOO_TINYASR_MODELS'];

/// The service without the engine: files are small, recognizing is scripted.
class _Scripted extends TinyAsrService {
  _Scripted(Directory dir, {super.urlOf, this.files})
      : super(directory: () async => dir, autoLanguages: () => ['de', 'en']);

  final List<TinyAsrFile> Function(String language)? files;

  @override
  List<TinyAsrFile> filesFor(String language) =>
      files?.call(language) ?? super.filesFor(language);

  final log = <String>[];
  String? spoken = 'de';
  Future<String> Function(
          void Function(double, String) progress, TinyAsrCancelToken token)?
      script;

  @override
  Future<String?> detectLanguage(Int16List pcm) async => spoken;

  @override
  Future<String> recognize(
    Int16List pcm, {
    required String language,
    required void Function(double fraction, String text) onProgress,
    required TinyAsrCancelToken cancelToken,
  }) async {
    log.add('start $language');
    final text = await script?.call(onProgress, cancelToken) ?? 'text';
    log.add('end $language');
    return text;
  }
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('noo_tinyasr_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  Int16List audio(int seconds) => Int16List(seconds * kTinyAsrSampleRate);
  void install(List<TinyAsrFile> files) {
    for (final file in files) {
      TinyAsrStore(dir).fileFor(file).writeAsBytesSync([1]);
    }
  }

  List<String> names(List<TinyAsrFile> files) =>
      [for (final file in files) file.name];

  group('what a language needs', () {
    test('its own model and the voice detector', () {
      final service = _Scripted(dir);
      expect(names(service.filesFor('de')), ['silero_vad.onnx', 'fr-de.tzf']);
      expect(names(service.filesFor('zh')), ['silero_vad.onnx', 'zh.tzf']);
    });

    test('every language on offer has a model', () {
      for (final code in kTranscriptionLanguages.keys) {
        if (code == 'auto') continue;
        expect(TinyAsrCatalog.forLanguage(code), isNotNull, reason: code);
      }
    });

    test('detecting: the detector, the interface language and English', () {
      expect(names(_Scripted(dir).filesFor('auto')), [
        'silero_vad.onnx',
        'tinylid.bin',
        'fr-de.tzf',
        'en-ru-uk.tzf',
      ]);
    });

    test('present once all of it is there', () async {
      final service = _Scripted(dir);
      expect(await service.isPresent('en'), isFalse);
      install([TinyAsrCatalog.forLanguage('en')!]);
      expect(await service.isPresent('en'), isFalse);
      install([TinyAsrCatalog.vad]);
      expect(await service.isPresent('en'), isTrue);
      expect(await service.isPresent('ru'), isTrue, reason: 'the same model');
      expect(await service.isPresent('de'), isFalse);
      expect(await service.isPresent('auto'), isFalse);
    });

    test('the shared files are deleted with the last model', () async {
      final service = _Scripted(dir);
      install([...service.filesFor('auto')]);
      await service.delete('de');
      expect(await service.isPresent('en'), isTrue);
      await service.delete('en');
      expect(dir.listSync(), isEmpty);
    });
  });

  group('downloading', () {
    late HttpServer server;
    late Map<String, List<int>> served;
    Completer<void>? hold;

    TinyAsrFile fake(String name, int size) {
      final packed = gzip.encode(List.generate(size, (i) => i * 7919 % 251));
      served['/$name'] = packed;
      return TinyAsrFile(
        kind: TinyAsrFileKind.speech,
        name: name,
        downloadBytes: packed.length,
        sha256: sha256.convert(packed).toString(),
        languages: const [],
      );
    }

    setUp(() async {
      HttpOverrides.global = null;
      served = {};
      hold = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final body = served[request.uri.path]!;
        request.response
          ..bufferOutput = false
          ..contentLength = body.length;
        try {
          request.response.add(body.sublist(0, 10));
          await request.response.flush();
          await hold?.future;
          request.response.add(body.sublist(10));
          await request.response.close();
        } on Object {
          // The client went away: a cancelled download.
        }
      });
    });
    tearDown(() => server.close(force: true));

    _Scripted service(List<TinyAsrFile> files) => _Scripted(
          dir,
          files: (_) => files,
          urlOf: (file) =>
              Uri.parse('http://127.0.0.1:${server.port}/${file.name}'),
        );

    test('several files count as one download', () async {
      final a = fake('a.bin', 5000), b = fake('b.bin', 9000);
      final asr = service([a, b]);
      final seen = <ModelDownloadProgress>[];
      await asr.download('de', onProgress: seen.add);

      final total = a.downloadBytes + b.downloadBytes;
      expect(seen.map((p) => p.total).toSet(), {total});
      expect(seen.last.received, total);
      for (var i = 1; i < seen.length; i++) {
        expect(seen[i].received, greaterThanOrEqualTo(seen[i - 1].received));
      }
      expect(await asr.isPresent('de'), isTrue);
      expect(asr.isDownloading, isFalse);
    });

    test('a file already here is not fetched or counted again', () async {
      final a = fake('a.bin', 5000), b = fake('b.bin', 9000);
      install([a]);
      served.remove('/a.bin');
      final seen = <ModelDownloadProgress>[];
      await service([a, b]).download('de', onProgress: seen.add);
      expect(seen.last.total, b.downloadBytes);
    });

    test('the same download is joined, another refused', () async {
      hold = Completer();
      final asr = service([fake('a.bin', 5000)]);
      final first = asr.download('de');
      final late = <ModelDownloadProgress>[];
      final second = asr.download('de', onProgress: late.add);
      expect(() => asr.download('en'), throwsStateError);

      hold!.complete();
      await Future.wait([first, second]);
      expect(late, isNotEmpty);
    });

    test('cancelled, it leaves nothing and can be started again', () async {
      hold = Completer();
      final asr = service([fake('a.bin', 5000)]);
      final reached = Completer<void>();
      final run = asr.download('de', onProgress: (p) {
        if (p.received > 0 && !reached.isCompleted) reached.complete();
      });
      final outcome = expectLater(run, throwsA(isA<DownloadCancelled>()));
      await reached.future;
      asr.cancelDownload();
      await outcome;
      expect(dir.listSync(), isEmpty);

      hold!.complete();
      await asr.download('de');
      expect(await asr.isPresent('de'), isTrue);
    });
  });

  group('transcribing', () {
    test('without a model there is no text', () async {
      final service = _Scripted(dir);
      expect(await service.transcribePcm(audio(1), language: 'de'), isNull);
      expect(service.log, isEmpty);
    });

    test('runs one at a time, and a failure does not hold up the next',
        () async {
      final service = _Scripted(dir);
      install([...service.filesFor('de'), ...service.filesFor('en')]);
      service.script = (_, _) async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        if (service.log.length == 1) throw const TinyAsrException('broken');
        return 'fine';
      };
      final first = service.transcribePcm(audio(1), language: 'de');
      final second = service.transcribePcm(audio(1), language: 'en');
      await expectLater(first, throwsA(isA<TinyAsrException>()));
      expect(await second, 'fine');
      expect(service.log, ['start de', 'start en', 'end en']);
    });

    test('a long memo reports a percentage, a short one does not', () async {
      final service = _Scripted(dir);
      install(service.filesFor('de'));
      service.script = (progress, _) async {
        progress(0.42, 'so far');
        return 'all of it';
      };
      Future<List<TranscriptionProgress>> ticks(int seconds) async {
        final seen = <TranscriptionProgress>[];
        await service.transcribePcm(audio(seconds),
            language: 'de', onProgress: seen.add);
        return seen;
      }

      final long = await ticks(TinyAsrService.kGranularSeconds);
      expect(long.last.isGranular, isTrue);
      expect(long.last.fraction, closeTo(0.42, 1e-9));
      expect(long.last.text, 'so far');
      expect((await ticks(3)).last.isGranular, isFalse);
    });

    test('silence is null, not an empty text', () async {
      final service = _Scripted(dir)..script = (_, _) async => '';
      install(service.filesFor('de'));
      expect(await service.transcribePcm(audio(1), language: 'de'), isNull);
    });

    test('a cancelled run stops the engine', () async {
      final service = _Scripted(dir);
      install(service.filesFor('de'));
      var cancelled = false;
      service.script = (_, token) async {
        final stopped = Completer<void>();
        token.onCancel(stopped.complete);
        cancelled = true;
        await stopped.future;
        throw const TinyAsrCancelled();
      };
      await expectLater(
        service.transcribePcm(audio(1),
            language: 'de', isCancelled: () => cancelled),
        throwsA(isA<TranscriptionCancelled>()),
      );
    });

    test('a run cancelled while it waited never starts', () async {
      final service = _Scripted(dir);
      install(service.filesFor('de'));
      await expectLater(
        service.transcribePcm(audio(1),
            language: 'de', isCancelled: () => true),
        throwsA(isA<TranscriptionCancelled>()),
      );
      expect(service.log, isEmpty);
    });

    test('a detected language is the one transcribed', () async {
      final service = _Scripted(dir);
      install(service.filesFor('auto'));
      expect(await service.installedLanguages(), ['en', 'de', 'fr', 'ru', 'uk']);
      expect(await service.transcribePcm(audio(1), language: 'auto'), 'text');
      expect(service.log.first, 'start de');

      service.spoken = null;
      expect(await service.transcribePcm(audio(1), language: 'auto'), isNull);
    });

    test('detection works with the languages there are', () async {
      // As after a change of the interface language: not everything `auto`
      // would download is here, but what is here can be used.
      final service = _Scripted(dir)..spoken = 'ja';
      install([
        TinyAsrCatalog.vad,
        TinyAsrCatalog.languageId,
        TinyAsrCatalog.forLanguage('ja')!,
      ]);
      expect(await service.isPresent('auto'), isFalse);
      expect(await service.transcribePcm(audio(1), language: 'auto'), 'text');
    });
  });

  test('a stored whisper choice reads as TinyASR, Off stays Off', () {
    expect(VoiceMemoModel.fromName(null), VoiceMemoModel.tinyAsr);
    for (final old in ['tiny', 'base', 'small']) {
      expect(VoiceMemoModel.fromName(old), VoiceMemoModel.tinyAsr);
    }
    expect(VoiceMemoModel.fromName('none'), VoiceMemoModel.none);
  });

  test('the bundled root certificate is one', () {
    SecurityContext(withTrustedRoots: false)
        .setTrustedCertificatesBytes(kAmazonRootCa1.codeUnits);
  });

  group('the engine', skip: _models == null ? 'NOO_TINYASR_MODELS' : false, () {
    Int16List clip(String name) => Int16List.sublistView(
        File('$_models/$name.wav').readAsBytesSync(), 44);

    test('transcribes, detects, and survives a release', () async {
      final service = TinyAsrService(
        directory: () async => Directory(_models!),
        autoLanguages: () => ['ja', 'en'],
      );
      addTearDown(service.release);
      for (final code in ['en', 'ru', 'ja']) {
        final named = await service.transcribePcm(clip(code), language: code);
        expect(named, isNotNull);
        expect(await service.transcribePcm(clip(code), language: 'auto'), named,
            reason: '$code: detected');
      }
      // Released while the model is still loading, and while it works.
      service.release();
      final run = service.transcribePcm(clip('en'), language: 'en');
      service.release();
      expect(await run, isNotEmpty);
      final again = service.transcribePcm(clip('en'), language: 'en');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      service.release();
      expect(await again, isNotEmpty);
      expect(
          await service.transcribePcm(audio(3), language: 'auto'), isNull);
    });
  });
}
