import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../core/platform/tv_platform.dart';
import '../../../shared/models/media_item.dart';
import '../../catalog/application/catalog_mode.dart';
import '../domain/player_models.dart';

/// What the player reports about itself while it lives in the app's own layer.
abstract interface class PlayerHostPage {
  /// Whether Back keeps the stream in the small window instead of closing it.
  bool get canShrink;

  /// Saves the place and stops the stream. Ends the session.
  Future<void> close();

  void playNext();

  void takeFocus();
}

/// The route under the full player. It catches Back and keeps the pages below
/// it idle; the player itself is never part of a route.
abstract interface class PlayerHostAnchor {
  void leave();
}

/// One stream, from the moment it is opened until it is closed or followed by
/// another one. Moving between full screen and the window does not end it.
class PlayerSession {
  PlayerSession(this.args, {this.tag});

  final DirectPlayerRouteArgs args;

  /// Names the episode for the page that opened it. See [PlayerHost.show].
  final Object? tag;

  final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
  final Completer<Object?> _result = Completer<Object?>();
  PlayerHostPage? page;

  /// The user could go elsewhere, so whoever opened this may be gone.
  bool shrunk = false;

  Future<Object?> get result => _result.future;

  bool get hasTitlePage => args.showTitle != null || _titlePath != null;

  MediaItem? get _title => args.pickedFor ?? args.item.contentMedia;

  String? get _titlePath {
    final MediaItem? media = _title;
    if (media == null) return null;
    if (catalogModeForMediaId(media.id) != null) {
      return AppRoutes.mediaDetailsPath(media.id);
    }
    return args.item.externalIds.containsKey('mirushin_offline_download_id')
        ? AppRoutes.offlineTitlePath(media.id)
        : null;
  }

  void _complete(Object? result) {
    if (!_result.isCompleted) _result.complete(result);
  }
}

@immutable
class PlayerHostState {
  const PlayerHostState({
    this.session,
    this.waiting,
    this.small = false,
    this.growing = false,
    this.closing = false,
  });

  final PlayerSession? session;

  /// The next episode is being found. The window stays where it is.
  final PlayerHandoff? waiting;

  final bool small;

  /// On its way from the window to the full size.
  final bool growing;

  /// Closed for the user; the stream still has to stop.
  final bool closing;

  bool get active => session != null || waiting != null;

  /// There is no room for the player's own controls yet, or any more.
  bool get compact => small || growing;

  PlayerHostState _resized({required bool small}) => PlayerHostState(
    session: session,
    waiting: waiting,
    small: small,
    growing: !small,
    closing: closing,
  );

  PlayerHostState _closing() => PlayerHostState(
    session: session,
    waiting: waiting,
    small: small,
    growing: growing,
    closing: true,
  );
}

final playerHostProvider = NotifierProvider<PlayerHost, PlayerHostState>(
  PlayerHost.new,
);

/// Keeps the player outside the pages, so it goes on while they change.
class PlayerHost extends Notifier<PlayerHostState> {
  static const Duration _closeTimeout = Duration(seconds: 6);

  GoRouter? _router;
  PlayerHostAnchor? _anchor;
  PlayerSession? _previous;
  int _opening = 0;
  bool _replacing = false;

  /// Tells the user that the next episode could not be opened.
  VoidCallback? onFailed;

  @override
  PlayerHostState build() => const PlayerHostState();

  void attach(GoRouter router) => _router = router;

  void detach(GoRouter router) {
    if (identical(_router, router)) _router = null;
  }

  /// Opens [args] and completes once that stream is closed or gives way to
  /// another episode.
  ///
  /// Anything already open is closed first. Only a holder of the current
  /// [PlayerHandoff] keeps the window as the user left it.
  Future<Object?> open(
    Object args, {
    GoRouter? router,
    Object? tag,
    PlayerHandoff? handoff,
  }) async {
    if (handoff != null && !identical(state.waiting, handoff)) return null;
    if (handoff == null && show(tag)) return null;
    final int opening = ++_opening;
    if (handoff == null && state.active) await _end();
    // The page before lets go of its handlers when it leaves the tree.
    while (_previous?.page != null) {
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!ref.mounted ||
        opening != _opening ||
        (handoff != null && !identical(state.waiting, handoff))) {
      return null;
    }
    final DirectPlayerRouteArgs direct = playerArgsFrom(args)!;
    if (_router == null ||
        ref.read(isAndroidTvProvider) ||
        isYoutubeTrailerItem(direct.item)) {
      return await (router ?? _router)?.push<Object?>(
        AppRoutes.playbackPath(
          (direct.pickedFor ?? direct.item.contentMedia)?.id,
        ),
        extra: args,
      );
    }
    final PlayerSession session = PlayerSession(direct, tag: tag)
      ..shrunk = handoff != null;
    state = PlayerHostState(
      session: session,
      small: handoff != null && state.small,
      growing: handoff != null && state.growing,
    );
    if (!state.compact) _pushAnchor();
    return session.result;
  }

  /// The user has made the player small, so its page may be gone.
  bool get outlivesPage => state.session?.shrunk ?? false;

  /// Brings the player to the front if it plays what [tag] names.
  bool show(Object? tag) {
    if (tag == null || state.closing || state.session?.tag != tag) return false;
    expand();
    return true;
  }

  void shrink() {
    if (!state.active || state.small) return;
    state.session?.shrunk = true;
    state = state._resized(small: true);
    _leaveAnchor();
  }

  void expand() {
    if (!state.active || !state.small || state.closing) return;
    // A route that is still there lies under another page.
    _anchor = null;
    state = state._resized(small: false);
  }

  /// Shows the page of what [session] plays, unless the user is on it.
  void openTitle(PlayerSession session) {
    final GoRouter? router = _router;
    if (router == null) return;
    final RouteMatchList shown = router.routerDelegate.currentConfiguration;
    final RouteMatchBase? last = shown.matches.lastOrNull;
    final NavigatorState? pages =
        (last is ShellRouteMatch
                ? last.navigatorKey
                : router.routerDelegate.navigatorKey)
            .currentState;
    if (pages == null) return;
    final String? path = session._titlePath;
    if (path == null) {
      session.args.showTitle?.call(pages);
      return;
    }
    // A page without a route of its own can lie over the title's page.
    Route<void>? top;
    pages.popUntil((Route<void> route) {
      top = route;
      return true;
    });
    if (shown.last.matchedLocation == path && top?.settings is Page) return;
    unawaited(router.push<void>(path, extra: session._title));
  }

  /// The window has grown to its full size.
  void expanded() {
    if (!state.growing) return;
    state = PlayerHostState(
      session: state.session,
      waiting: state.waiting,
      closing: state.closing,
    );
    if (state.active) _pushAnchor();
  }

  /// The cross. Unlike Back, it always ends playback.
  void close() {
    final PlayerSession? session = state.session;
    if (session == null) {
      _cancelWaiting();
      return;
    }
    if (state.closing) return;
    if (state.small) state = state._closing();
    final PlayerHostPage? page = session.page;
    page == null ? finish(session, null) : unawaited(page.close());
  }

  /// Back on the full player. A menu above it closes first.
  void back() {
    final PlayerSession? session = state.session;
    if (session == null) {
      _cancelWaiting();
      return;
    }
    unawaited(session.navigator.currentState?.maybePop());
  }

  /// Given to a session about to be followed by another episode, if the user
  /// may have left the page that would otherwise open it.
  PlayerHandoff? handOff(PlayerSession session) =>
      session.shrunk &&
          !_replacing &&
          !state.closing &&
          identical(state.session, session)
      ? PlayerHandoff(session.args.item.title)
      : null;

  /// Called by the player once its stream has stopped.
  void finish(PlayerSession session, Object? result) {
    if (!identical(state.session, session)) {
      session._complete(null);
      return;
    }
    final bool over = _replacing || state.closing;
    final PlayerHandoff? handoff = over ? null : playerHandoffOf(result);
    _previous = session;
    state = handoff == null
        ? const PlayerHostState()
        : PlayerHostState(
            waiting: handoff,
            small: state.small,
            growing: state.growing,
          );
    if (handoff == null) _leaveAnchor();
    session._complete(over ? null : result);
  }

  /// There is no next episode, or it could not be opened.
  void abandon(PlayerHandoff? handoff, {bool failed = false}) {
    if (handoff == null || !isWaiting(handoff)) return;
    _cancelWaiting();
    if (failed) onFailed?.call();
  }

  bool isWaiting(PlayerHandoff handoff) =>
      ref.mounted && identical(state.waiting, handoff);

  void anchorReady(PlayerHostAnchor anchor) {
    if (state.active && !state.small) _anchor = anchor;
  }

  void anchorChanged(PlayerHostAnchor anchor, {required bool current}) {
    if (!identical(_anchor, anchor)) {
      // Left over under a page that was opened from the player.
      if (current) anchor.leave();
      return;
    }
    if (!current && !state.small) {
      // Another page covers the route. The player would hide that page.
      state.session?.shrunk = true;
      state = state._resized(small: true);
    } else if (current && state.small) {
      state = state._resized(small: false);
    }
    if (current) state.session?.page?.takeFocus();
  }

  /// The route went away without Back, for example through a link.
  void anchorGone(PlayerHostAnchor anchor) {
    if (!ref.mounted || !identical(_anchor, anchor)) return;
    _anchor = null;
    if (!state.active || state.small) return;
    if (state.session?.page?.canShrink ?? false) {
      shrink();
    } else {
      close();
    }
  }

  void _pushAnchor() {
    if (_anchor != null) return;
    unawaited(
      _router?.push<Object?>(
        AppRoutes.playbackPath(state.session?._title?.id),
        extra: const PlayerAnchorArgs(),
      ),
    );
  }

  void _leaveAnchor() {
    final PlayerHostAnchor? anchor = _anchor;
    _anchor = null;
    anchor?.leave();
  }

  void _cancelWaiting() {
    if (state.waiting == null) return;
    state = const PlayerHostState();
    _leaveAnchor();
  }

  Future<void> _end() async {
    final PlayerSession? session = state.session;
    if (session == null) {
      _cancelWaiting();
      return;
    }
    _replacing = true;
    try {
      if (state.small) state = state._closing();
      final PlayerHostPage? page = session.page;
      if (page != null) {
        unawaited(page.close());
        await session.result.timeout(_closeTimeout, onTimeout: () => null);
      }
      if (ref.mounted) finish(session, null);
    } finally {
      _replacing = false;
    }
  }
}

/// The player is in the app's own layer; this only marks its route.
class PlayerAnchorArgs {
  const PlayerAnchorArgs();
}
