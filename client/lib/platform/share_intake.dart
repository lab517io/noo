import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What another app handed to Noo through the Android share sheet.
///
/// Received by MainActivity.kt (intent filters for SEND and SEND_MULTIPLE in
/// the manifest) and held there until Dart collects it with [ShareIntake.take]
/// — once a database is open, which may be after a password prompt. Items
/// carry only a description; their bytes are read on demand through
/// [ShareIntake.read], straight from the sending app's content provider into
/// memory, so nothing received is written to disk outside the encrypted
/// database.
@immutable
class SharedPayload {
  /// EXTRA_TEXT: the text, or the link, shared. Null when only files came.
  final String? text;

  /// EXTRA_SUBJECT: a title some apps send along (a page title, an email
  /// subject).
  final String? subject;

  final List<SharedItem> items;

  const SharedPayload({this.text, this.subject, this.items = const []});

  factory SharedPayload.fromMap(Map<Object?, Object?> map) {
    final rawItems = map['items'];
    return SharedPayload(
      text: _nonBlank(map['text']),
      subject: _nonBlank(map['subject']),
      items: [
        if (rawItems is List)
          for (final raw in rawItems)
            if (raw is Map && raw['uri'] is String)
              SharedItem.fromMap(raw.cast<Object?, Object?>()),
      ],
    );
  }

  bool get isEmpty => text == null && items.isEmpty;

  static String? _nonBlank(Object? value) =>
      value is String && value.trim().isNotEmpty ? value : null;
}

/// One file of a [SharedPayload].
@immutable
class SharedItem {
  /// The sending app's content URI; the handle [ShareIntake.read] takes.
  final String uri;

  /// File name, with an extension: the provider's display name, given one
  /// from [mimeType] when it had none — an image saved as `IMG_0412` would
  /// not be recognised as an image anywhere else in the app.
  final String name;

  final String? mimeType;

  /// Size in bytes when the provider reports it.
  final int? size;

  const SharedItem({
    required this.uri,
    required this.name,
    this.mimeType,
    this.size,
  });

  factory SharedItem.fromMap(Map<Object?, Object?> map) {
    final mime = map['mimeType'] as String?;
    final size = map['size'];
    return SharedItem(
      uri: map['uri'] as String,
      name: nameWithExtension(map['name'] as String?, mime),
      mimeType: mime,
      size: size is int ? size : null,
    );
  }

  /// Whether this goes into the note's text as an image rather than into its
  /// attachments: only the formats the editor draws on every platform. HEIC
  /// and the like stay files, which can still be opened.
  bool get isInlineImage {
    final type = mimeType?.toLowerCase();
    if (type != null && type.startsWith('image/')) {
      return _inlineImageTypes.containsKey(type);
    }
    return _inlineImageTypes.containsValue(_extensionOf(name));
  }

  static const Map<String, String> _inlineImageTypes = {
    'image/png': 'png',
    'image/jpeg': 'jpg',
    'image/gif': 'gif',
    'image/bmp': 'bmp',
    'image/webp': 'webp',
  };

  static const Map<String, String> _knownExtensions = {
    ..._inlineImageTypes,
    'image/heic': 'heic',
    'image/heif': 'heif',
    'image/svg+xml': 'svg',
    'text/plain': 'txt',
    'text/html': 'html',
    'text/csv': 'csv',
    'text/markdown': 'md',
    'application/pdf': 'pdf',
    'application/zip': 'zip',
    'application/json': 'json',
    'audio/mpeg': 'mp3',
    'audio/ogg': 'ogg',
    'audio/mp4': 'm4a',
    'audio/aac': 'aac',
    'audio/wav': 'wav',
    'audio/x-wav': 'wav',
    'video/mp4': 'mp4',
    'video/webm': 'webm',
    'video/3gpp': '3gp',
  };

  /// [name] as it should be stored: never empty, and carrying an extension
  /// when [mimeType] says what one would be.
  static String nameWithExtension(String? name, String? mimeType) {
    var base = (name ?? '').trim();
    if (base.isEmpty) base = 'shared';
    if (_extensionOf(base).isNotEmpty) return base;
    final ext = _knownExtensions[mimeType?.toLowerCase()];
    return ext == null ? base : '$base.$ext';
  }

  static String _extensionOf(String name) {
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return '';
    return name.substring(dot + 1).toLowerCase();
  }
}

/// The Dart end of the `io.lab517.noo/share` channel in MainActivity.kt.
/// Android only; everywhere else nothing ever arrives.
class ShareIntake {
  ShareIntake._();

  static const _channel = MethodChannel('io.lab517.noo/share');

  static bool get supported => !kIsWeb && Platform.isAndroid;

  static final _arrivals = StreamController<void>.broadcast();

  /// Fires when a share reaches the already running app; [take] collects it.
  /// A share that *starts* the app is not announced — there is no listener
  /// yet — and waits for the first [take].
  static Stream<void> get arrivals => _arrivals.stream;

  static bool _listening = false;

  /// Start listening for shares that reach the running app. Idempotent.
  static void init() {
    if (!supported || _listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'shareReceived') _arrivals.add(null);
    });
  }

  /// The share waiting to be handled, if any — handed over once.
  static Future<SharedPayload?> take() async {
    if (!supported) return null;
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
        'takePendingShare',
      );
      if (raw == null) return null;
      final payload = SharedPayload.fromMap(raw);
      return payload.isEmpty ? null : payload;
    } on MissingPluginException {
      return null;
    }
  }

  /// The bytes of [item]. Throws [PlatformException] when the sending app's
  /// provider will not give them up — it may have revoked access, or the file
  /// may be gone.
  static Future<Uint8List> read(SharedItem item) async {
    final bytes = await _channel.invokeMethod<Uint8List>('readItem', item.uri);
    if (bytes == null) {
      throw PlatformException(code: 'unreadable', message: item.name);
    }
    return bytes;
  }
}
