import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/link.dart';
import 'package:web/web.dart' as web;

import 'player_engine.dart';

/// The resolver supplies a YouTube embed page. Keep its scripts and playback
/// controls inside a cross-origin frame.
class WebYoutubeEmbedPlayerEngine extends PlayerEngine {
  WebYoutubeEmbedPlayerEngine(this._backLabel);

  final String _backLabel;
  final _commands = StreamController<PlayerEngineUiCommand>.broadcast();
  final _state = ValueNotifier(const PlayerEngineState());
  static final _source = RegExp(
    r'^https://www\.youtube\.com/embed/([a-zA-Z0-9_-]{11})$',
  );
  static const _host = 'www.youtube-nocookie.com';
  web.HTMLIFrameElement? _frame;
  late String _videoId;
  bool _disposed = false;

  @override
  bool get rendersOwnTrailerControls => true;

  @override
  Stream<PlayerEngineUiCommand> get uiCommands => _commands.stream;

  @override
  ValueListenable<PlayerEngineState> get state => _state;

  @override
  void addListener(VoidCallback listener) => _state.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _state.removeListener(listener);

  @override
  Future<void> open(
    PlayerSource source, {
    Duration? startAt,
    bool autoplay = true,
  }) async {
    if (_disposed) return;
    final id = _source.firstMatch(source.url)?.group(1);
    if (id == null) throw const FormatException('Invalid YouTube trailer.');
    _videoId = id;
    _state.value = PlayerEngineState(
      isInitialized: true,
      hasVideoSurface: true,
      isPlaying: autoplay,
      position: startAt ?? Duration.zero,
    );
  }

  // PlaybackController configures playback before mounting the surface.
  // Only send the origin as Referer, even on routes with private parameters.
  @visibleForTesting
  void configureFrame(web.HTMLIFrameElement frame) {
    if (_disposed) return;
    _frame = frame;
    frame
      ..title = 'YouTube'
      ..referrerPolicy = 'strict-origin'
      ..allow =
          'autoplay; encrypted-media; fullscreen; picture-in-picture; web-share'
      ..allowFullscreen = true
      ..style.border = '0'
      ..style.width = '100%'
      ..style.height = '100%'
      ..src = Uri.https(_host, '/embed/$_videoId', {
        'playsinline': '1',
        'autoplay': value.isPlaying ? '1' : '0',
        'enablejsapi': '1',
        'origin': web.window.location.origin,
        if (value.position.inSeconds > 0)
          'start': '${value.position.inSeconds}',
      }).toString();
    frame.onLoad.first.then((_) {
      if (_disposed || !identical(frame, _frame)) return;
      _send('setVolume', [(value.volume * 100).round()]);
      _send('setPlaybackRate', [value.playbackSpeed]);
    });
  }

  @override
  Widget buildVideoSurface(BuildContext context) {
    // No Flutter controls over the embed. Keep navigation available even if
    // YouTube disallows playback here or a browser extension blocks the frame.
    return SafeArea(
      child: Column(
        children: [
          Row(
            children: [
              IconButton(
                tooltip: _backLabel,
                icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                onPressed: () =>
                    _commands.add(PlayerEngineUiCommand.exitPlayer),
              ),
              const Spacer(),
              Link(
                uri: Uri.https('www.youtube.com', '/watch', {'v': _videoId}),
                target: LinkTarget.blank,
                builder: (context, followLink) => TextButton.icon(
                  onPressed: () {
                    unawaited(pause());
                    unawaited(followLink?.call());
                  },
                  label: const Text('YouTube'),
                  icon: const Icon(Icons.open_in_new_rounded, size: 18),
                  style: TextButton.styleFrom(foregroundColor: Colors.white),
                ),
              ),
            ],
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (_, size) {
                if (size.maxWidth < 200 || size.maxHeight < 200) {
                  return const SizedBox.shrink();
                }
                return HtmlElementView.fromTagName(
                  key: ValueKey(_videoId),
                  tagName: 'iframe',
                  onElementCreated: (element) =>
                      configureFrame(element as web.HTMLIFrameElement),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  void _send(String method, [List<num> args = const []]) {
    _frame?.contentWindow?.postMessage(
      jsonEncode({'event': 'command', 'func': method, 'args': args}).toJS,
      'https://$_host'.toJS,
    );
  }

  @override
  Future<void> play() async {
    if (_disposed) return;
    _state.value = value.copyWith(isPlaying: true);
    _send('playVideo');
  }

  @override
  Future<void> pause() async {
    if (_disposed) return;
    _state.value = value.copyWith(isPlaying: false);
    _send('pauseVideo');
  }

  @override
  Future<void> seekTo(Duration position) async {
    if (_disposed) return;
    _state.value = value.copyWith(position: position);
    _send('seekTo', [position.inSeconds]);
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    if (_disposed) return;
    _state.value = value.copyWith(playbackSpeed: speed);
    _send('setPlaybackRate', [speed]);
  }

  @override
  Future<void> setVolume(double volume) async {
    if (_disposed) return;
    _state.value = value.copyWith(volume: volume.clamp(0.0, 1.0));
    _send('setVolume', [(value.volume * 100).round()]);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _frame?.remove();
    _frame = null;
    _state.dispose();
    unawaited(_commands.close());
  }
}
