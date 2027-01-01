import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../app/localization/app_localizations.dart';
import '../../app/theme/app_animations.dart';
import '../../app/theme/app_radius.dart';
import '../../app/theme/app_spacing.dart';
import '../../app/theme/app_theme_extension.dart';
import '../../features/catalog/application/catalog_mode.dart';
import '../widgets/app_logo.dart';
import 'app_breakpoints.dart';
import 'app_navigation_item.dart';

const int _visibleDestinationCount = 3;
const double _railMoreHeightBreakpoint = 550;
const double _sidebarMoreHeightBreakpoint = 490;

bool _matchesLocation(AppNavigationItem item, String location) {
  return location.startsWith(item.path);
}

Future<void> _showMoreDestinations(
  BuildContext context, {
  required List<AppNavigationItem> items,
  required String currentLocation,
  required ValueChanged<String> onDestinationSelected,
  required CatalogMode catalogMode,
  required VoidCallback onSwitchCatalogMode,
}) async {
  final AppNavigationItem? selected =
      await showModalBottomSheet<AppNavigationItem>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        backgroundColor: AppThemeExtension.of(context).surfaceColor,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.all(AppRadius.xxl),
        ),
        clipBehavior: Clip.antiAlias,
        builder: (BuildContext context) {
          return _CloseOnNavigation(
            child: SafeArea(
              top: false,
              left: false,
              right: false,
              child: _MoreDestinationsSheet(
                items: items,
                currentLocation: currentLocation,
                catalogMode: catalogMode,
                onSwitchCatalogMode: onSwitchCatalogMode,
              ),
            ),
          );
        },
      );
  if (selected != null) {
    onDestinationSelected(selected.path);
  }
}

/// Closes a menu above the shell when the page below it changes, for example
/// with the browser's back button.
class _CloseOnNavigation extends StatefulWidget {
  const _CloseOnNavigation({required this.child});

  final Widget child;

  @override
  State<_CloseOnNavigation> createState() => _CloseOnNavigationState();
}

class _CloseOnNavigationState extends State<_CloseOnNavigation> {
  GoRouterDelegate? _delegate;
  Uri? _opened;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_delegate != null) return;
    _delegate = GoRouter.maybeOf(context)?.routerDelegate;
    _opened = _delegate?.state.uri;
    _delegate?.addListener(_close);
  }

  void _close() {
    if (_delegate?.state.uri == _opened) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.of(context).pop();
      }
    });
  }

  @override
  void dispose() {
    _delegate?.removeListener(_close);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class AdaptiveNavigation extends StatelessWidget {
  const AdaptiveNavigation({
    required this.items,
    required this.currentLocation,
    required this.onDestinationSelected,
    required this.sizeClass,
    required this.catalogMode,
    required this.onLogoPressed,
    this.isTv = false,
    this.navFocusNode,
    super.key,
  });

  final List<AppNavigationItem> items;
  final String currentLocation;
  final ValueChanged<String> onDestinationSelected;
  final WindowSizeClass sizeClass;
  final CatalogMode catalogMode;
  final VoidCallback onLogoPressed;
  final bool isTv;
  final FocusNode? navFocusNode;

  int get _selectedIndex {
    final int index = items.indexWhere(
      (AppNavigationItem item) => currentLocation.startsWith(item.path),
    );
    return index < 0 ? 0 : index;
  }

  @override
  Widget build(BuildContext context) {
    final Widget navigation = switch (sizeClass) {
      WindowSizeClass.compact => _BottomNavigation(
        items: items,
        currentLocation: currentLocation,
        onDestinationSelected: onDestinationSelected,
        catalogMode: catalogMode,
        onSwitchCatalogMode: onLogoPressed,
      ),
      WindowSizeClass.medium => _NavigationRail(
        items: items,
        currentLocation: currentLocation,
        selectedIndex: _selectedIndex,
        onDestinationSelected: onDestinationSelected,
        catalogMode: catalogMode,
        onLogoPressed: onLogoPressed,
        isTv: isTv,
      ),
      WindowSizeClass.expanded => _SidebarNavigation(
        items: items,
        currentLocation: currentLocation,
        onDestinationSelected: onDestinationSelected,
        catalogMode: catalogMode,
        onLogoPressed: onLogoPressed,
        isTv: isTv,
        navFocusNode: navFocusNode,
      ),
    };
    if (sizeClass == WindowSizeClass.compact) return navigation;

    final Color surface = AppThemeExtension.of(context).surfaceColor;
    return ColoredBox(
      color: sizeClass == WindowSizeClass.medium
          ? surface
          : Color.lerp(
              Theme.of(context).scaffoldBackgroundColor,
              surface,
              0.55,
            )!,
      child: SafeArea(child: navigation),
    );
  }
}

class _BottomNavigation extends StatelessWidget {
  const _BottomNavigation({
    required this.items,
    required this.currentLocation,
    required this.onDestinationSelected,
    required this.catalogMode,
    required this.onSwitchCatalogMode,
  });

  final List<AppNavigationItem> items;
  final String currentLocation;
  final ValueChanged<String> onDestinationSelected;
  final CatalogMode catalogMode;
  final VoidCallback onSwitchCatalogMode;

  bool _isSelected(AppNavigationItem item) =>
      currentLocation.startsWith(item.path);

  @override
  Widget build(BuildContext context) {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final Color accent = Theme.of(context).colorScheme.primary;
    final List<AppNavigationItem> visibleItems = items
        .take(_visibleDestinationCount)
        .toList(growable: false);
    final List<AppNavigationItem> moreItems = items
        .skip(_visibleDestinationCount)
        .toList(growable: false);
    final int visibleIndex = visibleItems.indexWhere(_isSelected);
    final int selectedIndex = visibleIndex >= 0
        ? visibleIndex
        : visibleItems.length;
    return DecoratedBox(
      decoration: BoxDecoration(color: palette.surfaceColor),
      child: NavigationBar(
        backgroundColor: palette.surfaceColor,
        selectedIndex: selectedIndex,
        indicatorColor: accent.withValues(alpha: 0.11),
        onDestinationSelected: (int index) {
          if (index < visibleItems.length) {
            onDestinationSelected(visibleItems[index].path);
            return;
          }
          _showMoreDestinations(
            context,
            items: moreItems,
            currentLocation: currentLocation,
            onDestinationSelected: onDestinationSelected,
            catalogMode: catalogMode,
            onSwitchCatalogMode: onSwitchCatalogMode,
          );
        },
        destinations: <NavigationDestination>[
          ...visibleItems.map(
            (AppNavigationItem item) => NavigationDestination(
              icon: Icon(item.icon),
              selectedIcon: Icon(item.selectedIcon, color: accent),
              label: context.t(item.labelKey),
            ),
          ),
          NavigationDestination(
            icon: const Icon(Icons.more_horiz_rounded),
            selectedIcon: Icon(Icons.more_horiz_rounded, color: accent),
            label: context.t('More'),
          ),
        ],
      ),
    );
  }
}

class _MoreDestinationsSheet extends StatelessWidget {
  const _MoreDestinationsSheet({
    required this.items,
    required this.currentLocation,
    required this.catalogMode,
    required this.onSwitchCatalogMode,
  });

  final List<AppNavigationItem> items;
  final String currentLocation;
  final CatalogMode catalogMode;
  final VoidCallback onSwitchCatalogMode;

  @override
  Widget build(BuildContext context) {
    final Color accent = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: _CatalogModeSwitchTile(
                catalogMode: catalogMode,
                accent: accent,
                showActionLabel: true,
                onTap: () {
                  Navigator.of(context).pop();
                  onSwitchCatalogMode();
                },
              ),
            ),
            for (final AppNavigationItem item in items)
              _MoreDestinationTile(
                item: item,
                selected: _matchesLocation(item, currentLocation),
                accent: accent,
                onTap: () => Navigator.of(context).pop(item),
              ),
          ],
        ),
      ),
    );
  }
}

class _CatalogModeSwitchTile extends StatelessWidget {
  const _CatalogModeSwitchTile({
    required this.catalogMode,
    required this.accent,
    required this.onTap,
    this.showActionLabel = false,
  });

  final CatalogMode catalogMode;
  final Color accent;
  final VoidCallback onTap;
  final bool showActionLabel;

  @override
  Widget build(BuildContext context) {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    final String label = context.t('Switch Catalog Mode');
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        value: catalogMode.label,
        onTap: onTap,
        child: ExcludeSemantics(
          child: Material(
            color: palette.surfaceSoftColor,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(9),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(9),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 11,
                ),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.swap_horiz_rounded, color: accent, size: 21),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (showActionLabel)
                            Text(
                              label,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                          Text(
                            catalogMode.label,
                            overflow: TextOverflow.ellipsis,
                            style: showActionLabel
                                ? Theme.of(context).textTheme.labelMedium
                                : Theme.of(context).textTheme.labelLarge,
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.unfold_more_rounded,
                      color: palette.textMutedColor,
                      size: 16,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MoreDestinationTile extends StatelessWidget {
  const _MoreDestinationTile({
    required this.item,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final AppNavigationItem item;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        selectedTileColor: accent.withValues(alpha: 0.09),
        minLeadingWidth: 24,
        leading: Icon(selected ? item.selectedIcon : item.icon, size: 21),
        title: Text(context.t(item.labelKey)),
        selected: selected,
        selectedColor: accent,
        trailing: selected
            ? Icon(Icons.check_rounded, size: 18, color: accent)
            : null,
        onTap: onTap,
      ),
    );
  }
}

class _NavigationRail extends StatelessWidget {
  const _NavigationRail({
    required this.items,
    required this.currentLocation,
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.catalogMode,
    required this.onLogoPressed,
    this.isTv = false,
  });

  final List<AppNavigationItem> items;
  final String currentLocation;
  final int selectedIndex;
  final ValueChanged<String> onDestinationSelected;
  final CatalogMode catalogMode;
  final VoidCallback onLogoPressed;
  final bool isTv;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // Keep every TV destination directly reachable with the D-pad instead
        // of collapsing destinations into a modal sheet.
        final bool useMore =
            !isTv && constraints.maxHeight < _railMoreHeightBreakpoint;
        final List<AppNavigationItem> visibleItems = useMore
            ? items.take(_visibleDestinationCount).toList(growable: false)
            : items;
        final List<AppNavigationItem> moreItems = useMore
            ? items.skip(_visibleDestinationCount).toList(growable: false)
            : const <AppNavigationItem>[];
        final bool moreSelected = moreItems.any(
          (AppNavigationItem item) => _matchesLocation(item, currentLocation),
        );
        final int visibleSelectedIndex = visibleItems.indexWhere(
          (AppNavigationItem item) => _matchesLocation(item, currentLocation),
        );
        final int railSelectedIndex = moreSelected
            ? visibleItems.length
            : visibleSelectedIndex >= 0
            ? visibleSelectedIndex
            : selectedIndex.clamp(0, visibleItems.length - 1);

        return SizedBox(
          width: 76,
          child: NavigationRail(
            scrollable: true,
            leading: Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xl),
              child: AppLogo(compact: true, onPressed: onLogoPressed),
            ),
            selectedIndex: railSelectedIndex,
            labelType: NavigationRailLabelType.none,
            groupAlignment: -0.75,
            onDestinationSelected: (int index) {
              if (useMore && index == visibleItems.length) {
                _showMoreDestinations(
                  context,
                  items: moreItems,
                  currentLocation: currentLocation,
                  onDestinationSelected: onDestinationSelected,
                  catalogMode: catalogMode,
                  onSwitchCatalogMode: onLogoPressed,
                );
                return;
              }
              onDestinationSelected(visibleItems[index].path);
            },
            destinations: <NavigationRailDestination>[
              ...visibleItems.map(
                (AppNavigationItem item) => NavigationRailDestination(
                  icon: Tooltip(
                    message: context.t(item.labelKey),
                    child: Icon(item.icon),
                  ),
                  selectedIcon: Icon(item.selectedIcon),
                  label: Text(context.t(item.labelKey)),
                ),
              ),
              if (useMore)
                NavigationRailDestination(
                  icon: Tooltip(
                    message: context.t('More'),
                    child: const Icon(Icons.more_horiz_rounded),
                  ),
                  selectedIcon: const Icon(Icons.more_rounded),
                  label: Text(context.t('More')),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _SidebarNavigation extends StatelessWidget {
  const _SidebarNavigation({
    required this.items,
    required this.currentLocation,
    required this.onDestinationSelected,
    required this.catalogMode,
    required this.onLogoPressed,
    this.isTv = false,
    this.navFocusNode,
  });

  final List<AppNavigationItem> items;
  final String currentLocation;
  final ValueChanged<String> onDestinationSelected;
  final CatalogMode catalogMode;
  final VoidCallback onLogoPressed;
  final bool isTv;
  final FocusNode? navFocusNode;

  @override
  Widget build(BuildContext context) {
    final Color accent = Theme.of(context).colorScheme.primary;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double contentHeight =
            constraints.maxHeight - (AppSpacing.lg * 4);
        // On TV keep every destination visible so it is directly D-pad
        // reachable instead of hidden behind a modal "More" sheet.
        final bool useMore =
            !isTv && contentHeight < _sidebarMoreHeightBreakpoint;
        final List<AppNavigationItem> visibleItems = useMore
            ? items.take(_visibleDestinationCount).toList(growable: false)
            : items;
        final List<AppNavigationItem> moreItems = useMore
            ? items.skip(_visibleDestinationCount).toList(growable: false)
            : const <AppNavigationItem>[];
        final bool moreSelected = moreItems.any(
          (AppNavigationItem item) => _matchesLocation(item, currentLocation),
        );
        // On TV, give the remote an initial anchor: focus the current
        // destination (or the first one) so the D-pad has somewhere to start.
        final int selectedItemIndex = visibleItems.indexWhere(
          (AppNavigationItem item) => _matchesLocation(item, currentLocation),
        );
        final int autofocusIndex = isTv
            ? (selectedItemIndex < 0 ? 0 : selectedItemIndex)
            : -1;

        Widget destination(AppNavigationItem item) {
          final int index = visibleItems.indexOf(item);
          return _SidebarButton(
            item: item,
            selected: _matchesLocation(item, currentLocation),
            accent: accent,
            autofocus: index == autofocusIndex,
            focusNode: index == autofocusIndex ? navFocusNode : null,
            onTap: () => onDestinationSelected(item.path),
          );
        }

        bool utility(AppNavigationItem item) =>
            item.labelKey == 'Profile' || item.labelKey == 'Settings';
        final utilities = visibleItems.where(utility);
        return Container(
          width: isTv ? 224 : 192,
          padding: const EdgeInsets.fromLTRB(12, 20, 12, 16),
          child: CustomScrollView(
            slivers: <Widget>[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(6, 0, 0, 28),
                  child: AppLogo(
                    taglineOverride: catalogMode.label,
                    onPressed: onLogoPressed,
                  ),
                ),
              ),
              SliverList.list(
                children: <Widget>[
                  for (final item in visibleItems.where(
                    (item) => !utility(item),
                  ))
                    destination(item),
                  if (useMore)
                    _SidebarMoreButton(
                      selected: moreSelected,
                      accent: accent,
                      onTap: () => _showMoreDestinations(
                        context,
                        items: moreItems,
                        currentLocation: currentLocation,
                        onDestinationSelected: onDestinationSelected,
                        catalogMode: catalogMode,
                        onSwitchCatalogMode: onLogoPressed,
                      ),
                    ),
                ],
              ),
              if (utilities.isNotEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const SizedBox(height: 8),
                        for (final item in utilities) destination(item),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _SidebarMoreButton extends StatelessWidget {
  const _SidebarMoreButton({
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    return Tooltip(
      message: context.t('More'),
      child: InkWell(
        borderRadius: AppRadius.all(AppRadius.lg),
        onTap: onTap,
        child: AnimatedContainer(
          duration: AppAnimations.duration(context, AppAnimations.quick),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.md,
          ),
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: 0.14)
                : Colors.transparent,
            borderRadius: AppRadius.all(AppRadius.lg),
            border: Border.all(
              color: selected
                  ? accent.withValues(alpha: 0.22)
                  : Colors.transparent,
            ),
          ),
          child: Row(
            children: <Widget>[
              Icon(
                selected ? Icons.more_rounded : Icons.more_horiz_rounded,
                color: selected ? accent : palette.textSecondaryColor,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  context.t('More'),
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: selected ? accent : palette.textSecondaryColor,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SidebarButton extends StatelessWidget {
  const _SidebarButton({
    required this.item,
    required this.selected,
    required this.accent,
    required this.onTap,
    this.autofocus = false,
    this.focusNode,
  });

  final AppNavigationItem item;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final AppThemeExtension palette = AppThemeExtension.of(context);
    return Semantics(
      selected: selected,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 3),
        child: Material(
          color: selected ? accent.withValues(alpha: 0.10) : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          child: InkWell(
            autofocus: autofocus,
            focusNode: focusNode,
            onTap: onTap,
            focusColor: accent.withValues(alpha: 0.28),
            borderRadius: BorderRadius.circular(6),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 3,
                    height: 18,
                    decoration: BoxDecoration(
                      color: selected ? accent : Colors.transparent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 11),
                  Icon(
                    selected ? item.selectedIcon : item.icon,
                    size: 20,
                    color: selected ? accent : palette.textSecondaryColor,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      context.t(item.labelKey),
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color: selected
                            ? palette.textPrimaryColor
                            : palette.textSecondaryColor,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
