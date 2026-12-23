import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../player/engine/local_hls_proxy.dart';
import '../domain/download_models.dart';
import 'download_integrity.dart';

/// Thrown when a download is stopped by the user (pause/cancel) rather than by a
/// real error, so the controller can distinguish the two.
class DownloadCancelledException implements Exception {
  const DownloadCancelledException();
  @override
  String toString() => 'Download cancelled';
}

/// Thrown for sources we recognise but cannot download (e.g. DRM/SAMPLE-AES).
class DownloadUnsupportedException implements Exception {
  const DownloadUnsupportedException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Pure IO downloader: resumable single-file (MP4) and full HLS (segments + AES
/// key + a rewritten local playlist). Holds no app state.
class DownloadEngine {
  DownloadEngine({Dio? dio}) : _dio = dio ?? _createDownloadDio();

  final Dio _dio;

  /// Only the gateway may reach upstream media. Keep its private URL out of
  /// system proxies and reject any other downstream destination.
  factory DownloadEngine.guardedAddon(Uri gateway) {
    if (gateway.scheme != 'http' ||
        gateway.host != '127.0.0.1' ||
        !gateway.hasPort) {
      throw const DownloadUnsupportedException(
        'The protected download session is invalid.',
      );
    }
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 20),
        followRedirects: false,
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient()..findProxy = (_) => 'DIRECT';
        client.connectionFactory = (uri, proxy, _) async {
          if (uri.origin != gateway.origin || proxy != null) {
            throw const DownloadUnsupportedException(
              'The addon download left its protected session.',
            );
          }
          return Socket.startConnect(
            InternetAddress.loopbackIPv4,
            gateway.port,
          );
        };
        return client;
      },
    );
    return DownloadEngine(dio: dio);
  }

  void close() => _dio.close(force: true);

  static const int _hlsConcurrency = 5;
  static const int _networkAttempts = 4;
  static const int _maxResourceRedirects = 5;
  static const int _retryBackoffBaseMs = 180;
  static const String _mediaSourceMarker = '.media-source';

  /// Preserves resumable files only when they belong to the same logical
  /// quality. Switching to a fallback quality first removes incompatible
  /// segments so identically named files can never be mixed across manifests.
  Future<void> prepareMediaAttempt({
    required String dirPath,
    required String candidateKey,
  }) async {
    final Directory directory = Directory(dirPath);
    await directory.create(recursive: true);
    final File marker = File(p.join(dirPath, _mediaSourceMarker));
    final String fingerprint = sha256
        .convert(utf8.encode(candidateKey))
        .toString();
    String existing = '';
    try {
      if (await marker.exists()) {
        existing = (await marker.readAsString()).trim();
      }
    } on Object {
      existing = '';
    }

    if (existing != fingerprint) {
      await _clearMediaArtifacts(directory);
      await marker.writeAsString(fingerprint, flush: true);
    }
  }

  Future<void> _clearMediaArtifacts(Directory directory) async {
    if (!await directory.exists()) return;
    await for (final FileSystemEntity entity in directory.list()) {
      final String name = p.basename(entity.path).toLowerCase();
      final bool generatedFile =
          entity is File &&
          (name == 'video.mp4' ||
              name.startsWith('video.mp4.') ||
              name == '.hls-layout' ||
              name.startsWith('key_') ||
              name.startsWith('init_') ||
              name == 'index.m3u8' ||
              name == 'key.bin' ||
              name.startsWith('seg_') ||
              name.startsWith('init.'));
      final bool generatedDirectory =
          entity is Directory && (name == 'video' || name == 'audio');
      if (generatedFile || generatedDirectory) {
        await entity.delete(recursive: entity is Directory);
      }
    }
  }

  static Dio _createDownloadDio() {
    final Dio dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 60),
        followRedirects: true,
        maxRedirects: 5,
        headers: const <String, String>{
          HttpHeaders.acceptHeader: '*/*',
          HttpHeaders.userAgentHeader:
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
              'AppleWebKit/537.36 (KHTML, like Gecko) '
              'Chrome/126.0 Safari/537.36',
        },
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final HttpClient client = HttpClient()
          ..idleTimeout = const Duration(seconds: 20)
          ..maxConnectionsPerHost = 12
          ..autoUncompress = true;
        return client;
      },
    );
    return dio;
  }

  /// Recovers fresh forms of media URLs from the source descriptor itself.
  ///
  /// Some modules correctly discover a current media URL, then accidentally
  /// discard required query data while converting their episode response into
  /// a stream result. After a terminal response, this generic pass reads the
  /// stable source descriptor and recursively matches URLs by authority/path.
  /// It contains no knowledge of a module, host, JSON field, or query key.
  Future<Map<String, String>> discoverMediaUrlReplacements({
    required String descriptorUrl,
    required Iterable<String> failedMediaUrls,
    required Map<String, String> headers,
    required CancelToken cancelToken,
  }) async {
    final Uri? descriptorUri = Uri.tryParse(descriptorUrl.trim());
    if (descriptorUri == null ||
        (descriptorUri.scheme != 'http' && descriptorUri.scheme != 'https')) {
      return const <String, String>{};
    }

    final Map<String, String> requestHeaders = <String, String>{...headers}
      ..removeWhere((String key, String _) => key.toLowerCase() == 'range')
      ..[HttpHeaders.acceptHeader] = 'application/json,text/plain,*/*';
    try {
      final Response<String> response =
          await _withNetworkRetry<Response<String>>(
            descriptorUri,
            cancelToken,
            () => _dio.getUri<String>(
              descriptorUri,
              options: Options(
                responseType: ResponseType.plain,
                headers: requestHeaders,
                validateStatus: (int? status) =>
                    status != null && status >= 200 && status < 300,
              ),
              cancelToken: cancelToken,
            ),
          );
      final String text = response.data ?? '';
      if (text.isEmpty || text.length > 8 * 1024 * 1024) {
        return const <String, String>{};
      }
      Object? decoded = jsonDecode(text);
      if (decoded is String) {
        final String nested = decoded.trim();
        if (nested.startsWith('{') || nested.startsWith('[')) {
          decoded = jsonDecode(nested);
        }
      }
      return findMediaUrlReplacements(decoded, failedMediaUrls);
    } on DioException catch (error) {
      if (CancelToken.isCancel(error) || cancelToken.isCancelled) {
        throw const DownloadCancelledException();
      }
      return const <String, String>{};
    } on FormatException {
      return const <String, String>{};
    }
  }

  Future<DownloadKind?> sniffKind({
    required String url,
    required Map<String, String> headers,
    required String streamTypeHint,
    required CancelToken cancelToken,
  }) async {
    final String trimmedUrl = url.trim();
    final Uri? uri = Uri.tryParse(trimmedUrl);
    if (uri != null) {
      final String pathAndQuery = '${uri.path}?${uri.query}'.toLowerCase();
      if (pathAndQuery.contains('.m3u8')) return DownloadKind.hls;
      if (pathAndQuery.contains('.mpd')) return DownloadKind.dash;

      final String path = uri.path.toLowerCase();
      for (final String ext in const <String>[
        '.mp4',
        '.mkv',
        '.webm',
        '.m4v',
        '.mov',
      ]) {
        if (path.endsWith(ext)) return DownloadKind.mp4;
      }
    }

    final Map<String, String> reqHeaders = <String, String>{...headers}
      ..removeWhere((String key, String _) => key.toLowerCase() == 'range');
    reqHeaders[HttpHeaders.rangeHeader] = 'bytes=0-2047';
    try {
      final Response<List<int>> response = await _dio.get<List<int>>(
        trimmedUrl,
        options: Options(
          responseType: ResponseType.bytes,
          headers: reqHeaders,
          validateStatus: (int? s) => s != null && s >= 200 && s < 400,
        ),
        cancelToken: cancelToken,
      );
      final Uint8List bytes = Uint8List.fromList(
        response.data ?? const <int>[],
      );
      final Uint8List headBytes = bytes.length > 2048
          ? bytes.sublist(0, 2048)
          : bytes;
      final String head = utf8
          .decode(headBytes, allowMalformed: true)
          .trimLeft();
      final String contentType =
          response.headers
              .value(HttpHeaders.contentTypeHeader)
              ?.toLowerCase() ??
          '';
      if (contentType.contains('dash+xml')) return DownloadKind.dash;
      if (contentType.contains('mpegurl')) return DownloadKind.hls;
      if (head.startsWith('#EXTM3U')) return DownloadKind.hls;
      if (RegExp(r'<MPD(?:\s|>)', caseSensitive: false).hasMatch(head)) {
        return DownloadKind.dash;
      }
      return DownloadKind.mp4;
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) throw const DownloadCancelledException();
      return _kindFromHint(streamTypeHint);
    } catch (_) {
      if (cancelToken.isCancelled) throw const DownloadCancelledException();
      return _kindFromHint(streamTypeHint);
    }
  }

  DownloadKind _kindFromHint(String hint) {
    return switch (hint.trim().toUpperCase()) {
      'HLS' => DownloadKind.hls,
      'DASH' => DownloadKind.dash,
      _ => DownloadKind.mp4,
    };
  }

  // Single-file MP4 and MKV downloads support HTTP range requests.

  Future<DownloadKind> inspectGuardedMedia(Uri uri, CancelToken token) async {
    final response = await _getWithRedirects<ResponseBody>(
      uri: uri,
      headers: const {HttpHeaders.rangeHeader: 'bytes=0-4095'},
      responseType: ResponseType.stream,
      cancelToken: token,
    );
    final type = response.headers
        .value(HttpHeaders.contentTypeHeader)
        ?.split(';')
        .first;
    await response.data?.stream.listen(null).cancel();
    return switch (type) {
      'application/vnd.apple.mpegurl' => DownloadKind.hls,
      'video/mp4' => DownloadKind.mp4,
      _ => throw const DownloadUnsupportedException(
        'This addon source cannot be downloaded.',
      ),
    };
  }

  Future<void> downloadFile({
    required String url,
    required Map<String, String> headers,
    required String dirPath,
    required String fileName,
    required CancelToken cancelToken,
    void Function(int received, int total)? onProgress,
    bool requireStrongValidator = false,
  }) async {
    final File partFile = File(p.join(dirPath, '$fileName.part'));
    final File finalFile = File(p.join(dirPath, fileName));
    final File validatorFile = File('${partFile.path}.validator');
    if (await isOfflineMediaIntact(finalFile.path)) return;
    if (await finalFile.exists()) await finalFile.delete();

    int existing = await partFile.exists() ? await partFile.length() : 0;
    final validator = await validatorFile.exists()
        ? (await validatorFile.readAsString()).trim()
        : '';
    if (validator.isEmpty) existing = 0;
    final reqHeaders = <String, String>{...headers}
      ..removeWhere(
        (key, _) => const {
          'range',
          'if-range',
          'accept-encoding',
        }.contains(key.toLowerCase()),
      )
      ..[HttpHeaders.acceptEncodingHeader] = 'identity';
    if (existing > 0) {
      reqHeaders[HttpHeaders.rangeHeader] = 'bytes=$existing-';
      reqHeaders[HttpHeaders.ifRangeHeader] = validator;
    }

    try {
      final response = await _getWithRedirects<ResponseBody>(
        uri: Uri.parse(url),
        headers: reqHeaders,
        responseType: ResponseType.stream,
        cancelToken: cancelToken,
      );
      final body = response.data!;
      final receivedValidator = _resumeValidator(
        response,
        strongOnly: requireStrongValidator,
      );
      int total = body.contentLength;
      int? expectedResponseBytes;
      if (response.statusCode == 206) {
        final range = _contentRange(response.headers);
        if (existing == 0 ||
            range == null ||
            range.$1 != existing ||
            range.$2 >= range.$3 ||
            ((requireStrongValidator || receivedValidator != null) &&
                receivedValidator != validator)) {
          await body.stream.listen(null).cancel();
          if (await validatorFile.exists()) await validatorFile.delete();
          throw const DownloadUnsupportedException(
            'The server returned an invalid resume range. Retry to download from the start.',
          );
        }
        total = range.$3;
        expectedResponseBytes = range.$2 - range.$1 + 1;
      } else if (response.statusCode == 200) {
        existing = 0;
        // Invalidate the previous validator before touching its partial file.
        if (await validatorFile.exists()) await validatorFile.delete();
        if (await partFile.exists()) await partFile.delete();
        if (receivedValidator != null) {
          await writeDownloadFileAtomically(
            validatorFile,
            utf8.encode(receivedValidator),
          );
        }
      } else {
        await body.stream.listen(null).cancel();
        throw const DownloadUnsupportedException(
          'The server returned no downloadable media.',
        );
      }

      var received = existing;
      onProgress?.call(received, total);
      final sink = partFile.openWrite(
        mode: existing > 0 ? FileMode.append : FileMode.write,
      );
      try {
        await for (final chunk in body.stream) {
          if (cancelToken.isCancelled) throw const DownloadCancelledException();
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      if (cancelToken.isCancelled) throw const DownloadCancelledException();
      if (received <= existing ||
          (expectedResponseBytes != null &&
              received - existing != expectedResponseBytes) ||
          (total > 0 && received != total)) {
        throw const DownloadUnsupportedException(
          'The media download is incomplete. Retry to resume.',
        );
      }
      if (!await isOfflineMediaIntact(partFile.path)) {
        if (await validatorFile.exists()) await validatorFile.delete();
        throw const DownloadUnsupportedException(
          'The downloaded file has an invalid media container.',
        );
      }
      await partFile.rename(finalFile.path);
      if (await validatorFile.exists()) await validatorFile.delete();
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) throw const DownloadCancelledException();
      if (error.response?.statusCode ==
              HttpStatus.requestedRangeNotSatisfiable &&
          await validatorFile.exists()) {
        await validatorFile.delete();
      }
      rethrow;
    }
  }

  String? _resumeValidator(
    Response<dynamic> response, {
    required bool strongOnly,
  }) {
    final etag = response.headers.value(HttpHeaders.etagHeader)?.trim();
    if (etag != null && etag.startsWith('"') && etag.endsWith('"')) return etag;
    if (strongOnly) return null;
    final modified = response.headers
        .value(HttpHeaders.lastModifiedHeader)
        ?.trim();
    return modified == null || modified.isEmpty ? null : modified;
  }

  (int, int, int)? _contentRange(Headers headers) {
    final value = headers.value(HttpHeaders.contentRangeHeader) ?? '';
    final match = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(value.trim());
    if (match == null) return null;
    final start = int.tryParse(match.group(1)!);
    final end = int.tryParse(match.group(2)!);
    final total = int.tryParse(match.group(3)!);
    if (start == null || end == null || total == null || start > end) {
      return null;
    }
    return (start, end, total);
  }

  // HLS downloads include every segment and key in a local playlist.

  Future<void> downloadHls({
    required String playlistUrl,
    required Map<String, String> headers,
    required String dirPath,
    String playlistFileName = 'index.m3u8',
    required CancelToken cancelToken,
    void Function(int totalSegments)? onPlaylistParsed,
    void Function(int doneSegments, int totalSegments, int receivedBytes)?
    onProgress,
  }) async {
    final File finalPlaylist = File(p.join(dirPath, playlistFileName));
    if (await isOfflineMediaIntact(finalPlaylist.path)) return;
    if (await finalPlaylist.exists()) await finalPlaylist.delete();

    // Resolve master -> variant if needed.
    Uri mediaUri = Uri.parse(playlistUrl);
    String playlistText;
    try {
      playlistText = await _fetchText(mediaUri, headers, cancelToken);
    } on DioException catch (error) {
      _logHlsHttpFailure('playlist', error);
      rethrow;
    }
    _ensureHlsPlaylist(playlistText);
    if (playlistText.contains('#EXT-X-STREAM-INF')) {
      final _VariantPick? pick = _pickBestVariant(playlistText, mediaUri);
      if (pick == null) {
        throw const DownloadUnsupportedException(
          'HLS master playlist had no playable variant.',
        );
      }
      final _AudioPick? audio = pick.audioGroupId == null
          ? null
          : _pickAudioRendition(playlistText, mediaUri, pick.audioGroupId!);
      if (pick.audioGroupId != null && audio == null) {
        throw const DownloadUnsupportedException(
          'HLS master references an unavailable audio rendition.',
        );
      }
      if (audio != null) {
        await _downloadHlsWithExternalAudio(
          video: pick,
          audio: audio,
          headers: headers,
          dirPath: dirPath,
          finalPlaylist: finalPlaylist,
          cancelToken: cancelToken,
          onPlaylistParsed: onPlaylistParsed,
          onProgress: onProgress,
        );
        return;
      }
      mediaUri = pick.uri;
      try {
        playlistText = await _fetchText(mediaUri, headers, cancelToken);
      } on DioException catch (error) {
        _logHlsHttpFailure('variant playlist', error);
        rethrow;
      }
      _ensureHlsPlaylist(playlistText);
    }

    final File layout = File(p.join(dirPath, '.hls-layout'));
    final String identity = sha256
        .convert(utf8.encode(playlistText))
        .toString();
    if (!await layout.exists() || await layout.readAsString() != identity) {
      await for (final file in Directory(dirPath).list()) {
        if (file is File && p.basename(file.path).startsWith('seg_')) {
          await file.delete();
        }
      }
      await writeDownloadFileAtomically(layout, utf8.encode(identity));
    }

    final List<String> lines = const LineSplitter().convert(playlistText);
    final List<String> outLines = <String>[];
    final List<_PendingSegment> segments = <_PendingSegment>[];
    int segIndex = 0;
    (int, int?)? nextRange;
    Uri? previousUri;
    int? previousEnd;

    for (final String rawLine in lines) {
      final String line = rawLine.trim();
      if (line.startsWith('#EXT-X-BYTERANGE:')) {
        nextRange = parseDownloadByteRange(line.split(':').last);
        if (nextRange == null) {
          throw const DownloadUnsupportedException(
            'Invalid HLS segment byte range.',
          );
        }
        continue;
      }
      if (line.startsWith('#EXT-X-PART:') ||
          line.startsWith('#EXT-X-PRELOAD-HINT:') ||
          line.startsWith('#EXT-X-RENDITION-REPORT:')) {
        continue;
      }
      if (line.startsWith('#EXT-X-KEY')) {
        outLines.add(
          await _rewriteKeyLine(line, mediaUri, headers, dirPath, cancelToken),
        );
        continue;
      }
      if (line.startsWith('#EXT-X-MAP')) {
        outLines.add(
          await _rewriteMapLine(line, mediaUri, headers, dirPath, cancelToken),
        );
        continue;
      }
      if (line.isEmpty || line.startsWith('#')) {
        outLines.add(line);
        continue;
      }
      // A media segment URI.
      final Uri segUri = mediaUri.resolve(line);
      final String ext = _segmentExtension(segUri);
      final String name =
          'seg_${(segIndex + 1).toString().padLeft(5, '0')}$ext';
      final range = nextRange;
      int? from;
      int? to;
      if (range != null) {
        from = range.$2 ?? (previousUri == segUri ? previousEnd : null);
        if (from == null) {
          throw const DownloadUnsupportedException(
            'Missing HLS byte range offset.',
          );
        }
        to = from + range.$1;
        if (to <= from) {
          throw const DownloadUnsupportedException(
            'Invalid HLS segment byte range.',
          );
        }
      }
      segments.add(
        _PendingSegment(uri: segUri, fileName: name, start: from, end: to),
      );
      previousUri = segUri;
      previousEnd = to;
      nextRange = null;
      outLines.add(name);
      segIndex += 1;
    }

    if (segments.isEmpty ||
        nextRange != null ||
        !outLines.contains('#EXT-X-ENDLIST')) {
      throw const DownloadUnsupportedException(
        'The HLS playlist is empty or unfinished.',
      );
    }
    onPlaylistParsed?.call(segments.length);

    int done = 0;
    int receivedBytes = 0;
    final List<_PendingSegment> queue = List<_PendingSegment>.from(segments);

    Future<void> worker() async {
      while (queue.isNotEmpty) {
        if (cancelToken.isCancelled) throw const DownloadCancelledException();
        final _PendingSegment seg = queue.removeLast();
        final File file = File(p.join(dirPath, seg.fileName));
        if (file.existsSync() && file.lengthSync() > 0) {
          done += 1;
          receivedBytes += file.lengthSync();
          onProgress?.call(done, segments.length, receivedBytes);
          continue;
        }
        final Uint8List bytes;
        try {
          bytes = await _fetchBytes(
            seg.uri,
            headers,
            cancelToken,
            start: seg.start,
            end: seg.end,
          );
        } on DioException catch (error) {
          _logHlsHttpFailure('segment ${seg.fileName}', error);
          rethrow;
        }
        await writeDownloadFileAtomically(file, bytes);
        done += 1;
        receivedBytes += bytes.length;
        onProgress?.call(done, segments.length, receivedBytes);
      }
    }

    final int workers = segments.length.clamp(1, _hlsConcurrency);
    try {
      await Future.wait(<Future<void>>[
        for (int i = 0; i < workers; i++) worker(),
      ]);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) throw const DownloadCancelledException();
      rethrow;
    }
    if (cancelToken.isCancelled) throw const DownloadCancelledException();

    // Write the rewritten playlist last so its presence reliably signals a
    // complete download (an interrupted run leaves only segments and resumes).
    await writeDownloadFileAtomically(
      finalPlaylist,
      utf8.encode('${outLines.join('\n')}\n'),
    );
  }

  Future<void> downloadDash({
    required String manifestUrl,
    required Map<String, String> headers,
    required String dirPath,
    String playlistFileName = 'index.m3u8',
    required CancelToken cancelToken,
    void Function(int totalSegments)? onPlaylistParsed,
    void Function(int doneSegments, int totalSegments, int receivedBytes)?
    onProgress,
  }) async {
    final Uri? manifestUri = Uri.tryParse(manifestUrl.trim());
    if (manifestUri == null ||
        (manifestUri.scheme != 'http' && manifestUri.scheme != 'https')) {
      throw const DownloadUnsupportedException(
        'DASH download requires an HTTP(S) manifest.',
      );
    }

    final LocalHlsProxy bridge = LocalHlsProxy();
    await bridge.start();
    try {
      if (cancelToken.isCancelled) {
        throw const DownloadCancelledException();
      }
      final String localHlsUrl = await bridge.dashHlsUrl(
        manifestUri,
        headers: headers,
        proxyMedia: true,
      );
      if (cancelToken.isCancelled) {
        throw const DownloadCancelledException();
      }
      await downloadHls(
        playlistUrl: localHlsUrl,
        headers: const <String, String>{},
        dirPath: dirPath,
        playlistFileName: playlistFileName,
        cancelToken: cancelToken,
        onPlaylistParsed: onPlaylistParsed,
        onProgress: onProgress,
      );
    } on UnsupportedError catch (error) {
      throw DownloadUnsupportedException(
        'Unsupported DASH presentation: ${error.message ?? error}',
      );
    } on FormatException catch (error) {
      throw DownloadUnsupportedException(
        'Invalid DASH presentation: ${error.message}',
      );
    } finally {
      await bridge.stop();
    }
  }

  Future<void> _downloadHlsWithExternalAudio({
    required _VariantPick video,
    required _AudioPick audio,
    required Map<String, String> headers,
    required String dirPath,
    required File finalPlaylist,
    required CancelToken cancelToken,
    void Function(int totalSegments)? onPlaylistParsed,
    void Function(int doneSegments, int totalSegments, int receivedBytes)?
    onProgress,
  }) async {
    final Directory videoDir = Directory(p.join(dirPath, 'video'));
    final Directory audioDir = Directory(p.join(dirPath, 'audio'));
    await Future.wait(<Future<Directory>>[
      videoDir.create(recursive: true),
      audioDir.create(recursive: true),
    ]);

    int videoTotal = 0;
    int audioTotal = 0;
    int videoDone = 0;
    int audioDone = 0;
    int videoBytes = 0;
    int audioBytes = 0;

    void reportTotal() => onPlaylistParsed?.call(videoTotal + audioTotal);
    void reportProgress() => onProgress?.call(
      videoDone + audioDone,
      videoTotal + audioTotal,
      videoBytes + audioBytes,
    );

    await Future.wait(<Future<void>>[
      downloadHls(
        playlistUrl: video.uri.toString(),
        headers: headers,
        dirPath: videoDir.path,
        cancelToken: cancelToken,
        onPlaylistParsed: (int total) {
          videoTotal = total;
          reportTotal();
        },
        onProgress: (int done, int _, int bytes) {
          videoDone = done;
          videoBytes = bytes;
          reportProgress();
        },
      ),
      downloadHls(
        playlistUrl: audio.uri.toString(),
        headers: headers,
        dirPath: audioDir.path,
        cancelToken: cancelToken,
        onPlaylistParsed: (int total) {
          audioTotal = total;
          reportTotal();
        },
        onProgress: (int done, int _, int bytes) {
          audioDone = done;
          audioBytes = bytes;
          reportProgress();
        },
      ),
    ]);
    if (cancelToken.isCancelled) throw const DownloadCancelledException();

    final String localAudioLine = audio.mediaLine.replaceFirst(
      RegExp(r'URI="[^"]+"', caseSensitive: false),
      'URI="audio/index.m3u8"',
    );
    await writeDownloadFileAtomically(
      finalPlaylist,
      utf8.encode(
        '#EXTM3U\n'
        '#EXT-X-VERSION:7\n'
        '#EXT-X-INDEPENDENT-SEGMENTS\n'
        '$localAudioLine\n'
        '${video.streamInfoLine}\n'
        'video/index.m3u8\n',
      ),
    );
  }

  _VariantPick? _pickBestVariant(String masterText, Uri masterUri) {
    final List<String> lines = const LineSplitter().convert(masterText);
    int bestBandwidth = -1;
    Uri? bestUri;
    String? bestStreamInfoLine;
    String? bestAudioGroupId;
    for (int i = 0; i < lines.length; i++) {
      final String line = lines[i].trim();
      if (!line.startsWith('#EXT-X-STREAM-INF')) continue;
      final RegExpMatch? m = RegExp(r'BANDWIDTH=(\d+)').firstMatch(line);
      final int bandwidth = m == null ? 0 : int.tryParse(m.group(1)!) ?? 0;
      // The URI is the next non-comment line.
      for (int j = i + 1; j < lines.length; j++) {
        final String candidate = lines[j].trim();
        if (candidate.isEmpty || candidate.startsWith('#')) continue;
        if (bandwidth > bestBandwidth) {
          bestBandwidth = bandwidth;
          bestUri = masterUri.resolve(candidate);
          bestStreamInfoLine = line;
          bestAudioGroupId = _hlsAttribute(line, 'AUDIO');
        }
        break;
      }
    }
    return bestUri == null || bestStreamInfoLine == null
        ? null
        : _VariantPick(
            uri: bestUri,
            streamInfoLine: bestStreamInfoLine,
            audioGroupId: bestAudioGroupId,
          );
  }

  _AudioPick? _pickAudioRendition(
    String masterText,
    Uri masterUri,
    String groupId,
  ) {
    _AudioPick? fallback;
    for (final String rawLine in const LineSplitter().convert(masterText)) {
      final String line = rawLine.trim();
      if (!line.startsWith('#EXT-X-MEDIA') ||
          _hlsAttribute(line, 'TYPE')?.toUpperCase() != 'AUDIO' ||
          _hlsAttribute(line, 'GROUP-ID') != groupId) {
        continue;
      }
      final String? rawUri = _hlsAttribute(line, 'URI');
      if (rawUri == null || rawUri.isEmpty) continue;
      final _AudioPick pick = _AudioPick(
        uri: masterUri.resolve(rawUri),
        mediaLine: line,
      );
      fallback ??= pick;
      if (_hlsAttribute(line, 'DEFAULT')?.toUpperCase() == 'YES') return pick;
    }
    return fallback;
  }

  String? _hlsAttribute(String line, String name) {
    final RegExpMatch? match = RegExp(
      '${RegExp.escape(name)}=(?:"([^"]*)"|([^,]*))',
      caseSensitive: false,
    ).firstMatch(line);
    return (match?.group(1) ?? match?.group(2))?.trim();
  }

  void _ensureHlsPlaylist(String playlistText) {
    if (const LineSplitter().convert(playlistText).firstOrNull?.trim() !=
        '#EXTM3U') {
      throw const DownloadUnsupportedException('Not an HLS playlist');
    }
  }

  Future<String> _rewriteKeyLine(
    String line,
    Uri mediaUri,
    Map<String, String> headers,
    String dirPath,
    CancelToken cancelToken,
  ) async {
    final RegExpMatch? method = RegExp(r'METHOD=([A-Z0-9-]+)').firstMatch(line);
    final String methodValue = method?.group(1) ?? 'NONE';
    if (methodValue == 'NONE') return line;
    if (methodValue != 'AES-128') {
      throw DownloadUnsupportedException(
        'Encrypted stream ($methodValue) cannot be downloaded.',
      );
    }
    final rawUri = _hlsAttribute(line, 'URI');
    if (rawUri == null || rawUri.isEmpty) {
      throw const DownloadUnsupportedException(
        'HLS encryption key is missing.',
      );
    }
    final uri = mediaUri.resolve(rawUri);
    final bytes = await _fetchBytes(uri, headers, cancelToken);
    if (bytes.length != 16) {
      throw const DownloadUnsupportedException(
        'Invalid HLS AES-128 key length.',
      );
    }
    final name = 'key_${sha256.convert(bytes)}.bin';
    await writeDownloadFileAtomically(File(p.join(dirPath, name)), bytes);
    return line.replaceFirst(RegExp(r'URI="[^"]+"'), 'URI="$name"');
  }

  Future<String> _rewriteMapLine(
    String line,
    Uri mediaUri,
    Map<String, String> headers,
    String dirPath,
    CancelToken cancelToken,
  ) async {
    final rawUri = _hlsAttribute(line, 'URI');
    if (rawUri == null || rawUri.isEmpty) {
      throw const DownloadUnsupportedException(
        'HLS initialization segment is missing.',
      );
    }
    final uri = mediaUri.resolve(rawUri);
    final rawRange = _hlsAttribute(line, 'BYTERANGE');
    final range = rawRange == null ? null : parseDownloadByteRange(rawRange);
    if (rawRange != null && range == null) {
      throw const DownloadUnsupportedException(
        'Invalid HLS initialization byte range.',
      );
    }
    final start = range == null ? null : range.$2 ?? 0;
    final end = start == null ? null : start + range!.$1;
    if (start != null && end! <= start) {
      throw const DownloadUnsupportedException(
        'Invalid HLS initialization byte range.',
      );
    }
    final bytes = await _fetchBytes(
      uri,
      headers,
      cancelToken,
      start: start,
      end: end,
    );
    final name = 'init_${sha256.convert(bytes)}${_segmentExtension(uri)}';
    await writeDownloadFileAtomically(File(p.join(dirPath, name)), bytes);
    return line
        .replaceFirst(RegExp(r'URI="[^"]+"'), 'URI="$name"')
        .replaceFirst(RegExp(r',BYTERANGE="[^"]+"', caseSensitive: false), '');
  }

  String _segmentExtension(Uri uri) {
    // Relayed/signed media URLs often hide the original filename in a query
    // parameter, so inspect the complete resource reference instead of only
    // the outer endpoint path.
    final String path = '${uri.path}?${uri.query}'.toLowerCase();
    for (final String ext in const <String>['.ts', '.m4s', '.mp4', '.aac']) {
      if (path.contains(ext)) return ext;
    }
    return '.ts';
  }

  // Subtitles

  Future<DownloadedSubtitle?> saveAddonSubtitle(
    String directory,
    int index,
    String language,
    String label,
    String text,
  ) async {
    final trimmed = text.trimLeft();
    final extension = trimmed.startsWith('WEBVTT')
        ? 'vtt'
        : RegExp(r'^\d+\s+\d\d:\d\d:\d\d[,\.]\d+\s+-->').hasMatch(trimmed)
        ? 'srt'
        : null;
    if (extension == null) return null;
    final fileName = 'sub_addon_$index.$extension';
    await writeDownloadFileAtomically(
      File(p.join(directory, fileName)),
      utf8.encode(text),
    );
    return DownloadedSubtitle(
      language: language,
      label: label,
      fileName: fileName,
    );
  }

  Future<DownloadedSubtitle?> downloadSubtitle({
    required String url,
    required String language,
    required String label,
    required Map<String, String> headers,
    required String dirPath,
    required CancelToken cancelToken,
  }) async {
    try {
      final Uri uri = Uri.parse(url);
      final String ext = _subtitleExtension(uri);
      final String safeLang = sanitizeForPath(
        language.isNotEmpty ? language : (label.isNotEmpty ? label : 'sub'),
      );
      final String fileName = 'sub_$safeLang$ext';
      final Uint8List bytes = await _fetchBytes(uri, headers, cancelToken);
      await File(p.join(dirPath, fileName)).writeAsBytes(bytes, flush: true);
      return DownloadedSubtitle(
        language: language,
        label: label.isNotEmpty ? label : language,
        fileName: fileName,
      );
    } catch (error) {
      debugPrint('Subtitle download failed ($url): $error');
      return null;
    }
  }

  Future<String?> downloadImage({
    required String url,
    required String fileNamePrefix,
    required Map<String, String> headers,
    required String dirPath,
    required CancelToken cancelToken,
  }) async {
    final Uri? uri = Uri.tryParse(url.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }

    final String safePrefix = sanitizeForPath(fileNamePrefix);
    final String fileName = '$safePrefix${_imageExtension(uri)}';
    final File file = File(p.join(dirPath, fileName));
    if (file.existsSync() && file.lengthSync() > 0) {
      return fileName;
    }

    try {
      final Uint8List bytes = await _fetchBytes(uri, headers, cancelToken);
      if (bytes.isEmpty) return null;
      await file.writeAsBytes(bytes, flush: true);
      return fileName;
    } catch (error) {
      if (cancelToken.isCancelled) throw const DownloadCancelledException();
      debugPrint('Artwork download failed ($url): $error');
      return null;
    }
  }

  String _subtitleExtension(Uri uri) {
    final String path = uri.path.toLowerCase();
    if (path.endsWith('.ass') || path.endsWith('.ssa')) return '.ass';
    if (path.endsWith('.srt')) return '.srt';
    return '.vtt';
  }

  String _imageExtension(Uri uri) {
    final String path = uri.path.toLowerCase();
    for (final String ext in const <String>[
      '.jpg',
      '.jpeg',
      '.png',
      '.webp',
      '.gif',
    ]) {
      if (path.endsWith(ext)) return ext == '.jpeg' ? '.jpg' : ext;
    }
    return '.jpg';
  }

  // Low-level fetch helpers

  Future<String> _fetchText(
    Uri uri,
    Map<String, String> headers,
    CancelToken cancelToken,
  ) async {
    return _withNetworkRetry<String>(uri, cancelToken, () async {
      final Response<String> response = await _getWithRedirects<String>(
        uri: uri,
        headers: headers,
        responseType: ResponseType.plain,
        cancelToken: cancelToken,
      );
      return response.data ?? '';
    });
  }

  void _logHlsHttpFailure(String stage, DioException error) {
    if (!kDebugMode) return;
    debugPrint(
      '[Download] HLS $stage request failed '
      '(status=${error.response?.statusCode ?? 'none'}).',
    );
  }

  Future<Uint8List> _fetchBytes(
    Uri uri,
    Map<String, String> headers,
    CancelToken cancelToken, {
    int? start,
    int? end,
  }) async {
    final requestHeaders = <String, String>{...headers}
      ..removeWhere((key, _) => key.toLowerCase() == 'range');
    if (start != null) {
      requestHeaders[HttpHeaders.rangeHeader] = 'bytes=$start-${end! - 1}';
    }
    return _withNetworkRetry<Uint8List>(uri, cancelToken, () async {
      final response = await _getWithRedirects<List<int>>(
        uri: uri,
        headers: requestHeaders,
        responseType: ResponseType.bytes,
        cancelToken: cancelToken,
      );
      final bytes = response.data ?? const <int>[];
      if (start != null) {
        final range = _contentRange(response.headers);
        if (response.statusCode != 206 ||
            range == null ||
            range.$1 != start ||
            range.$2 != end! - 1 ||
            bytes.length != end - start) {
          throw const DownloadUnsupportedException(
            'The server did not return the requested media bytes.',
          );
        }
      } else if (bytes.isEmpty || response.statusCode != 200) {
        throw const DownloadUnsupportedException(
          'The downloaded resource is empty or incomplete.',
        );
      }
      return Uint8List.fromList(bytes);
    });
  }

  Future<Response<T>> _getWithRedirects<T>({
    required Uri uri,
    required Map<String, String> headers,
    required ResponseType responseType,
    required CancelToken cancelToken,
  }) async {
    Uri current = uri;
    Map<String, String> currentHeaders = <String, String>{...headers};
    for (int redirect = 0; ; redirect += 1) {
      if (cancelToken.isCancelled) throw const DownloadCancelledException();
      final Response<T> response = await _dio.getUri<T>(
        current,
        options: Options(
          responseType: responseType,
          headers: currentHeaders.isEmpty ? null : currentHeaders,
          followRedirects: false,
          validateStatus: (int? status) =>
              status != null && status >= 200 && status < 400,
        ),
        cancelToken: cancelToken,
      );
      final int status = response.statusCode ?? 0;
      if (status < 300) return response;
      if (response.data case final ResponseBody body) {
        await body.stream.listen(null).cancel();
      }

      final String location =
          response.headers.value(HttpHeaders.locationHeader)?.trim() ?? '';
      if (location.isEmpty || redirect >= _maxResourceRedirects) {
        throw DioException(
          requestOptions: response.requestOptions,
          response: response,
          type: DioExceptionType.badResponse,
          message: location.isEmpty
              ? 'Redirect response did not include a destination.'
              : 'Media resource exceeded the redirect limit.',
        );
      }
      final Uri next = current.resolve(location);
      if (next.scheme != 'http' && next.scheme != 'https') {
        throw DownloadUnsupportedException(
          'Media resource redirected to unsupported scheme ${next.scheme}.',
        );
      }
      if (next.authority.toLowerCase() != current.authority.toLowerCase()) {
        currentHeaders = _headersForCrossAuthorityRedirect(currentHeaders);
      }
      current = next;
    }
  }

  Map<String, String> _headersForCrossAuthorityRedirect(
    Map<String, String> headers,
  ) {
    return <String, String>{...headers}..removeWhere(
      (String key, String _) => switch (key.toLowerCase()) {
        'authorization' || 'cookie' || 'proxy-authorization' => true,
        _ => false,
      },
    );
  }

  Future<T> _withNetworkRetry<T>(
    Uri uri,
    CancelToken cancelToken,
    Future<T> Function() request,
  ) async {
    Object? lastError;
    StackTrace? lastStackTrace;
    for (int attempt = 1; attempt <= _networkAttempts; attempt++) {
      if (cancelToken.isCancelled) {
        throw const DownloadCancelledException();
      }
      try {
        return await request();
      } on DioException catch (error, stackTrace) {
        if (CancelToken.isCancel(error) || cancelToken.isCancelled) {
          throw const DownloadCancelledException();
        }
        lastError = error;
        lastStackTrace = stackTrace;
        if (attempt == _networkAttempts || !_isRetryable(error)) rethrow;
      }

      debugPrint(
        '[Download] retrying ${uri.host} '
        '(attempt ${attempt + 1}/$_networkAttempts)',
      );
      await Future.any<void>(<Future<void>>[
        Future<void>.delayed(
          Duration(milliseconds: _retryBackoffBaseMs * attempt),
        ),
        cancelToken.whenCancel.then<void>((_) {}),
      ]);
    }
    Error.throwWithStackTrace(lastError!, lastStackTrace!);
  }

  bool _isRetryable(DioException error) {
    if (error.error is HandshakeException) return false;
    if (error.type == DioExceptionType.badResponse) {
      final int? status = error.response?.statusCode;
      return status == 408 ||
          status == 425 ||
          status == 429 ||
          (status != null && status >= 500);
    }
    return error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.sendTimeout ||
        error.type == DioExceptionType.receiveTimeout ||
        error.type == DioExceptionType.connectionError ||
        error.type == DioExceptionType.unknown;
  }
}

/// Finds fresher URLs in arbitrary decoded JSON without relying on its schema.
/// Candidate resources are matched with scheme, authority, and path; query and
/// fragment data may rotate independently.
@visibleForTesting
Map<String, String> findMediaUrlReplacements(
  Object? descriptor,
  Iterable<String> failedMediaUrls,
) {
  final Map<String, List<String>> failedByResource = <String, List<String>>{};
  for (final String failed in failedMediaUrls) {
    final Uri? uri = Uri.tryParse(failed.trim());
    final String? key = uri == null ? null : _mediaResourceKey(uri);
    if (key == null) continue;
    failedByResource.putIfAbsent(key, () => <String>[]).add(failed);
  }
  if (failedByResource.isEmpty) return const <String, String>{};

  final Map<String, String> replacements = <String, String>{};
  void inspect(Object? value) {
    if (value is Map) {
      for (final Object? nested in value.values) {
        inspect(nested);
      }
      return;
    }
    if (value is Iterable) {
      for (final Object? nested in value) {
        inspect(nested);
      }
      return;
    }
    if (value is! String) return;

    final String discovered = value.trim();
    final Uri? uri = Uri.tryParse(discovered);
    final String? key = uri == null ? null : _mediaResourceKey(uri);
    if (key == null) return;
    final List<String>? failed = failedByResource[key];
    if (failed == null) return;
    for (final String original in failed) {
      if (original == discovered) continue;
      final String? current = replacements[original];
      if (current == null ||
          _urlFreshnessScore(discovered) > _urlFreshnessScore(current)) {
        replacements[original] = discovered;
      }
    }
  }

  inspect(descriptor);
  return replacements;
}

String? _mediaResourceKey(Uri uri) {
  final String scheme = uri.scheme.toLowerCase();
  if ((scheme != 'http' && scheme != 'https') || uri.host.isEmpty) {
    return null;
  }
  return '$scheme://${uri.authority.toLowerCase()}${uri.path}';
}

int _urlFreshnessScore(String value) {
  final Uri? uri = Uri.tryParse(value);
  if (uri == null) return 0;
  return uri.queryParametersAll.length * 1000 + uri.query.length;
}

class _PendingSegment {
  const _PendingSegment({
    required this.uri,
    required this.fileName,
    this.start,
    this.end,
  });
  final int? start;
  final int? end;
  final Uri uri;
  final String fileName;
}

class _VariantPick {
  const _VariantPick({
    required this.uri,
    required this.streamInfoLine,
    required this.audioGroupId,
  });

  final Uri uri;
  final String streamInfoLine;
  final String? audioGroupId;
}

class _AudioPick {
  const _AudioPick({required this.uri, required this.mediaLine});

  final Uri uri;
  final String mediaLine;
}
