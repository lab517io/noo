/// What transcribing a voice memo is described in: the choice in Preferences,
/// the languages, progress and cancellation.
library;

/// The choice offered in Preferences.
enum VoiceMemoModel {
  /// Transcription off. No model, no download, memos are stored as audio only.
  none('Off'),

  /// One model per group of languages, so what has to be downloaded depends
  /// on the language chosen — see `TinyAsrService.filesFor`.
  tinyAsr('TinyASR');

  const VoiceMemoModel(this.label);

  final String label;

  bool get isNone => this == none;

  /// A stored name. Anything but Off is [tinyAsr]: nothing stored, and the
  /// whisper models that versions up to 1.3.2 offered (`tiny`, `base`,
  /// `small`) — whoever chose one of those wants a transcript. Its own model
  /// is still only fetched when the user presses Download.
  static VoiceMemoModel fromName(String? name) =>
      name == none.name ? none : tinyAsr;
}

/// Progress of a model download.
class ModelDownloadProgress {
  const ModelDownloadProgress(this.received, this.total);

  final int received;

  /// Bytes the server promised, or null when it sent no Content-Length.
  final int? total;

  /// 0..1, or null when the total is unknown.
  double? get fraction =>
      (total == null || total == 0) ? null : (received / total!).clamp(0.0, 1.0);
}

/// How far through a transcription we are.
///
/// Real progress, not an estimate: the engine reports its own position, counted
/// here in hundredths — [block] of [total] — and [text] is what it has so far.
class TranscriptionProgress {
  const TranscriptionProgress({
    required this.block,
    required this.total,
    required this.text,
  });

  /// Parts finished.
  final int block;

  /// Parts in the whole recording.
  final int total;

  /// Everything decoded so far, so a caller can show the text building up
  /// rather than only a bar.
  final String text;

  double get fraction => total == 0 ? 0 : (block / total).clamp(0.0, 1.0);

  /// Whether a percentage is worth showing.
  ///
  /// A short recording has a [total] of one, so its "progress" is 0% and then
  /// done — a number that tells the user less than
  /// the plain word does. Callers show the bare "Transcribing…" for those.
  bool get isGranular => total > 1;
}

/// Raised when a download is stopped by `cancelDownload`.
class DownloadCancelled implements Exception {
  const DownloadCancelled();
  @override
  String toString() => 'DownloadCancelled';
}

/// Raised when a transcription is stopped by its caller.
///
/// Thrown rather than returned as null because the two mean different things
/// to the user: null is "there was no speech in this", and a caller that
/// treated a cancellation the same way would report an empty memo to someone
/// who simply changed their mind.
class TranscriptionCancelled implements Exception {
  const TranscriptionCancelled();
  @override
  String toString() => 'TranscriptionCancelled';
}

/// Languages offered in Preferences, each named in its own language — the
/// list is read by someone looking for the language they speak, whatever the
/// interface is set to. `auto`'s label is translated where it is shown.
///
/// `auto` is worth exposing because the engine can tell a language, but
/// naming the language is faster and more accurate when it is known.
const Map<String, String> kTranscriptionLanguages = <String, String>{
  'auto': 'Detect automatically',
  'en': 'English',
  'de': 'Deutsch',
  'es': 'Español',
  'fr': 'Français',
  'it': 'Italiano',
  'nl': 'Nederlands',
  'pl': 'Polski',
  'pt': 'Português',
  'ru': 'Русский',
  'uk': 'Українська',
  'tr': 'Türkçe',
  'zh': '中文',
  'ja': '日本語',
};

/// The transcription language a fresh install starts with: the interface's
/// language when it is among them, English otherwise.
String defaultTranscriptionLanguageFor(String? languageCode) =>
    languageCode != null &&
            languageCode != 'auto' &&
            kTranscriptionLanguages.containsKey(languageCode)
        ? languageCode
        : 'en';

/// [model] as a message names it. TinyASR's goes with the language, which is
/// half of what "not downloaded" is about there.
String describeVoiceMemoModel(VoiceMemoModel model, String language) =>
    model == VoiceMemoModel.tinyAsr && language != 'auto'
        ? '${model.label} (${kTranscriptionLanguages[language] ?? language})'
        : model.label;
