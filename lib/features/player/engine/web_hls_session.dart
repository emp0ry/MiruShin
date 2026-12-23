import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/widgets.dart';
import 'package:video_player/video_player.dart';
import 'package:web/web.dart' as web;

@JS('miruPlayer.prepareHls')
external JSPromise<JSBoolean> _prepareHls();

@JS('miruPlayer.attachHls')
external _Hls _attachHls(
  web.HTMLVideoElement element,
  String url,
  JSFunction failed,
);

extension type _Hls(JSObject _) implements JSObject {
  external void destroy();
}

/// A single MSE playback owns its video element and HLS buffers. The Flutter
/// surface may be rebuilt on zoom or fullscreen without reloading the source.
class WebHlsSession {
  WebHlsSession(this.onValue);

  static Future<bool> supported() async => (await _prepareHls().toDart).toDart;

  final ValueChanged<VideoPlayerValue> onValue;
  final video = web.HTMLVideoElement()
    ..playsInline = true
    ..style.width = '100%'
    ..style.height = '100%'
    ..style.pointerEvents = 'none';
  final _ready = Completer<void>();
  _Hls? _hls;
  bool _disposed = false;
  bool _failed = false;
  bool _buffering = true;
  late final JSFunction _listener = _event.toJS;
  static const _events = [
    'loadedmetadata',
    'canplay',
    'playing',
    'pause',
    'waiting',
    'ended',
    'timeupdate',
    'progress',
    'seeked',
    'seeking',
    'durationchange',
    'resize',
    'error',
  ];

  /// False once the stream has moved to the native player of the browser.
  bool get usesMediaSource => video.src.startsWith('blob:');

  Widget surface() => IgnorePointer(
    child: HtmlElementView.fromTagName(
      key: ObjectKey(this),
      tagName: 'div',
      onElementCreated: (element) {
        if (!_disposed) (element as web.HTMLDivElement).appendChild(video);
      },
    ),
  );

  Future<void> open(
    String url, {
    required Duration? startAt,
    required bool autoplay,
    required double volume,
    required double speed,
  }) async {
    for (final type in _events) {
      video.addEventListener(type, _listener);
    }
    video.volume = volume;
    video.playbackRate = speed;
    _hls = _attachHls(video, url, _fail.toJS);
    await _ready.future.timeout(const Duration(seconds: 20), onTimeout: _fail);
    if (_disposed) return;
    if (_failed) throw StateError('HLS playback unavailable');
    if (startAt != null && startAt > Duration.zero) {
      video.currentTime = startAt.inMilliseconds / 1000;
    }
    if (autoplay) await play();
  }

  Future<void> play() async {
    await video.play().toDart;
  }

  void _fail() {
    if (_disposed || _failed) return;
    _failed = true;
    if (!_ready.isCompleted) _ready.complete();
    onValue(
      const VideoPlayerValue.erroneous(
        'This HLS stream could not be played. Try another quality or source.',
      ),
    );
  }

  static Duration _time(double seconds) => seconds.isFinite && seconds > 0
      ? Duration(milliseconds: (seconds * 1000).round())
      : Duration.zero;

  void _event(web.Event event) {
    if (_disposed || _failed) return;
    if (event.type == 'error') {
      _fail();
      return;
    }
    if (event.type == 'canplay' || event.type == 'playing') {
      _buffering = false;
      if (!_ready.isCompleted) _ready.complete();
    }
    // The native player of WebKit may wait for play() before it loads more.
    if (event.type == 'loadedmetadata' &&
        !usesMediaSource &&
        !_ready.isCompleted) {
      _ready.complete();
    }
    if (!_ready.isCompleted) return;
    if (event.type == 'waiting' || event.type == 'seeking') _buffering = true;
    if (event.type == 'seeked' ||
        event.type == 'pause' ||
        event.type == 'ended') {
      _buffering = false;
    }
    refresh();
  }

  void refresh() {
    if (_disposed || _failed || !_ready.isCompleted) return;
    final ranges = video.buffered;
    onValue(
      VideoPlayerValue(
        duration: _time(video.duration),
        position: _time(video.currentTime),
        size: Size(video.videoWidth.toDouble(), video.videoHeight.toDouble()),
        isInitialized: true,
        isCompleted: video.ended,
        isBuffering: _buffering,
        isPlaying: !video.paused && !video.ended,
        volume: video.volume,
        playbackSpeed: video.playbackRate,
        buffered: [
          for (int i = 0; i < ranges.length; i++)
            DurationRange(_time(ranges.start(i)), _time(ranges.end(i))),
        ],
      ),
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (!_ready.isCompleted) _ready.complete();
    for (final type in _events) {
      video.removeEventListener(type, _listener);
    }
    video.pause();
    _hls?.destroy();
    video.removeAttribute('src');
    video.load();
    video.remove();
  }
}
