import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/app_routes.dart';
import '../../app/localization/app_localizations.dart';
import '../../app/navigation/app_page_transition.dart';
import '../../app/theme/app_animations.dart';
import '../../app/theme/app_spacing.dart';
import '../../features/catalog/application/catalog_mode.dart';
import '../navigation/edge_swipe_back.dart';
import '../platform/tv_platform.dart';
import 'adaptive_navigation.dart';
import 'app_breakpoints.dart';
import 'app_navigation_item.dart';

class ResponsiveScaffold extends ConsumerStatefulWidget {
  const ResponsiveScaffold({
    required this.child,
    required this.currentLocation,
    this.backLocation = AppRoutes.board,
    required this.onDestinationSelected,
    required this.topOverlay,
    super.key,
  });

  final Widget child;
  final String currentLocation;
  final String backLocation;
  final ValueChanged<String> onDestinationSelected;
  final Widget topOverlay;

  @override
  ConsumerState<ResponsiveScaffold> createState() => _ResponsiveScaffoldState();
}

class _ResponsiveScaffoldState extends ConsumerState<ResponsiveScaffold> {
  static const double _tabletShortestSide = 600;

  // Anchored to the selected sidebar destination so the content area can bounce
  // D-pad focus back to the navigation when LEFT is pressed at its left edge.
  final FocusNode _navFocusNode = FocusNode(debugLabel: 'TvSidebarFocus');

  String _lastCatalogDestination = AppRoutes.discovery;

  @override
  void didUpdateWidget(covariant ResponsiveScaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    final String previous = oldWidget.currentLocation;
    if (previous == AppRoutes.board ||
        previous == AppRoutes.discovery ||
        previous == AppRoutes.library ||
        previous == AppRoutes.calendar) {
      _lastCatalogDestination = previous;
    }
  }

  String get _highlightedDestination {
    final String location = widget.currentLocation;
    if (location.startsWith('/downloads/')) return AppRoutes.library;
    if (location.startsWith('/media/') ||
        location.startsWith('/watch/') ||
        location.startsWith('/anilist/')) {
      return _lastCatalogDestination;
    }
    return location;
  }

  @override
  void dispose() {
    _navFocusNode.dispose();
    super.dispose();
  }

  // On TV, LEFT inside the content first tries to move within the content; if
  // it can't (we are at the left edge), focus jumps to the navigation sidebar.
  KeyEventResult _handleContentKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    final FocusNode? primary = FocusManager.instance.primaryFocus;
    final bool moved =
        primary != null && primary.focusInDirection(TraversalDirection.left);
    if (!moved && _navFocusNode.canRequestFocus) {
      _navFocusNode.requestFocus();
    }
    return KeyEventResult.handled;
  }

  bool _isPhone(BuildContext context) {
    if (kIsWeb) return false;
    final platform = Theme.of(context).platform;
    if (platform != TargetPlatform.iOS && platform != TargetPlatform.android) {
      return false;
    }
    // The display's short edge stays the same after rotation and is independent
    // of the size of a tablet's app window.
    final display = View.of(context).display;
    return display.size.shortestSide / display.devicePixelRatio <
        _tabletShortestSide;
  }

  @override
  Widget build(BuildContext context) {
    final String currentLocation = widget.currentLocation;
    final ValueChanged<String> onDestinationSelected =
        widget.onDestinationSelected;
    final CatalogMode catalogMode = ref.watch(catalogModeProvider);
    final bool isTv = ref.watch(isAndroidTvProvider);
    final List<AppNavigationItem> items = appNavigationItemsForMode(
      catalogMode,
    );
    void switchCatalogMode() {
      final CatalogMode next = ref.read(catalogModeProvider).toggled;
      unawaited(ref.read(catalogModeProvider.notifier).setMode(next));
      _showCatalogSwitchBanner(context, next);
      if (currentLocation.startsWith('/media') ||
          currentLocation.startsWith('/watch')) {
        onDestinationSelected('/board');
      } else if (next == CatalogMode.tmdb &&
          currentLocation.startsWith(AppRoutes.profile)) {
        onDestinationSelected(AppRoutes.settings);
      }
    }

    // Use a Builder (build phase) rather than a LayoutBuilder (layout phase)
    // here. A LayoutBuilder builds the routed page during layout, and when that
    // page activates an OverlayPortal mid-layout (during a route transition) it
    // mutates a sibling LayoutBuilder, throwing the debug-only assert
    // "_RenderLayoutBuilder was mutated in _RenderLayoutBuilder.performLayout".
    // This is the outermost full-window widget, so MediaQuery width is the same
    // value the LayoutBuilder constraints reported.
    return Builder(
      builder: (BuildContext context) {
        // On Android TV always use the labelled sidebar (the 10-foot nav) and
        // never the bottom bar, regardless of the reported window width.
        final WindowSizeClass sizeClass = isTv
            ? WindowSizeClass.expanded
            : AppBreakpoints.classify(
                MediaQuery.sizeOf(context).width,
                forceCompact: _isPhone(context),
              );

        Widget content = Stack(
          children: <Widget>[
            widget.child,
            Positioned(top: 0, left: 0, right: 0, child: widget.topOverlay),
          ],
        );
        final GoRouter router = GoRouter.of(context);
        final bool atHome =
            currentLocation == AppRoutes.board || currentLocation == '/';
        // iOS routes handle their own interactive pop. The shell still
        // handles an edge swipe from a top-level tab or with reduced motion.
        final bool swipeBackEnabled =
            !isTv &&
            !kIsWeb &&
            switch (Theme.of(context).platform) {
              TargetPlatform.android => true,
              TargetPlatform.iOS =>
                !router.canPop() || !usesInteractiveAppBack(context),
              _ => false,
            };
        content = EdgeSwipeBack(
          enabled: swipeBackEnabled,
          onBack: () {
            if (router.canPop()) {
              router.pop();
            } else if (!atHome) {
              onDestinationSelected(widget.backLocation);
            }
          },
          child: content,
        );
        if (isTv) {
          content = Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _handleContentKey,
            child: content,
          );
        }

        // Let side navigation paint behind the bottom inset. Its controls
        // and the page each consume the inset inside their own column.
        if (sizeClass != WindowSizeClass.compact) {
          content = SafeArea(child: content);
        }

        final Widget bodyRow = Row(
          children: <Widget>[
            if (sizeClass != WindowSizeClass.compact)
              AdaptiveNavigation(
                items: items,
                currentLocation: _highlightedDestination,
                onDestinationSelected: onDestinationSelected,
                sizeClass: sizeClass,
                catalogMode: catalogMode,
                onLogoPressed: switchCatalogMode,
                isTv: isTv,
                navFocusNode: _navFocusNode,
              ),
            Expanded(child: content),
          ],
        );

        return PopScope<void>(
          // Only let the system pop (which exits the app) when we are on the
          // home tab with nothing pushed on top. Everywhere else, BACK navigates
          // within the app. Pop a pushed route or return to the parent instead
          // of jumping directly to the Android TV launcher.
          canPop: atHome && !router.canPop(),
          onPopInvokedWithResult: (bool didPop, void result) {
            if (didPop) return;
            if (router.canPop()) {
              router.pop();
            } else if (!atHome) {
              onDestinationSelected(widget.backLocation);
            }
          },
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Theme.of(context).scaffoldBackgroundColor,
            ),
            child: Scaffold(
              backgroundColor: Colors.transparent,
              body: SafeArea(
                bottom: false,
                // Keep content inside the TV-safe (overscan) area so nothing is
                // clipped by the bezel on televisions that still overscan.
                child: isTv
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(
                          AppSpacing.lg,
                          AppSpacing.lg,
                          AppSpacing.xl,
                          AppSpacing.lg,
                        ),
                        child: bodyRow,
                      )
                    : bodyRow,
              ),
              bottomNavigationBar: sizeClass == WindowSizeClass.compact
                  ? AdaptiveNavigation(
                      items: items,
                      currentLocation: _highlightedDestination,
                      onDestinationSelected: onDestinationSelected,
                      sizeClass: sizeClass,
                      catalogMode: catalogMode,
                      onLogoPressed: switchCatalogMode,
                      isTv: isTv,
                    )
                  : null,
            ),
          ),
        );
      },
    );
  }
}

void _showCatalogSwitchBanner(BuildContext context, CatalogMode mode) {
  final OverlayState? overlay = Overlay.maybeOf(context);
  if (overlay == null) return;
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (BuildContext context) => _CatalogSwitchBanner(
      mode: mode,
      onDismissed: () {
        if (entry.mounted) entry.remove();
      },
    ),
  );
  overlay.insert(entry);
}

class _CatalogSwitchBanner extends StatefulWidget {
  const _CatalogSwitchBanner({required this.mode, required this.onDismissed});

  final CatalogMode mode;
  final VoidCallback onDismissed;

  @override
  State<_CatalogSwitchBanner> createState() => _CatalogSwitchBannerState();
}

class _CatalogSwitchBannerState extends State<_CatalogSwitchBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this);
  Timer? _dismissTimer;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _controller
      ..duration = AppAnimations.duration(context, AppAnimations.medium)
      ..reverseDuration = AppAnimations.duration(context, AppAnimations.quick)
      ..forward();
    _dismissTimer = Timer(const Duration(seconds: 3), _dismiss);
  }

  Future<void> _dismiss() async {
    if (!mounted) return;
    try {
      await _controller.reverse().orCancel;
    } on TickerCanceled {
      return;
    }
    if (mounted) widget.onDismissed();
  }

  @override
  void dispose() {
    _dismissTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Animation<double> curved = CurvedAnimation(
      parent: _controller,
      curve: AppAnimations.emphasized,
      reverseCurve: AppAnimations.exit,
    );
    return Positioned(
      top: MediaQuery.paddingOf(context).top + 12,
      left: AppSpacing.lg,
      right: AppSpacing.lg,
      child: Center(
        child: FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, -0.35),
              end: Offset.zero,
            ).animate(curved),
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.96, end: 1).animate(curved),
              child: Material(
                color: Colors.transparent,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: scheme.inverseSurface,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.22),
                        blurRadius: 22,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                    child: Text(
                      context.tf('Switched to {mode}', <String, Object?>{
                        'mode': widget.mode.label,
                      }),
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color: scheme.onInverseSurface,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
