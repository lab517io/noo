/// Clearing away the whisper models that versions up to 1.3.2 downloaded.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Deletes the whisper models left in the app's own directory.
///
/// Nothing reads them any more, they are up to 700 MB, and the Remove button
/// that used to delete them is gone. Only the exact names the app gave them.
///
/// Not on macOS: there they went into `~/Library` itself, where a file of such
/// a name may be another app's.
Future<void> deleteOldWhisperModels({Directory? directory}) async {
  if (directory == null && Platform.isMacOS) return;
  try {
    final dir = directory ?? await getApplicationSupportDirectory();
    for (final name in const ['tiny', 'base', 'small']) {
      for (final suffix in const ['', '.part']) {
        final file = File('${dir.path}/ggml-$name.bin$suffix');
        if (await file.exists()) {
          await file.delete();
          debugPrint('Deleted the old speech model ggml-$name.bin$suffix');
        }
      }
    }
  } on Object catch (error) {
    // Tried again at the next start.
    debugPrint('Old speech models were not deleted: $error');
  }
}
