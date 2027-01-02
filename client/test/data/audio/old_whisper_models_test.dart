import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noo/data/services/audio/old_whisper_models.dart';

void main() {
  test('deletes the whisper models and nothing else', () async {
    final dir = Directory.systemTemp.createTempSync('noo_old_models');
    addTearDown(() => dir.deleteSync(recursive: true));
    for (final name in [
      'ggml-base.bin',
      'ggml-small.bin.part',
      'ggml-other.bin',
      'notes.noo',
    ]) {
      File('${dir.path}/$name').writeAsBytesSync([1]);
    }

    await deleteOldWhisperModels(directory: dir);

    expect(dir.listSync().map((f) => f.uri.pathSegments.last).toSet(),
        {'ggml-other.bin', 'notes.noo'});
    // Nothing left to delete is the ordinary case.
    await deleteOldWhisperModels(directory: dir);
  });
}
