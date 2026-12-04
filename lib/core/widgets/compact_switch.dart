import 'package:flutter/material.dart';

import '../../app/theme/app_animations.dart';

/// A compact visual switch with an independent, 48 dp interaction target.
class CompactSwitch extends StatefulWidget {
  const CompactSwitch({
    required this.value,
    required this.onChanged,
    this.semanticLabel,
    super.key,
  });

  static const trackKey = ValueKey<String>('compact-switch-track');

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? semanticLabel;

  @override
  State<CompactSwitch> createState() => _CompactSwitchState();
}

class _CompactSwitchState extends State<CompactSwitch> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final change = widget.onChanged;
    final value = widget.value;
    final VoidCallback? toggle = change == null ? null : () => change(!value);
    return Semantics(
      label: widget.semanticLabel,
      toggled: value,
      enabled: change != null,
      onTap: toggle,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: toggle,
          excludeFromSemantics: true,
          customBorder: const StadiumBorder(),
          hoverColor: Colors.transparent,
          highlightColor: Colors.transparent,
          splashFactory: NoSplash.splashFactory,
          onHighlightChanged: (pressed) => setState(() => _pressed = pressed),
          child: SizedBox.square(
            dimension: 48,
            child: Center(
              child: AnimatedScale(
                duration: AppAnimations.duration(context, AppAnimations.quick),
                scale: _pressed && change != null ? .94 : 1,
                child: _SwitchTrack(value: value, enabled: change != null),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class CompactSwitchTile extends StatelessWidget {
  const CompactSwitchTile({
    required this.value,
    required this.onChanged,
    required this.title,
    this.subtitle,
    this.secondary,
    this.contentPadding,
    super.key,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Widget title;
  final Widget? subtitle;
  final Widget? secondary;
  final EdgeInsetsGeometry? contentPadding;

  @override
  Widget build(BuildContext context) {
    final change = onChanged;
    return MergeSemantics(
      child: Semantics(
        toggled: value,
        enabled: change != null,
        child: ListTile(
          enabled: change != null,
          onTap: change == null ? null : () => change(!value),
          contentPadding: contentPadding,
          leading: secondary,
          title: title,
          subtitle: subtitle,
          trailing: SizedBox(
            width: 48,
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: _SwitchTrack(value: value, enabled: change != null),
            ),
          ),
        ),
      ),
    );
  }
}

class _SwitchTrack extends StatelessWidget {
  const _SwitchTrack({required this.value, required this.enabled});

  final bool value;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final motion = AppAnimations.duration(context, AppAnimations.quick);
    final track = value ? colors.primary : colors.outlineVariant;
    final thumb = value ? colors.onPrimary : colors.onSurfaceVariant;
    return AnimatedContainer(
      key: CompactSwitch.trackKey,
      duration: motion,
      width: 38,
      height: 22,
      padding: const EdgeInsets.all(3),
      decoration: ShapeDecoration(
        color: enabled
            ? track
            : Color.alphaBlend(
                track.withValues(alpha: .35),
                colors.surfaceContainerHigh,
              ),
        shape: const StadiumBorder(),
      ),
      child: AnimatedAlign(
        alignment: value
            ? AlignmentDirectional.centerEnd
            : AlignmentDirectional.centerStart,
        duration: motion,
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: motion,
          width: 16,
          height: 16,
          decoration: ShapeDecoration(
            color: enabled ? thumb : colors.onSurface.withValues(alpha: .35),
            shape: const CircleBorder(),
          ),
        ),
      ),
    );
  }
}
