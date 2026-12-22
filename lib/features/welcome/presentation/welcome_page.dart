import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_radius.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/widgets/app_logo.dart';
import '../../catalog/application/catalog_mode.dart';
import '../../profile/application/anilist_user_settings_provider.dart';
import '../../settings/application/settings_state.dart';
import '../../tracking/presentation/anilist_login_flow.dart';
import '../application/welcome_prompt.dart';

class WelcomePage extends ConsumerStatefulWidget {
  const WelcomePage({super.key});

  @override
  ConsumerState<WelcomePage> createState() => _WelcomePageState();
}

class _WelcomePageState extends ConsumerState<WelcomePage> {
  static const _languages = [
    (Locale('en'), 'English'),
    (Locale('ru'), 'Русский'),
    (Locale('ja'), '日本語'),
  ];

  // The same title in each language says more than the names alone.
  static const _titleLanguages = [
    ('ENGLISH', 'English', 'Attack on Titan'),
    ('ROMAJI', 'Romaji', 'Shingeki no Kyojin'),
    ('NATIVE', '日本語', '進撃の巨人'),
    ('RUSSIAN', 'Русский', 'Атака титанов'),
  ];

  Locale? _language;
  String? _titleLanguage;
  bool _leaving = false;

  Future<void> _setLanguage(Locale language) async {
    _language = language;
    final settings = ref.read(settingsProvider.notifier);
    // Saved settings may still be loading and would replace the choice.
    await settings.ready;
    if (mounted) settings.setAppLocale(language);
  }

  Future<void> _setTitleLanguage(String language) async {
    _titleLanguage = language;
    final settings = ref.read(settingsProvider.notifier);
    await settings.ready;
    if (mounted) settings.setAniListTitleLanguage(language);
  }

  Future<void> _signIn() async {
    await loginAniList(context, ref);
    if (!mounted || !ref.read(settingsProvider).hasAniListSession) return;
    // Signing in opens the account's own workspace with its own language.
    if (_language case final Locale language) {
      ref.read(settingsProvider.notifier).setAppLocale(language);
    }
    if (_titleLanguage case final String language) {
      await ref
          .read(aniListUserSettingsProvider.notifier)
          .preferTitleLanguage(language);
      if (!mounted) return;
    }
    await _leave();
  }

  // Suggested by the app language until the user picks one.
  String _shownTitleLanguage(String saved) =>
      _titleLanguage ??
      (saved != 'ROMAJI'
          ? saved
          : switch (Localizations.localeOf(context).languageCode) {
              'ru' => 'RUSSIAN',
              'ja' => 'NATIVE',
              _ => saved,
            });

  Future<void> _continueAsGuest() async {
    final settings = ref.read(settingsProvider.notifier);
    await settings.ready;
    if (!mounted) return;
    settings.setAniListTitleLanguage(
      _shownTitleLanguage(ref.read(settingsProvider).anilistTitleLanguage),
    );
    await _leave();
  }

  Future<void> _leave() async {
    if (_leaving) return;
    _leaving = true;
    await finishWelcome();
    if (mounted) context.go(AppRoutes.board);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final anime = ref.watch(catalogModeProvider) == CatalogMode.anilist;
    final language = Localizations.localeOf(context).languageCode;
    final titleLanguage = _shownTitleLanguage(
      ref.watch(
        settingsProvider.select((settings) => settings.anilistTitleLanguage),
      ),
    );
    return Scaffold(
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.center,
            colors: [
              // Opaque, or the blend with the page color darkens the top edge.
              Color.alphaBlend(
                theme.colorScheme.primary.withValues(alpha: 0.24),
                theme.scaffoldBackgroundColor,
              ),
              theme.scaffoldBackgroundColor,
            ],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(AppSpacing.xl),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Center(child: AppLogo()),
                    const SizedBox(height: AppSpacing.xxl),
                    _Label(context.t('App language')),
                    Row(
                      children: [
                        for (final (index, (locale, name))
                            in _languages.indexed) ...[
                          if (index > 0) const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: _Choice(
                              key: ValueKey(
                                'welcome-language-${locale.languageCode}',
                              ),
                              label: name,
                              selected: language == locale.languageCode,
                              onTap: () => _setLanguage(locale),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: AppSpacing.xl),
                    _Label(context.t('What do you watch?')),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (mode, label, icon) in const [
                            (
                              CatalogMode.anilist,
                              'Anime and manga',
                              Icons.auto_awesome_rounded,
                            ),
                            (
                              CatalogMode.tmdb,
                              'Movies and TV shows',
                              Icons.movie_outlined,
                            ),
                          ]) ...[
                            if (mode == CatalogMode.tmdb)
                              const SizedBox(width: AppSpacing.sm),
                            Expanded(
                              child: _Choice(
                                key: ValueKey('welcome-mode-${mode.name}'),
                                label: context.t(label),
                                icon: icon,
                                selected:
                                    anime == (mode == CatalogMode.anilist),
                                onTap: () => ref
                                    .read(catalogModeProvider.notifier)
                                    .setMode(mode),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (anime) ...[
                      const SizedBox(height: AppSpacing.xl),
                      _Label(context.t('Title language')),
                      for (var row = 0; row < _titleLanguages.length; row += 2)
                        Padding(
                          padding: EdgeInsets.only(
                            top: row == 0 ? 0 : AppSpacing.sm,
                          ),
                          child: IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final (index, (value, name, example))
                                    in _titleLanguages
                                        .sublist(row, row + 2)
                                        .indexed) ...[
                                  if (index > 0)
                                    const SizedBox(width: AppSpacing.sm),
                                  Expanded(
                                    child: _Choice(
                                      key: ValueKey('welcome-titles-$value'),
                                      label: name,
                                      detail: example,
                                      selected: titleLanguage == value,
                                      onTap: () => _setTitleLanguage(value),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                    ],
                    const SizedBox(height: AppSpacing.xxl),
                    if (anime) ...[
                      FilledButton(
                        key: const ValueKey('welcome-sign-in'),
                        style: _buttonStyle,
                        onPressed: _signIn,
                        child: Text(context.t('Sign in with AniList')),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      TextButton(
                        key: const ValueKey('welcome-guest'),
                        style: _buttonStyle,
                        onPressed: _continueAsGuest,
                        child: Text(context.t('Continue as guest')),
                      ),
                    ] else
                      FilledButton(
                        key: const ValueKey('welcome-guest'),
                        style: _buttonStyle,
                        onPressed: _continueAsGuest,
                        child: Text(context.t('Get started')),
                      ),
                    const SizedBox(height: AppSpacing.md),
                    Text(
                      context.t('You can change this later in Settings.'),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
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

final ButtonStyle _buttonStyle = ButtonStyle(
  minimumSize: const WidgetStatePropertyAll(Size.fromHeight(50)),
);

class _Label extends StatelessWidget {
  const _Label(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.sm),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.detail,
    super.key,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = selected ? colors.primary : colors.onSurface;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected
            ? colors.primary.withValues(alpha: 0.14)
            : colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.all(AppRadius.md),
          side: BorderSide(
            color: selected ? colors.primary : colors.outlineVariant,
            width: selected ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: icon == null ? 48 : 104),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 30, color: foreground),
                    const SizedBox(height: AppSpacing.sm),
                  ],
                  Text(
                    label,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: foreground,
                    ),
                  ),
                  if (detail case final String detail)
                    Text(
                      detail,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
