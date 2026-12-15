import 'dart:async';

import 'package:dio/dio.dart';

import '../../addons/data/addon_media_session.dart';
import '../../addons/protocol/addon_urls.dart';

enum DecoderStartupFailure implements Exception {
  videoAttachment,
  initialVolume,
}

/// Transport failures happen before the decoder sees data. An engine change
/// cannot repair those failures. Only a new source can renew a signed URL.
enum PlaybackFailure {
  cancelled,
  permission,
  invalid,
  throttled,
  missing,
  expired,
  offline,
  metadata,
  unavailable,
  stalled,
  timeout,
  hardware,
  codec,
  container,
  decoder,
  unknown;

  bool get stop => switch (this) {
    cancelled ||
    permission ||
    invalid ||
    throttled ||
    metadata ||
    unavailable ||
    stalled => true,
    _ => false,
  };

  /// Only fixed localization keys cross the UI boundary. Native errors can
  /// contain credentials, file paths, headers and signed media URLs.
  String get message => switch (this) {
    cancelled => 'Cancelled. You can try again.',
    permission =>
      'The connection was blocked. Check the source and its permissions.',
    invalid || missing => TorrentFailure.file.message,
    throttled => 'The source is limiting requests. Try again later.',
    expired =>
      'The source denied access or the link expired. Refresh or choose another source.',
    offline =>
      'Could not connect to the source. Check your connection or try again later.',
    metadata => TorrentFailure.metadata.message,
    unavailable => TorrentFailure.unavailable.message,
    stalled => TorrentFailure.stalled.message,
    timeout => 'The request timed out. Try again.',
    hardware || codec || container || decoder =>
      'This video could not be decoded. Try a different quality or source.',
    unknown =>
      'This video could not be played. Retry or choose another source.',
  };

  bool get transport =>
      stop || this == missing || this == expired || this == offline;
  bool get refresh =>
      this == expired || this == offline || this == timeout || this == missing;

  static PlaybackFailure classify(Object error) {
    if (error is DecoderStartupFailure) return decoder;
    if (error is TorrentFailure) {
      return switch (error) {
        TorrentFailure.noPeers || TorrentFailure.metadata => metadata,
        TorrentFailure.file ||
        TorrentFailure.invalidMetadata ||
        TorrentFailure.metadataLimit => invalid,
        TorrentFailure.busy || TorrentFailure.trackers => unavailable,
        TorrentFailure.unavailable => unavailable,
        TorrentFailure.stalled => stalled,
      };
    }
    if (error is AddonLocalPermissionRequired) return permission;
    if (error is DioException) {
      switch (error.type) {
        case DioExceptionType.cancel:
          return cancelled;
        case DioExceptionType.badCertificate:
          return permission;
        case DioExceptionType.connectionError:
          return offline;
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.sendTimeout:
          return offline;
        default:
          break;
      }
    }
    final status = switch (error) {
      DioException e => e.response?.statusCode,
      AddonException e => e.status,
      _ => null,
    };
    // Some native engines only expose a message. Never interpret a numeric
    // media id or a URL path component as an HTTP response.
    final message = error.toString().toLowerCase();
    final code =
        status ??
        int.tryParse(
          RegExp(
                r'\b(?:http(?:/[0-9.]+)?(?: error)?|status(?: code)?|server returned|response code)\s*[:=]?\s*([45][0-9]{2})\b',
              ).firstMatch(message)?.group(1) ??
              '',
        );
    if (code != null) {
      return switch (code) {
        401 || 403 || 410 => expired,
        404 => missing,
        408 => offline,
        429 => throttled,
        >= 500 && <= 599 => offline,
        _ => invalid,
      };
    }
    if (error is TimeoutException) return timeout;
    if (message.contains('cancelled') || message.contains('canceled')) {
      return cancelled;
    }
    if (message.contains('outside its network permission')) return permission;
    if (message.contains('invalid url') || message.contains('invalid uri')) {
      return invalid;
    }
    if (message.contains('expired')) return expired;
    if (message.contains('hardware') || message.contains('hwaccel')) {
      return hardware;
    }
    if (message.contains('codec') || message.contains('hevc')) return codec;
    if (message.contains('container') || message.contains('demux')) {
      return container;
    }
    if (message.contains('decoder')) return decoder;
    if ([
      'connection',
      'failed host lookup',
      'no route to host',
      'network is unreachable',
      'socket',
      'network error',
    ].any(message.contains)) {
      return offline;
    }
    if ([
      'timed out',
      'timeout',
      'http error',
      'failed to open',
      'server returned',
    ].any(message.contains)) {
      return timeout;
    }
    return unknown;
  }
}

bool sourceUnavailableBeforeDecode(Object error) =>
    PlaybackFailure.classify(error).transport;
bool isRecoverableStreamFailure(Object error) =>
    PlaybackFailure.classify(error).refresh;
