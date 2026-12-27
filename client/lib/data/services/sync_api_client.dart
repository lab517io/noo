import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http_parser/http_parser.dart' show MediaType;
import 'package:noo/domain/entities/sync_config.dart';
import '../../l10n/l10n.dart';
import 'timeout_http_client.dart';

/// One encrypted packet fetched from a remote node (relay or LAN peer),
/// identified by (originDeviceId, counter) — sync protocol v2.
class RemotePacket {
  final String originDeviceId;
  final int counter;
  final Uint8List payload;
  final String storedAt;

  const RemotePacket({
    required this.originDeviceId,
    required this.counter,
    required this.payload,
    required this.storedAt,
  });
}

/// Outcome of uploading one packet to the relay.
enum PacketUploadResult {
  stored,

  /// The relay already holds this (device, counter) slot — expected when the
  /// packet reached it via another path (e.g. carried by a LAN peer).
  alreadyHeld,
}

/// What a snapshot upload reclaimed on the relay
/// (docs/P2P_SYNC_COMPACTION.md §4.3). Zero when the upload carried no
/// coverage declaration, or when the relay had nothing covered left to drop.
class RelayPruneResult {
  final int packets;
  final int bytes;

  const RelayPruneResult({this.packets = 0, this.bytes = 0});

  factory RelayPruneResult.fromJson(Map<String, dynamic> json) =>
      RelayPruneResult(
        packets: json['pruned_packets'] as int? ?? 0,
        bytes: json['pruned_bytes'] as int? ?? 0,
      );
}

/// One origin device's share of the account's relay storage.
class RelayDeviceUsage {
  final String deviceId;

  /// The name the device registered under, or empty for a device that has
  /// never logged in to this relay (its packets arrived by gossip).
  final String deviceName;
  final int packets;
  final int bytes;
  final int firstCounter;
  final int lastCounter;

  /// How many of the stored packets are full-state snapshots.
  final int snapshots;

  const RelayDeviceUsage({
    required this.deviceId,
    required this.deviceName,
    required this.packets,
    required this.bytes,
    required this.firstCounter,
    required this.lastCounter,
    required this.snapshots,
  });

  factory RelayDeviceUsage.fromJson(Map<String, dynamic> json) =>
      RelayDeviceUsage(
        deviceId: json['device_id'] as String? ?? '',
        deviceName: json['device_name'] as String? ?? '',
        packets: json['packets'] as int? ?? 0,
        bytes: json['bytes'] as int? ?? 0,
        firstCounter: json['first_counter'] as int? ?? 0,
        lastCounter: json['last_counter'] as int? ?? 0,
        snapshots: json['snapshots'] as int? ?? 0,
      );
}

/// What this account occupies on the relay, largest device first.
class RelayUsage {
  final int packets;
  final int bytes;
  final List<RelayDeviceUsage> devices;

  /// Attachment blobs (docs/P2P_SYNC.md §3.5), account-wide — they belong to
  /// content, not to the device that happened to upload them. Zero from a
  /// relay that predates the blob store.
  final int blobs;
  final int blobBytes;

  /// The account's storage limit in bytes, packets and attachments together;
  /// 0 when it has none (or the relay predates quotas).
  final int quotaBytes;

  /// What the quota is measured against: packets plus attachment blobs. A
  /// relay that predates `used_bytes` gets it summed here.
  final int usedBytes;

  const RelayUsage({
    required this.packets,
    required this.bytes,
    required this.devices,
    this.blobs = 0,
    this.blobBytes = 0,
    this.quotaBytes = 0,
    int? usedBytes,
  }) : usedBytes = usedBytes ?? bytes + blobBytes;

  bool get hasQuota => quotaBytes > 0;

  /// Share of the quota in use, 0..1 and beyond when over; 0 without a quota.
  double get quotaFraction => hasQuota ? usedBytes / quotaBytes : 0;

  factory RelayUsage.fromJson(Map<String, dynamic> json) => RelayUsage(
        packets: json['packets'] as int? ?? 0,
        bytes: json['bytes'] as int? ?? 0,
        devices: ((json['devices'] as List?) ?? const [])
            .map((d) => RelayDeviceUsage.fromJson(d as Map<String, dynamic>))
            .toList(),
        blobs: json['blobs'] as int? ?? 0,
        blobBytes: json['blob_bytes'] as int? ?? 0,
        quotaBytes: json['quota_bytes'] as int? ?? 0,
        usedBytes: json['used_bytes'] as int?,
      );
}

/// What one blob read returned (docs/P2P_SYNC.md §3.5).
///
/// A blob is a single AES-256-GCM ciphertext, so a range can be *transferred*
/// but not decrypted on its own: the tag covers the whole thing. Slices are
/// therefore accumulated as ciphertext and verified once, at the end.
class BlobSlice {
  /// The ciphertext bytes returned, starting at [offset].
  final Uint8List bytes;

  /// Where [bytes] begin in the blob.
  final int offset;

  /// Length of the whole ciphertext, when the node reported it (a ranged
  /// answer always does; a whole-blob answer is its own length). Null only
  /// when a node streamed without saying how much was coming.
  final int? total;

  /// Whether the node honoured the requested range. False means it ignored
  /// the range and sent everything — [bytes] is the whole blob, and there is
  /// nothing left to ask for.
  final bool partial;

  const BlobSlice({
    required this.bytes,
    required this.offset,
    required this.total,
    required this.partial,
  });

  /// Whether the blob is fully in hand once these bytes are appended.
  bool get isComplete => total == null || offset + bytes.length >= total!;
}

/// A remote source of sync packets speaking the v2 exchange: a version-vector
/// query plus a "give me everything above my vector" pull. Implemented by the
/// relay client below and by the LAN peer client, so [SyncService] runs the
/// same exchange against both.
abstract class PacketSource {
  /// Human-readable name for logs/errors (`relay`, `peer <name>`).
  String get sourceName;

  /// The remote node's version vector: `{device_id → highest counter held}`.
  Future<Map<String, int>> getVector();

  /// Packets the remote holds above [have], ascending per origin device.
  Future<({List<RemotePacket> changes, bool hasMore})> getChanges(
    Map<String, int> have, {
    int limit,
  });

  /// The remote's content hashes for one device's stream over the inclusive
  /// counter range [from]..[to] — `{counter → sha256 hex}`.
  ///
  /// Sparse: counters the remote never fetched or has pruned are absent, and
  /// the caller compares only the overlap. Returns null when the remote does
  /// not implement the query (a relay that predates it), which makes stream
  /// verification unavailable rather than failed — the exchange goes ahead
  /// with exactly the guarantees it had before.
  Future<Map<int, String>?> getStreamHashes(
    String deviceId, {
    required int from,
    required int to,
  });

  /// The encrypted attachment blob stored under [blobId] (docs/P2P_SYNC.md
  /// §3.5), or null when the remote does not hold it — which is not an
  /// error: the bytes are fetched from whichever node has them, and a packet
  /// can be applied before its attachments have caught up.
  Future<Uint8List?> getBlob(String blobId);

  /// [length] bytes of [blobId]'s ciphertext from [offset], so a large
  /// attachment arrives in pieces and a failed transfer resumes where it
  /// stopped instead of starting over.
  ///
  /// Nodes are not required to support this. The default asks for the whole
  /// blob and reports `partial: false`, which is what a node that ignores the
  /// range does anyway — the caller handles both without asking which it got.
  Future<BlobSlice?> getBlobSlice(
    String blobId, {
    required int offset,
    required int length,
  }) async {
    final whole = await getBlob(blobId);
    if (whole == null) return null;
    return BlobSlice(
      bytes: whole,
      offset: 0,
      total: whole.length,
      partial: false,
    );
  }
}

/// HTTP client for the Noo sync relay API (protocol v2).
class SyncApiClient implements PacketSource {
  static const _connectTimeout = Duration(seconds: 15);

  final SyncConfig config;
  String? _accessToken;
  String? _refreshToken;
  final http.Client _client;

  SyncApiClient({
    required this.config,
    http.Client? client,
  }) : _client = client ??
            TimeoutHttpClient(
              // A relay that cannot be reached fails at connect time rather
              // than after the whole response wait below: on a network that
              // drops packets the OS would otherwise retry the handshake for
              // minutes, on every request of the run.
              IOClient(HttpClient()..connectionTimeout = _connectTimeout),
              // The response wait spans the upload of the request body, and a
              // blob PUT can be megabytes over a slow uplink.
              responseTimeout: const Duration(minutes: 3),
              idleTimeout: const Duration(seconds: 60),
            );

  @override
  String get sourceName => 'relay';

  Map<String, String> get _authHeaders => {
    'Authorization': 'Bearer $_accessToken',
    'Content-Type': 'application/json',
  };

  /// Create an account on the relay with [config]'s user name and server
  /// password.
  ///
  /// Answers the storage quota the account comes with, in bytes — 0 for none,
  /// null from a relay too old to say. A refusal is a
  /// [RelayRegistrationException] whose message is meant for the user.
  Future<int?> register() async {
    final response = await _client.post(
      Uri.parse('${config.serverUrl}/api/v2/auth/register/'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'username': config.username, 'password': config.password}),
    );
    if (response.statusCode != 200 && response.statusCode != 201) {
      throw RelayRegistrationException.fromResponse(
          response.statusCode, response.body, response.headers['retry-after']);
    }
    try {
      final body = jsonDecode(response.body);
      return body is Map<String, dynamic> ? body['quota_bytes'] as int? : null;
    } catch (_) {
      return null;
    }
  }

  /// Login and obtain tokens
  Future<void> login({required String platform}) async {
    final response = await _client.post(
      Uri.parse('${config.serverUrl}/api/v2/auth/login/'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'username': config.username,
        'password': config.password,
        'device_id': config.deviceId,
        'device_name': config.deviceName,
        'platform': platform,
      }),
    );
    if (response.statusCode != 200) {
      throw SyncApiException('Login failed: ${response.body}', response.statusCode);
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    _accessToken = data['access_token'] as String;
    _refreshToken = data['refresh_token'] as String;
  }

  /// Refresh the access token
  Future<void> refreshAccessToken() async {
    if (_refreshToken == null) throw StateError('No refresh token available');

    final response = await _client.post(
      Uri.parse('${config.serverUrl}/api/v2/auth/refresh/'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'refresh_token': _refreshToken}),
    );
    if (response.statusCode != 200) {
      throw SyncApiException('Token refresh failed: ${response.body}', response.statusCode);
    }
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    _accessToken = data['access_token'] as String;
    if (data.containsKey('refresh_token')) {
      _refreshToken = data['refresh_token'] as String;
    }
  }

  /// The relay's version vector for this user.
  @override
  Future<Map<String, int>> getVector() async {
    final response = await _request(() => _client.get(
      Uri.parse('${config.serverUrl}/api/v2/changes/vector'),
      headers: _authHeaders,
    ));
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    final vectors = data['vectors'] as Map<String, dynamic>;
    return vectors.map((k, v) => MapEntry(k, v as int));
  }

  /// Upload one packet. The relay stores it verbatim under its
  /// (origin device, counter) identity — including packets this device merely
  /// carries for other devices (gossip).
  ///
  /// [snapshotCovers], when given, declares that this packet is a full-state
  /// snapshot superseding every packet at or below the named counters, and
  /// authorises the relay to delete them (docs/P2P_SYNC_COMPACTION.md §4.3).
  /// The relay cannot read the payload, so this travels in a header; what it
  /// freed comes back in [prune].
  ///
  /// [blobIds] declares the attachment blobs the packet references (§3.5).
  /// The relay cannot read the packet, so this is how it learns which blobs
  /// the packet keeps alive; it refuses (409) a packet whose declared blobs it
  /// does not hold, which is why [putBlob] must run first.
  Future<({PacketUploadResult result, RelayPruneResult? prune})> uploadPacket({
    required String originDeviceId,
    required int counter,
    required Uint8List payload,
    Map<String, int>? snapshotCovers,
    List<String> blobIds = const [],
  }) async {
    final response = await _request(() => _client.post(
      Uri.parse('${config.serverUrl}/api/v2/changes/'),
      headers: {
        'Authorization': 'Bearer $_accessToken',
        'Content-Type': 'application/octet-stream',
        'X-Noo-Origin-Device': originDeviceId,
        'X-Noo-Counter': counter.toString(),
        if (snapshotCovers != null)
          'X-Noo-Snapshot-Covers': jsonEncode(snapshotCovers),
        if (blobIds.isNotEmpty) 'X-Noo-Blobs': blobIds.join(','),
      },
      body: payload,
    ));
    final result = response.statusCode == 201
        ? PacketUploadResult.stored
        : PacketUploadResult.alreadyHeld;

    RelayPruneResult? prune;
    if (snapshotCovers != null) {
      try {
        final body = jsonDecode(response.body) as Map<String, dynamic>;
        final pruned = body['pruned'] as Map<String, dynamic>?;
        // A relay too old to know the header stores the packet and says
        // nothing about pruning — the compaction is then a no-op, not a
        // failure, and the caller reports it as such.
        if (pruned != null) prune = RelayPruneResult.fromJson(pruned);
      } catch (_) {
        prune = null;
      }
    }
    return (result: result, prune: prune);
  }

  /// What this account occupies on the relay, per origin device.
  Future<RelayUsage> getUsage() async {
    final response = await _request(() => _client.get(
      Uri.parse('${config.serverUrl}/api/v2/changes/usage'),
      headers: _authHeaders,
    ));
    return RelayUsage.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
  }

  /// Packets the relay holds above [have], ascending per origin device.
  @override
  Future<({List<RemotePacket> changes, bool hasMore})> getChanges(
    Map<String, int> have, {
    int limit = 100,
  }) async {
    final haveParam = Uri.encodeQueryComponent(jsonEncode(have));
    final response = await _request(() => _client.get(
      Uri.parse('${config.serverUrl}/api/v2/changes/?have=$haveParam&limit=$limit'),
      headers: _authHeaders,
    ));
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    final changesList = (data['changes'] as List).map((c) {
      final change = c as Map<String, dynamic>;
      return RemotePacket(
        originDeviceId: change['origin_device_id'] as String,
        counter: change['counter'] as int,
        payload: base64Decode(change['payload'] as String),
        storedAt: change['stored_at'] as String? ?? '',
      );
    }).toList();

    return (
      changes: changesList,
      hasMore: data['has_more'] as bool,
    );
  }

  /// Read a blob response as a slice, whether the node ranged it (206, with a
  /// `Content-Range` giving the full length) or ignored the range (200).
  static BlobSlice sliceFrom(http.Response response, {required int offset}) {
    final bytes = response.bodyBytes;
    if (response.statusCode != 206) {
      return BlobSlice(
          bytes: bytes, offset: 0, total: bytes.length, partial: false);
    }
    return BlobSlice(
      bytes: bytes,
      offset: offset,
      total: _totalFromContentRange(response.headers['content-range']),
      partial: true,
    );
  }

  /// The instance length out of `bytes <start>-<end>/<total>`; null for the
  /// unknown-length form (`*`) or a header we cannot parse, which leaves the
  /// caller fetching until a short answer ends it.
  static int? _totalFromContentRange(String? header) {
    if (header == null) return null;
    final slash = header.lastIndexOf('/');
    if (slash < 0) return null;
    return int.tryParse(header.substring(slash + 1).trim());
  }

  Uri _blobUri(String blobId) =>
      Uri.parse('${config.serverUrl}/api/v2/blobs/$blobId');

  /// Whether the relay already holds [blobId]. Asked before every upload so a
  /// blob is sent once, not once per packet that mentions it.
  Future<bool> hasBlob(String blobId) async {
    try {
      await _request(() => _client.head(
        _blobUri(blobId),
        headers: {'Authorization': 'Bearer $_accessToken'},
      ));
      return true;
    } on SyncApiException catch (e) {
      if (e.statusCode == 404) return false;
      rethrow;
    }
  }

  /// Store an encrypted attachment blob under its content id. Idempotent:
  /// a blob already held answers 200 and the bytes are discarded.
  Future<void> putBlob(String blobId, Uint8List encrypted) async {
    await _request(() => _client.put(
      _blobUri(blobId),
      headers: {
        'Authorization': 'Bearer $_accessToken',
        'Content-Type': 'application/octet-stream',
      },
      body: encrypted,
    ));
  }

  @override
  Future<Uint8List?> getBlob(String blobId) async {
    try {
      final response = await _request(() => _client.get(
        _blobUri(blobId),
        headers: {'Authorization': 'Bearer $_accessToken'},
      ));
      return response.bodyBytes;
    } on SyncApiException catch (e) {
      if (e.statusCode == 404) return null;
      rethrow;
    }
  }

  /// Ranged read over plain HTTP `Range`. A relay that does not implement it
  /// answers 200 with the whole blob, which [BlobSlice.partial] reports and
  /// the caller takes as the complete answer — so this is safe against a
  /// relay older than the feature, and starts chunking the day one supports
  /// it, with no version negotiation.
  @override
  Future<BlobSlice?> getBlobSlice(
    String blobId, {
    required int offset,
    required int length,
  }) async {
    try {
      final response = await _request(() => _client.get(
            _blobUri(blobId),
            headers: {
              'Authorization': 'Bearer $_accessToken',
              'Range': 'bytes=$offset-${offset + length - 1}',
            },
          ));
      return sliceFrom(response, offset: offset);
    } on SyncApiException catch (e) {
      if (e.statusCode == 404) return null;
      // 416 says the offset is past the end: what we have locally is not a
      // prefix of what the relay holds. Nothing to resume into, so take the
      // whole blob and let the usual verification settle it.
      if (e.statusCode == 416) {
        final whole = await getBlob(blobId);
        if (whole == null) return null;
        return BlobSlice(
            bytes: whole, offset: 0, total: whole.length, partial: false);
      }
      rethrow;
    }
  }

  /// The relay's content hashes for one device's stream (docs/P2P_SYNC.md
  /// §3.3). A relay that predates the endpoint answers 404, which is reported
  /// as "cannot verify" rather than propagated as a sync failure.
  @override
  Future<Map<int, String>?> getStreamHashes(
    String deviceId, {
    required int from,
    required int to,
  }) async {
    final device = Uri.encodeQueryComponent(deviceId);
    try {
      final response = await _request(() => _client.get(
        Uri.parse('${config.serverUrl}/api/v2/changes/hashes'
            '?device=$device&from=$from&to=$to'),
        headers: _authHeaders,
      ));
      return parseStreamHashes(response.body);
    } on SyncApiException catch (e) {
      if (e.statusCode == 404) return null;
      rethrow;
    }
  }

  /// Get list of registered devices
  Future<List<Map<String, dynamic>>> getDevices() async {
    final response = await _request(() => _client.get(
      Uri.parse('${config.serverUrl}/api/v2/devices/'),
      headers: _authHeaders,
    ));
    final data = jsonDecode(response.body) as List;
    return data.cast<Map<String, dynamic>>();
  }

  /// Delete a device
  Future<void> deleteDevice(String targetDeviceId) async {
    await _request(() => _client.delete(
      Uri.parse('${config.serverUrl}/api/v2/devices/$targetDeviceId'),
      headers: _authHeaders,
    ));
  }

  /// Test connection to server
  Future<bool> testConnection() async {
    try {
      final response = await _client.get(Uri.parse('${config.serverUrl}/health'));
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  bool get isAuthenticated => _accessToken != null;

  // ---------------------------------------------------------------------
  // Publications: public pages under /pub/ (relay 1.2+). Unlike everything
  // else here they are plaintext — the user published them to be read.
  // ---------------------------------------------------------------------

  /// Log in unless this client already holds a token — publishing can run
  /// before (or without) any sync having logged in.
  Future<void> ensureLoggedIn() async {
    if (!isAuthenticated) await login(platform: Platform.operatingSystem);
  }

  /// This account's publications, most recently updated first.
  Future<List<RelayPublication>> listPublications() async {
    await ensureLoggedIn();
    final response = await _request(() => _client.get(
          Uri.parse('${config.serverUrl}/api/v2/publications'),
          headers: _authHeaders,
        ));
    final list = jsonDecode(response.body) as List<dynamic>;
    return [
      for (final item in list)
        RelayPublication.fromJson(item as Map<String, dynamic>, config.serverUrl ?? ''),
    ];
  }

  /// Publish a page under [source], or replace the one already there — its
  /// link stays the same.
  Future<RelayPublication> putPublication({
    required String source,
    required String title,
    required String html,
    required List<({String id, String mime, Uint8List bytes})> assets,
  }) async {
    await ensureLoggedIn();
    final response = await _request(() async {
      final request = http.MultipartRequest(
        'PUT',
        Uri.parse('${config.serverUrl}/api/v2/publications/${Uri.encodeComponent(source)}'),
      )
        ..headers['Authorization'] = 'Bearer $_accessToken'
        ..fields['manifest'] = jsonEncode({'title': title})
        ..files.add(http.MultipartFile.fromBytes('html', utf8.encode(html),
            filename: 'index.html'));
      for (final asset in assets) {
        request.files.add(http.MultipartFile.fromBytes('asset', asset.bytes,
            filename: asset.id, contentType: _mediaType(asset.mime)));
      }
      return http.Response.fromStream(await _client.send(request));
    });
    return RelayPublication.fromJson(
        jsonDecode(response.body) as Map<String, dynamic>, config.serverUrl ?? '');
  }

  /// Unpublish the page under [source]. One already gone is not an error.
  Future<void> deletePublication(String source) async {
    await ensureLoggedIn();
    try {
      await _request(() => _client.delete(
            Uri.parse('${config.serverUrl}/api/v2/publications/${Uri.encodeComponent(source)}'),
            headers: _authHeaders,
          ));
    } on SyncApiException catch (e) {
      if (e.statusCode != 404) rethrow;
    }
  }

  static MediaType _mediaType(String mime) {
    final slash = mime.indexOf('/');
    return MediaType(mime.substring(0, slash), mime.substring(slash + 1));
  }

  /// Clear cached tokens so the next sync performs a fresh login. Called when
  /// the refresh token is rejected (e.g. expired, or the device was revoked).
  void clearTokens() {
    _accessToken = null;
    _refreshToken = null;
  }

  /// Execute a request with automatic token refresh on 401
  Future<http.Response> _request(Future<http.Response> Function() requestFn) async {
    var response = await requestFn();

    if (response.statusCode == 401 && _refreshToken != null) {
      try {
        await refreshAccessToken();
        response = await requestFn();
      } catch (_) {
        // Refresh failed — drop the stale tokens so _prepareSync logs in
        // again on the next cycle instead of being wedged until app restart.
        clearTokens();
        throw SyncApiException('Authentication failed', 401);
      }
    }

    if (response.statusCode == HttpStatus.insufficientStorage) {
      throw RelayStorageFullException.fromBody(response.body);
    }
    if (response.statusCode >= 400) {
      throw SyncApiException(
        'API error: ${response.body}',
        response.statusCode,
      );
    }

    return response;
  }

  void dispose() {
    _client.close();
  }
}

/// A page published on the relay.
class RelayPublication {
  RelayPublication({
    required this.source,
    required this.slug,
    required this.title,
    required this.url,
    required this.updatedAt,
    required this.bytes,
    required this.assets,
  });

  factory RelayPublication.fromJson(Map<String, dynamic> json, String serverUrl) {
    final slug = json['slug'] as String;
    final path = json['path'] as String? ?? '/pub/$slug/';
    final base = serverUrl.endsWith('/')
        ? serverUrl.substring(0, serverUrl.length - 1)
        : serverUrl;
    return RelayPublication(
      source: json['source'] as String,
      slug: slug,
      title: json['title'] as String? ?? '',
      url: '$base$path',
      updatedAt: DateTime.tryParse(json['updated_at'] as String? ?? ''),
      bytes: json['bytes'] as int? ?? 0,
      assets: json['assets'] as int? ?? 0,
    );
  }

  /// The client's key for it: the published note's worldId, or `sel-…` for
  /// a selection.
  final String source;
  final String slug;
  final String title;

  /// The public link.
  final String url;
  final DateTime? updatedAt;
  final int bytes;
  final int assets;
}

/// Decode a stream-hash response body — `{"hashes": {"<counter>": "<hex>"}}`.
///
/// JSON object keys are strings, so the counters arrive as text and are parsed
/// back. Shared by the relay and peer clients: both endpoints answer in this
/// shape, and a hash comparison is only meaningful if both sides read it the
/// same way. Unparseable entries are dropped rather than guessed at — a
/// missing hash costs a check, a wrong one costs a false fork alarm.
Map<int, String> parseStreamHashes(String body) {
  final data = jsonDecode(body) as Map<String, dynamic>;
  final hashes = data['hashes'] as Map<String, dynamic>? ?? {};
  final parsed = <int, String>{};
  hashes.forEach((counter, hash) {
    final n = int.tryParse(counter);
    if (n != null && hash is String && hash.isNotEmpty) parsed[n] = hash;
  });
  return parsed;
}

class SyncApiException implements Exception {
  final String message;
  final int statusCode;

  SyncApiException(this.message, this.statusCode);

  /// The relay answers 409 to two different things on a packet upload: a
  /// packet declaring blobs it does not hold ("Missing blobs: …"), and a
  /// counter that is not the next one of its stream ("Non-contiguous counter
  /// N; next expected M"). Only the second means the *stream* cannot go up
  /// from here — the relay's mark for it is below the lowest packet this
  /// device still holds — and the caller handles the two differently
  /// (docs/P2P_SYNC_COMPACTION.md §8).
  bool get isNonContiguous =>
      statusCode == 409 && message.contains('Non-contiguous counter');

  /// The counter the relay expects next, when a non-contiguous refusal says.
  int? get nextExpectedCounter {
    final match = RegExp(r'next expected (\d+)').firstMatch(message);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  @override
  String toString() => 'SyncApiException($statusCode): $message';
}

/// The `detail` of a relay error body (`{"detail": "..."}`), or null.
String? relayErrorDetail(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map<String, dynamic>) {
      final detail = decoded['detail'];
      if (detail is String && detail.isNotEmpty) return detail;
    }
  } catch (_) {}
  return null;
}

/// Why the relay refused to store something new (507).
enum RelayStorageLimit {
  /// The account's storage quota: something to compact or delete.
  quota,

  /// The account has opened as many device streams as the relay allows.
  streams,

  /// The relay's own disk is nearly full: nothing the user can do but wait.
  serverDisk,

  /// A 507 whose detail this client does not recognise.
  other,
}

/// A 507 from the relay: a storage limit refused new data. Already-held data
/// is never refused, so this only ever stops what has not reached the relay.
class RelayStorageFullException extends SyncApiException {
  final RelayStorageLimit limit;

  /// From a quota refusal ("using U of Q bytes"); null otherwise.
  final int? usedBytes;
  final int? quotaBytes;

  RelayStorageFullException(
    String message, {
    required this.limit,
    this.usedBytes,
    this.quotaBytes,
  }) : super(message, HttpStatus.insufficientStorage);

  factory RelayStorageFullException.fromBody(String body) {
    final detail = relayErrorDetail(body) ?? body;
    final quota =
        RegExp(r'using (\d+) of (\d+) bytes').firstMatch(detail);
    if (detail.startsWith('Storage quota exceeded')) {
      return RelayStorageFullException(detail,
          limit: RelayStorageLimit.quota,
          usedBytes: quota == null ? null : int.tryParse(quota.group(1)!),
          quotaBytes: quota == null ? null : int.tryParse(quota.group(2)!));
    }
    if (detail.startsWith('Too many device streams')) {
      return RelayStorageFullException(detail,
          limit: RelayStorageLimit.streams);
    }
    if (detail.contains('out of storage space')) {
      return RelayStorageFullException(detail,
          limit: RelayStorageLimit.serverDisk);
    }
    return RelayStorageFullException(detail, limit: RelayStorageLimit.other);
  }

  /// What the sync status, the progress dialog and the Sync Log show: errors
  /// reach them through toString().
  @override
  String toString() {
    switch (limit) {
      case RelayStorageLimit.quota:
        return usedBytes != null && quotaBytes != null
            ? appL10n.syncStorageFullUsage(_mb(usedBytes!), _mb(quotaBytes!))
            : appL10n.syncStorageFull;
      case RelayStorageLimit.streams:
        return appL10n.syncStorageStreams(message);
      case RelayStorageLimit.serverDisk:
        return appL10n.syncStorageServerDisk;
      case RelayStorageLimit.other:
        return appL10n.syncStorageRefused(message);
    }
  }

  static String _mb(int bytes) =>
      '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// A refused registration, with a message meant for the user.
class RelayRegistrationException extends SyncApiException {
  RelayRegistrationException(super.message, super.statusCode);

  factory RelayRegistrationException.fromResponse(
      int status, String body, String? retryAfter) {
    final detail = relayErrorDetail(body);
    final String message;
    switch (status) {
      case 403:
        message = detail != null && detail.contains('account limit')
            ? appL10n.syncRegAccountLimit
            : appL10n.syncRegClosed;
      case 409:
        message = appL10n.syncRegTaken;
      case 422:
        message = appL10n.syncRegInvalid;
      case 429:
        final wait = int.tryParse(retryAfter ?? '');
        message = (detail != null && detail.contains('registered from this address'))
            ? (wait == null
                ? appL10n.syncRegTooManyFromNetwork
                : appL10n.syncRegTooManyFromNetworkWait(_wait(wait)))
            : (wait == null
                ? appL10n.syncRegTooManyAttempts
                : appL10n.syncRegTooManyAttemptsWait(_wait(wait)));
      case 503:
        message = appL10n.syncRegBusy;
      default:
        message = detail == null
            ? appL10n.syncRegFailed(status)
            : appL10n.syncRegFailedDetail(status, detail);
    }
    return RelayRegistrationException(message, status);
  }

  static String _wait(int seconds) {
    if (seconds < 90) return appL10n.syncWaitSeconds(seconds);
    if (seconds < 90 * 60) return appL10n.syncWaitMinutes((seconds / 60).round());
    return appL10n.syncWaitHours((seconds / 3600).round());
  }

  @override
  String toString() => message;
}
