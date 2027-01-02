/// On-device transcription of voice memos with TinyASR.
///
/// `tinyasr_native` does the recognizing; this keeps its files and its model in
/// the terms the rest of the app uses. Two things about the engine shape it:
///
/// * **A model knows a few languages, not all of them.** What has to be on
///   disk therefore depends on the language, and everything here takes one.
/// * **It never guesses the language.** "Detect automatically" is a second,
///   small model that names the language first. It chooses among the languages
///   whose models are downloaded — there is nothing to transcribe the others
///   with — and [autoLanguages] says which ones a fresh download brings.
///
/// Nothing is fetched except by [download], which runs only when the user
/// presses the button in Preferences: an app that is otherwise offline must not
/// quietly pull tens of megabytes.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tinyasr_native/tinyasr_native.dart';
import 'package:voice_audio/voice_audio.dart' as va;

import 'model_download_client.dart';
import 'transcription.dart';

export 'transcription.dart';

/// The app's one way to a transcript, and to the models it takes.
class TinyAsrService {
  TinyAsrService({
    Future<Directory> Function()? directory,
    HttpClient Function()? httpClient,
    Uri Function(TinyAsrFile)? urlOf,
    List<String> Function()? autoLanguages,
  })  : _directory = directory ?? _defaultDirectory,
        _httpClient = httpClient ?? modelDownloadClient,
        _urlOf = urlOf,
        _autoLanguages = autoLanguages ?? (() => const ['en']);

  static Future<Directory> _defaultDirectory() async => Directory(
      '${(await getApplicationSupportDirectory()).path}/tinyasr');

  /// Recordings shorter than this take about a second, and a percentage would
  /// only flicker.
  static const int kGranularSeconds = 60;

  /// How often a caller's `isCancelled` is asked while the engine works.
  static const Duration kCancelPoll = Duration(milliseconds: 100);

  final Future<Directory> Function() _directory;
  final HttpClient Function() _httpClient;
  final Uri Function(TinyAsrFile)? _urlOf;

  /// The languages "Detect automatically" is downloaded for.
  final List<String> Function() _autoLanguages;

  TinyAsrStore? _store;
  _TinyAsrDownload? _download;

  /// One transcription at a time: each uses several cores, and only one model
  /// is kept in memory.
  Future<void> _transcriptions = Future.value();

  TinyAsrModel? _model;
  String? _modelName;

  /// Moved on by [release], so that a model still being loaded at that moment
  /// is not kept afterwards.
  int _generation = 0;

  Future<TinyAsrStore> _files() async => _store ??= TinyAsrStore(
        await _directory(),
        httpClient: _httpClient,
        urlOf: _urlOf,
      );

  /// What transcribing [language] needs on disk.
  List<TinyAsrFile> filesFor(String language) {
    final languages = language == 'auto' ? _autoLanguages() : [language];
    final speech = {
      for (final code in languages) ?TinyAsrCatalog.forLanguage(code),
    };
    return [
      TinyAsrCatalog.vad,
      if (language == 'auto') TinyAsrCatalog.languageId,
      if (speech.isEmpty) TinyAsrCatalog.forLanguage('en')! else ...speech,
    ];
  }

  int downloadBytes(String language) => filesFor(language)
      .fold(0, (total, file) => total + file.downloadBytes);

  Future<bool> isPresent(String language) async =>
      (await _missing(language)).isEmpty;

  /// Less than [isPresent] asks of `auto`: one that lost a language to a change
  /// of the interface's still works with those it has.
  Future<bool> _canTranscribe(String language) async {
    if (language != 'auto') return isPresent(language);
    final store = await _files();
    return await store.isInstalled(TinyAsrCatalog.vad) &&
        await store.isInstalled(TinyAsrCatalog.languageId) &&
        (await installedLanguages()).isNotEmpty;
  }

  Future<List<TinyAsrFile>> _missing(String language) async {
    final store = await _files();
    return [
      for (final file in filesFor(language))
        if (!await store.isInstalled(file)) file,
    ];
  }

  bool get isDownloading => _download != null;

  /// Fetches what [language] still needs, one file after another, reporting
  /// them as one. Files already here are not fetched again, and not counted.
  ///
  /// A second call for the same language joins the download in flight; for
  /// another one it is a [StateError]. Throws [DownloadCancelled] after
  /// [cancelDownload].
  Future<void> download(
    String language, {
    void Function(ModelDownloadProgress)? onProgress,
  }) {
    final running = _download;
    if (running != null) {
      if (running.language != language) {
        throw StateError('another TinyASR model is still downloading');
      }
      running.listen(onProgress);
      return running.done;
    }
    final run = _TinyAsrDownload(language)..listen(onProgress);
    _download = run;
    return run.done = _fetch(run).whenComplete(() {
      if (identical(_download, run)) _download = null;
    });
  }

  Future<void> _fetch(_TinyAsrDownload run) async {
    try {
      final store = await _files();
      final files = await _missing(run.language);
      final total = files.fold(0, (sum, file) => sum + file.downloadBytes);
      var before = 0;
      for (final file in files) {
        await store.download(
          file,
          onProgress: (received, _) =>
              run.report(ModelDownloadProgress(before + received, total)),
          cancelToken: run.token,
        );
        before += file.downloadBytes;
      }
    } on TinyAsrCancelled {
      throw const DownloadCancelled();
    }
  }

  void cancelDownload() => _download?.token.cancel();

  /// Deletes the model of [language]; for `auto`, every TinyASR model.
  ///
  /// A model may serve other languages too, which lose it as well. The small
  /// shared files go with the last model.
  Future<void> delete(String language) async {
    release();
    final store = await _files();
    final speech = language == 'auto'
        ? TinyAsrCatalog.speech
        : [?TinyAsrCatalog.forLanguage(language)];
    for (final file in speech) {
      await store.delete(file);
    }
    for (final file in TinyAsrCatalog.speech) {
      if (await store.isInstalled(file)) return;
    }
    await store.delete(TinyAsrCatalog.vad);
    await store.delete(TinyAsrCatalog.languageId);
  }

  /// Transcribes a stored `.opus` memo.
  ///
  /// Memos are stored first and transcribed from the stored bytes, so this
  /// never runs while the microphone is open, and can be asked for again at
  /// any time. Null and the exception are [transcribePcm]'s; bytes that are not
  /// a memo are null as well.
  Future<String?> transcribeMemo(
    Uint8List oggBytes, {
    required String language,
    void Function(TranscriptionProgress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final memo = va.VoiceMemo.tryParseOgg(oggBytes);
    if (memo == null) return null;
    return transcribePcm(
      await memo.decodeToPcm(sampleRate: kTinyAsrSampleRate),
      language: language,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
  }

  /// Transcribes PCM16, mono, 16 kHz. Null when there was no speech, or no
  /// model for [language].
  ///
  /// Queued behind a transcription already running. [isCancelled] is asked
  /// before the work starts and all through it; once it answers true this
  /// throws [TranscriptionCancelled], at the latest when the engine has
  /// finished the piece it is on (20 seconds of audio).
  Future<String?> transcribePcm(
    Int16List pcm, {
    required String language,
    void Function(TranscriptionProgress)? onProgress,
    bool Function()? isCancelled,
  }) {
    final result = _transcriptions.then(
        (_) => _transcribeNow(pcm, language, onProgress, isCancelled));
    _transcriptions = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<String?> _transcribeNow(
    Int16List pcm,
    String language,
    void Function(TranscriptionProgress)? onProgress,
    bool Function()? isCancelled,
  ) async {
    void check() {
      if (isCancelled?.call() ?? false) throw const TranscriptionCancelled();
    }

    check();
    if (pcm.isEmpty || !await _canTranscribe(language)) return null;

    final granular = pcm.length >= kGranularSeconds * kTinyAsrSampleRate;
    void report(double fraction, String text) =>
        onProgress?.call(TranscriptionProgress(
          block: granular ? (fraction * 100).round() : 0,
          total: granular ? 100 : 1,
          text: text,
        ));
    report(0, '');

    final spoken = language == 'auto' ? await detectLanguage(pcm) : language;
    check();
    if (spoken == null) return null;

    final token = TinyAsrCancelToken();
    final poll = isCancelled == null
        ? null
        : Timer.periodic(kCancelPoll, (_) {
            if (isCancelled()) token.cancel();
          });
    try {
      final text = await recognize(
        pcm,
        language: spoken,
        onProgress: report,
        cancelToken: token,
      );
      check();
      return text.isEmpty ? null : text;
    } on TinyAsrCancelled {
      throw const TranscriptionCancelled();
    } finally {
      poll?.cancel();
    }
  }

  /// Which of the languages with a downloaded model is spoken in [pcm]; null
  /// when nothing is.
  @visibleForTesting
  Future<String?> detectLanguage(Int16List pcm) async {
    final candidates = await installedLanguages();
    final store = await _files();
    final detector = await TinyAsrLanguageDetector.load(
      modelPath: store.fileFor(TinyAsrCatalog.languageId).path,
      vadPath: store.fileFor(TinyAsrCatalog.vad).path,
    );
    try {
      return (await detector.detect(pcm, candidates: candidates))?.language;
    } finally {
      detector.dispose();
    }
  }

  /// Those of [kTranscriptionLanguages] that could be transcribed now.
  @visibleForTesting
  Future<List<String>> installedLanguages() async {
    final store = await _files();
    return [
      for (final code in kTranscriptionLanguages.keys)
        if (TinyAsrCatalog.forLanguage(code) case final file?)
          if (await store.isInstalled(file)) code,
    ];
  }

  /// The one step that needs the engine and a model.
  @visibleForTesting
  Future<String> recognize(
    Int16List pcm, {
    required String language,
    required void Function(double fraction, String text) onProgress,
    required TinyAsrCancelToken cancelToken,
  }) async {
    final generation = _generation;
    final file = TinyAsrCatalog.forLanguage(language)!;
    var model = _modelName == file.name ? _model : null;
    if (model == null) {
      release(moveOn: false);
      final store = await _files();
      model = await TinyAsrModel.load(
        modelPath: store.fileFor(file).path,
        vadPath: store.fileFor(TinyAsrCatalog.vad).path,
      );
      if (generation == _generation) {
        _model = model;
        _modelName = file.name;
      }
    }

    final words = <TinyAsrWord>[];
    try {
      final result = await model.transcribe(
        pcm,
        // Chinese is `zh-Hans` and `zh-Hant` to the engine; the first is what
        // a plain `zh` means here.
        language: model.languages.contains(language)
            ? language
            : model.languages
                .firstWhere((code) => code.startsWith('$language-')),
        onProgress: (progress) {
          words.addAll(progress.words);
          onProgress(progress.fraction, words.text);
        },
        cancelToken: cancelToken,
      );
      return result.text;
    } finally {
      // Released while it was loading: nobody else will let go of it.
      if (!identical(model, _model)) model.dispose();
    }
  }

  /// Lets go of the model in memory; a transcription under way still ends.
  void release({bool moveOn = true}) {
    if (moveOn) _generation++;
    _model?.dispose();
    _model = null;
    _modelName = null;
  }
}

/// The download in flight, and everyone waiting for it.
class _TinyAsrDownload {
  _TinyAsrDownload(this.language);

  final String language;
  final TinyAsrCancelToken token = TinyAsrCancelToken();
  late final Future<void> done;
  final _listeners = <void Function(ModelDownloadProgress)>[];
  ModelDownloadProgress? _last;

  void listen(void Function(ModelDownloadProgress)? onProgress) {
    if (onProgress == null) return;
    _listeners.add(onProgress);
    if (_last case final last?) onProgress(last);
  }

  void report(ModelDownloadProgress progress) {
    _last = progress;
    for (final listener in List.of(_listeners)) {
      listener(progress);
    }
  }
}
