import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/widgets.dart';
import 'package:video_player/video_player.dart';
import 'package:web/web.dart' as web;

import 'player_engine.dart';

@JS('miruPlayer.acquireVideo')
external web.HTMLVideoElement _acquireVideo();

@JS('miruPlayer.releaseVideo')
external void _releaseVideo(web.HTMLVideoElement video);

@JS('miruPlayer.play')
external JSPromise<JSBoolean> _play(web.HTMLVideoElement video);

@JS('miruPlayer.setRate')
external void _setRate(
  web.HTMLVideoElement video,
  double speed,
  bool temporary,
);

@JS('miruPlayer.prepareHls')
external JSPromise<JSBoolean> _prepareHls();

@JS('miruPlayer.attachHls')
external _Session _attachHls(
  web.HTMLVideoElement element,
  String url,
  JSFunction failed,
);

@JS('miruPlayer.prepareMp4')
external JSPromise<JSBoolean> _prepareMp4();

@JS('miruPlayer.attachMp4')
external _Session _attachMp4(web.HTMLVideoElement element, String url);

@JS('miruPlayer.attachNative')
external _Session _attachNative(web.HTMLVideoElement element, String url);

extension type _Session(JSObject _) implements JSObject {
  external void destroy();
}

/// How a session feeds its video: by MediaSource, or by the browser itself.
enum WebMediaKind { hls, mp4, native }

/// A single playback owns its video element and media buffers. The Flutter
/// surface may be rebuilt on zoom or fullscreen without reloading the source.
/// Safari gets the same element for every video, see `acquireVideo`.
class WebMediaSourceSession {
  WebMediaSourceSession(this.onValue, {required this.kind});

  static Future<bool> supported(WebMediaKind kind) async => switch (kind) {
    WebMediaKind.hls => (await _prepareHls().toDart).toDart,
    WebMediaKind.mp4 => (await _prepareMp4().toDart).toDart,
    WebMediaKind.native => true,
  };

  final WebMediaKind kind;

  final ValueChanged<VideoPlayerValue> onValue;
  final video = _acquireVideo()
    ..style.width = '100%'
    ..style.height = '100%'
    ..style.pointerEvents = 'none';
  final _ready = Completer<void>();
  _Session? _session;
  bool _disposed = false;
  bool _failed = false;
  bool _buffering = true;
  late final JSFunction _listener = _event.toJS;
  static const _events = [
    'loadedmetadata',
    'ratechange',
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
  bool get usesMediaSource =>
      video.src.startsWith('blob:') || video.currentSrc.startsWith('blob:');

  void setRate(double speed, {bool temporary = false}) {
    _setRate(video, speed, temporary);
    refresh();
  }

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
    setRate(speed);
    _session = switch (kind) {
      WebMediaKind.hls => _attachHls(video, url, _fail.toJS),
      WebMediaKind.mp4 => _attachMp4(video, url),
      WebMediaKind.native => _attachNative(video, url),
    };
    await _ready.future.timeout(const Duration(seconds: 20), onTimeout: _fail);
    if (_disposed) return;
    if (_failed) throw StateError('Browser playback unavailable');
    if (startAt != null && startAt > Duration.zero) {
      video.currentTime = startAt.inMilliseconds / 1000;
    }
    if (autoplay) await play();
  }

  Future<void> play() async {
    final started = (await _play(video).toDart).toDart;
    if (!started && !_disposed) throw const PlaybackNeedsTap();
  }

  void _fail() {
    if (_disposed || _failed) return;
    _failed = true;
    if (!_ready.isCompleted) _ready.complete();
    onValue(
      const VideoPlayerValue.erroneous(
        'This video could not be played. Try another quality or source.',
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
    _session?.destroy();
    _releaseVideo(video);
  }
}
