import 'package:flutter/material.dart';

import '../../../../app/localization/app_localizations.dart';
import '../../../../core/icons/mingcute_icons.dart';

class ProfileActionButton extends StatelessWidget {
  const ProfileActionButton({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onTap,
    this.compact = false,
    super.key,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: compact,
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon),
      title: Text(context.t(title)),
      subtitle: Text(context.t(subtitle)),
      trailing: const Icon(MingCuteIcons.right, size: 18),
      onTap: onTap,
    );
  }
}
