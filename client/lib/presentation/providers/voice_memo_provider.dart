import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database/database.dart';
import '../../data/services/audio/voice_memo_recorder.dart';
import '../../data/services/audio/tiny_asr_service.dart';
import '../../domain/entities/attachment.dart';
import 'audio_device_provider.dart';
import 'providers.dart';
import 'settings_provider.dart';
import '../../l10n/l10n.dart';

/// Where a voice memo recording is in its life.
enum VoiceMemoStatus {
  idle,

  /// Permission is being asked for, or the device is opening.
  starting,

  recording,

  /// Encoding the tail and storing the attachment.
  saving,

  /// Stored, and now being transcribed. The memo is already safe by this
  /// point - this step can fail, or be interrupted, without costing anything.
  transcribing,
}

/// State of the one recording the app allows at a time.
class VoiceMemoState {
  const VoiceMemoState({
    this.status = VoiceMemoStatus.idle,
    this.taskId,
    this.elapsed = Duration.zero,
    this.level = 0,
    this.error,
    this.reachedLimit = false,
    this.transcription,
  });

  final VoiceMemoStatus status;

  /// The task the memo will be attached to. A recording belongs to the task it
  /// was started from, not to whatever is selected when it stops.
  final int? taskId;

  final Duration elapsed;

  /// Input level in 0..1, for the meter.
  final double level;

  /// Last failure, shown in the bar until the next recording starts.
  final String? error;

  /// Set when recording stopped by itself at the length cap.
  final bool reachedLimit;

  /// How far the transcription has got, while [status] is
  /// [VoiceMemoStatus.transcribing]. Null before it starts and after it ends.
  final TranscriptionProgress? transcription;

  bool get isBusy => status != VoiceMemoStatus.idle;
  bool get isRecording => status == VoiceMemoStatus.recording;

  /// Whether the bar has anything to say while nothing is being recorded —
  /// a failure, or an explanation of why the last recording ended itself.
  bool get hasNotice => !isBusy && (error != null || reachedLimit);

  /// Whether a memo may be started for [taskId] right now.
  bool canStartFor(int taskId) => status == VoiceMemoStatus.idle;

  VoiceMemoState copyWith({
    VoiceMemoStatus? status,
    int? taskId,
    Duration? elapsed,
    double? level,
    String? error,
    bool? reachedLimit,
    TranscriptionProgress? transcription,
    bool clearError = false,
    bool clearTask = false,
  }) {
    return VoiceMemoState(
      status: status ?? this.status,
      taskId: clearTask ? null : (taskId ?? this.taskId),
      elapsed: elapsed ?? this.elapsed,
      level: level ?? this.level,
      error: clearError ? null : (error ?? this.error),
      reachedLimit: reachedLimit ?? this.reachedLimit,
      transcription: transcription ?? this.transcription,
    );
  }
}

/// The app's one [TinyAsrService]. Models, downloads and transcriptions all go
/// through it, which is what keeps them one at a time.
final transcriptionServiceProvider = Provider<TinyAsrService>((ref) {
  final service = TinyAsrService(
    // "Detect automatically" is downloaded for the user's own language, as
    // far as the interface tells it, and English.
    autoLanguages: () => [appL10n.localeName.split('_').first, 'en'],
  );
  // A locked workspace should not be holding a model in native memory.
  ref.onDispose(service.release);
  return service;
});

/// Whether the selected model has been downloaded, for the selected language.
/// Watched by the toolbar and by Preferences; invalidated after a download or a delete.
final voiceMemoModelReadyProvider = FutureProvider<bool>((ref) async {
  final model = ref.watch(settingsProvider.select((s) => s.voiceMemoModel));
  final language =
      ref.watch(settingsProvider.select((s) => s.voiceMemoLanguage));
  if (model.isNone) return false;
  return ref.watch(transcriptionServiceProvider).isPresent(language);
});

/// Builds the recorder. Overridden in tests to inject a fake engine.
typedef VoiceMemoRecorderFactory = VoiceMemoRecorder Function();

final voiceMemoRecorderFactoryProvider =
    Provider<VoiceMemoRecorderFactory>((ref) => VoiceMemoRecorder.new);

/// Drives voice memo recording.
///
/// The recording lives here rather than in the widget for two reasons: it has
/// to survive the attachments panel collapsing or the toolbar rebuilding, and
/// only one may run at a time — the microphone is a single device.
class VoiceMemoNotifier extends Notifier<VoiceMemoState> {
  VoiceMemoRecorder? _recorder;
  StreamSubscription<VoiceMemoProgress>? _progress;

  /// Which start the recorder belongs to. [start] spends its first moments
  /// awaiting a permission prompt and a device open with no recorder to
  /// cancel yet; a [cancel] in that window moves this on, and the start
  /// notices when it resumes and puts the device straight back.
  int _run = 0;

  /// Whether the recording now running is to be transcribed once stored.
  /// Set by [start]; the preference can still turn it off, never on.
  bool _transcribeThis = true;

  @override
  VoiceMemoState build() {
    ref.onDispose(() {
      _progress?.cancel();
      unawaited(_recorder?.dispose());
    });

    // A different database ends any recording — closed *or swapped*. The task
    // id the memo was started for belongs to the database it was started in;
    // storing it after an A→B switch would attach it to whatever row happens
    // to carry that id in B. Closing also hands back the speech model, so a
    // locked workspace is not holding a hundred megabytes in native memory.
    ref.listen<NooDatabase?>(databaseProvider, (previous, next) {
      if (identical(previous, next)) return;
      switch (state.status) {
        case VoiceMemoStatus.starting:
        case VoiceMemoStatus.recording:
        case VoiceMemoStatus.saving:
          unawaited(_discard(
            // Nothing is on screen to read a notice when the workspace has
            // closed; after a swap the bar is, and should say why it is empty.
            reason: next == null
                ? null
                : appL10n.voiceDiscardedDatabaseSwitched,
          ));
        case VoiceMemoStatus.transcribing:
          // The memo is already stored, in the database it belongs to. Only
          // the text is dropped, and it can be asked for again from there.
          cancelTranscription();
        case VoiceMemoStatus.idle:
          if (_recorder != null) unawaited(_discard());
      }
      if (next == null) {
        ref.read(transcriptionServiceProvider).release();
      }
    });

    return const VoiceMemoState();
  }

  /// Throw the recording away and, unless a new one has started meanwhile,
  /// leave [reason] in the bar.
  Future<void> _discard({String? reason}) async {
    await cancel();
    if (reason != null && state.status == VoiceMemoStatus.idle) {
      state = VoiceMemoState(error: reason);
    }
  }

  /// Start recording a memo for [taskId].
  ///
  /// Returns false when it could not start — no permission, no libopus, no
  /// microphone — with the reason in [VoiceMemoState.error].
  ///
  /// [transcribe] false skips transcription for this one memo whatever the
  /// preference says — the floating button's long-press. It can be asked for
  /// later from the attachment row like any other memo's.
  Future<bool> start(int taskId, {bool transcribe = true}) async {
    if (state.isBusy) return false;
    _transcribeThis = transcribe;

    final run = ++_run;
    state = VoiceMemoState(status: VoiceMemoStatus.starting, taskId: taskId);

    // An idle notifier should hold no recorder. If one is there regardless,
    // it is a microphone nobody will ever stop — never overwrite the field
    // and leak it; close it first. (Dispose cancels, so nothing is saved.)
    if (_recorder != null) {
      await _release();
      if (run != _run) return false;
    }

    final recorder = ref.read(voiceMemoRecorderFactoryProvider)();
    try {
      if (!await recorder.hasPermission()) {
        await recorder.dispose();
        if (run != _run) return false;
        return _fail(appL10n.voiceMicPermissionRefused);
      }
      // Resolved here, from the name in Preferences, rather than held as a
      // device: an index is only meaningful in the enumeration it came from,
      // and a headset unplugged since the choice was made resolves to null,
      // which is the platform default.
      await recorder.start(microphone: await selectedMicrophone(ref));
    } on Object catch (error) {
      await recorder.dispose();
      // A start the user has already cancelled has nothing to report.
      if (run != _run) return false;
      return _fail(appL10n.voiceStartFailed('$error'));
    }

    if (run != _run) {
      // Cancelled while the device was opening — the workspace closed, or the
      // user gave up on the permission prompt. Dispose cancels first, so the
      // microphone that has just opened is closed again here.
      await recorder.dispose();
      return false;
    }

    _recorder = recorder;
    _progress = recorder.progress.listen(
      (tick) {
        if (state.status != VoiceMemoStatus.recording) return;
        state = state.copyWith(elapsed: tick.elapsed, level: tick.level);
        if (recorder.reachedLimit && !state.reachedLimit) {
          state = state.copyWith(reachedLimit: true);
          unawaited(stop());
        }
      },
      onError: (Object error) {
        state = state.copyWith(error: appL10n.voiceRecordingFailed('$error'));
        unawaited(cancel());
      },
    );

    state = state.copyWith(status: VoiceMemoStatus.recording);
    return true;
  }

  /// Stop recording and store the memo as an attachment of the task it was
  /// started for. Returns null when nothing was captured or the store failed.
  ///
  /// The transcript rides along on [StoredVoiceMemo] rather than being written
  /// into the document here: inserting into a Quill document is the editor's
  /// business, and it has to check that the editor still shows the same task.
  Future<StoredVoiceMemo?> stop() async {
    final recorder = _recorder;
    final taskId = state.taskId;
    if (recorder == null || taskId == null) return null;
    if (state.status == VoiceMemoStatus.saving) return null;

    // Everything below an await is checked against this. The transcription
    // can take minutes, and [cancelTranscription] lets the user record the
    // next memo while it still runs: once the number has moved on, the state
    // belongs to that recording and this one must not write over it — not
    // the final "idle", and not a failure either.
    final run = _run;
    state = state.copyWith(status: VoiceMemoStatus.saving);

    VoiceMemo? memo;
    try {
      memo = await recorder.stop();
    } on Object catch (error) {
      await _release();
      if (run == _run) _fail(appL10n.voiceFinishFailed('$error'));
      return null;
    }
    await _release();
    // Cancelled during the encoder tail — the workspace was closed or
    // switched. The memo must not be stored into whatever is open now.
    if (run != _run) return null;

    // The cap notice outlives the recording: an auto-stop that simply cleared
    // the bar would leave the user wondering why their memo ended.
    final capped = state.reachedLimit;

    if (memo == null) {
      state = VoiceMemoState(reachedLimit: capped);
      return null;
    }

    final repo = ref.read(attachmentRepositoryProvider);
    if (repo == null) {
      _fail(appL10n.voiceNoDatabase);
      return null;
    }

    final Attachment attachment;
    try {
      attachment = await repo.createAttachment(
        taskId: taskId,
        filename: memo.filename,
        content: memo.bytes,
      );
    } on Object catch (error) {
      if (run == _run) _fail(appL10n.voiceSaveFailed('$error'));
      return null;
    }

    // The memo is safe from here on. Transcription runs against the stored
    // bytes rather than alongside the microphone, so it can take as long as it
    // takes, fail, be cancelled, or be skipped entirely without any of that
    // reaching the recording. It can also be asked for again later from the
    // attachment row.
    final transcript = await _transcribe(run, memo.bytes, capped: capped);

    if (run == _run) state = VoiceMemoState(reachedLimit: capped);
    return StoredVoiceMemo(
      attachment: attachment,
      taskId: taskId,
      transcript: transcript,
      duration: memo.duration,
    );
  }

  /// Transcribe a memo that is already stored, or return null.
  ///
  /// Null covers every "no text" case — transcription off, no model downloaded,
  /// a memo that was silence, a model that failed to load — and all of them are
  /// ordinary outcomes rather than errors to report.
  Future<String?> _transcribe(
    int run,
    Uint8List bytes, {
    required bool capped,
  }) async {
    final settings = ref.read(settingsProvider);
    if (!_transcribeThis ||
        !settings.voiceMemoTranscribe ||
        settings.voiceMemoModel.isNone) {
      return null;
    }

    state = state.copyWith(
        status: VoiceMemoStatus.transcribing, reachedLimit: capped);

    // The status alone is not enough to tell whether *this* run is still
    // wanted: once cancelled, the next memo can be recorded, stopped and be
    // transcribing itself — in that very state — while this one is still
    // polling. The run number is what tells the two apart.
    bool current() =>
        run == _run && state.status == VoiceMemoStatus.transcribing;

    try {
      return await ref.read(transcriptionServiceProvider).transcribeMemo(
            bytes,
            language: settings.voiceMemoLanguage,
            onProgress: (progress) {
              // Guarded: a workspace closed mid-transcription cancels the
              // recording, and a tick arriving after that must not put the
              // bar back into a state the memo has already left.
              if (!current()) return;
              state = state.copyWith(transcription: progress);
            },
            // Leaving the transcribing state *is* the cancellation — see
            // [cancelTranscription], and the database listener in [build],
            // which both do it by moving the status (and the run) on.
            isCancelled: () => !current(),
          );
    } on Object {
      return null;
    }
  }

  /// Stop transcribing, and keep the memo.
  ///
  /// Nothing is undone by this: the attachment was stored before transcription
  /// began, and it stays exactly where it is. What is dropped is the text —
  /// which can be asked for again from the attachment menu at any time, with a
  /// different model or a different language.
  ///
  /// The run itself notices at its next block boundary, because it polls this
  /// status; there is nothing to await here. The run number moves on so that
  /// the [stop] still awaiting that run writes nothing when it returns: the
  /// bar is free for the next memo, and that memo's state must survive the
  /// old one finishing underneath it.
  void cancelTranscription() {
    if (state.status != VoiceMemoStatus.transcribing) return;
    _run++;
    state = VoiceMemoState(reachedLimit: state.reachedLimit);
  }

  /// Throw the recording away.
  Future<void> cancel() async {
    // Moved on even with no recorder yet: that is exactly the case of a start
    // still opening the device, and the bump is what tells it to stop.
    _run++;
    final recorder = _recorder;
    if (recorder == null) {
      state = const VoiceMemoState();
      return;
    }
    await recorder.cancel();
    await _release();
    state = VoiceMemoState(error: state.error);
  }

  Future<void> _release() async {
    await _progress?.cancel();
    _progress = null;
    final recorder = _recorder;
    _recorder = null;
    await recorder?.dispose();
  }

  bool _fail(String message) {
    state = VoiceMemoState(error: message);
    return false;
  }
}

/// What [VoiceMemoNotifier.stop] produced: the stored attachment plus the
/// transcript, if there is one, and the task both belong to.
class StoredVoiceMemo {
  const StoredVoiceMemo({
    required this.attachment,
    required this.taskId,
    required this.duration,
    this.transcript,
  });

  final Attachment attachment;

  /// The task the recording was started from — not necessarily the one open
  /// now, which is why the editor has to check before inserting.
  final int taskId;

  final Duration duration;
  final String? transcript;

  bool get hasTranscript => transcript != null && transcript!.trim().isNotEmpty;
}

final voiceMemoProvider =
    NotifierProvider<VoiceMemoNotifier, VoiceMemoState>(VoiceMemoNotifier.new);
