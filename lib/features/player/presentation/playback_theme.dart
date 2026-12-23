import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/app_theme.dart';
import '../../settings/application/settings_state.dart';

class PlaybackTheme extends ConsumerWidget {
  const PlaybackTheme({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (AppThemeMode mode, Color accent) = ref.watch(
      settingsProvider.select(
        (SettingsState settings) => (settings.themeMode, settings.accentColor),
      ),
    );
    final locale =
        ref.watch(settingsProvider.select((s) => s.appLocale)) ??
        View.of(context).platformDispatcher.locale;
    final ThemeData theme = switch ((Theme.brightnessOf(context), mode)) {
      (Brightness.light, _) => AppTheme.light(accent: accent, locale: locale),
      (_, AppThemeMode.oled) => AppTheme.oled(accent: accent, locale: locale),
      _ => AppTheme.dark(accent: accent, locale: locale),
    };
    return Theme(data: theme, child: child);
  }
}
