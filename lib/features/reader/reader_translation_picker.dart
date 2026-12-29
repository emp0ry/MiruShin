import 'package:flutter/material.dart';

import '../../app/localization/app_localizations.dart';
import '../../app/theme/app_radius.dart';
import '../../app/theme/app_spacing.dart';
import '../../app/theme/app_theme_extension.dart';

import 'reader_translations.dart';

export 'reader_translations.dart';

const _all = (language: '*', team: '*');

String _language(BuildContext context, String code) {
  final key = switch (code.trim().toLowerCase().replaceAll('_', '-')) {
    '*' => 'All languages',
    '' => 'Unspecified',
    'ru' || 'rus' || 'russian' => 'Russian',
    'en' || 'eng' || 'english' => 'English',
    'ja' || 'jpn' || 'japanese' => 'Japanese',
    'es' || 'spa' => 'Spanish',
    'es-mx' => 'Spanish (Mexico)',
    'pt' || 'por' => 'Portuguese',
    'pt-br' => 'Portuguese (BR)',
    'ko' || 'kor' => 'Korean',
    'zh' || 'zho' => 'Chinese',
    'zh-tw' => 'Chinese (Taiwan)',
    'fr' || 'fra' => 'French',
    'de' || 'deu' => 'German',
    'it' || 'ita' => 'Italian',
    'th' => 'Thai',
    'vi' => 'Vietnamese',
    'ar' => 'Arabic',
    'id' => 'Indonesian',
    'tr' => 'Turkish',
    'pl' => 'Polish',
    'hi' => 'Hindi',
    _ => null,
  };
  return key == null ? code : context.t(key);
}

String _team(BuildContext context, String team) => switch (team) {
  '*' => context.t('All translations'),
  '' => context.t('Unspecified'),
  _ => team,
};

String readerTranslationLabel(BuildContext context, ReaderTranslation choice) {
  final language = _language(context, choice.language);
  if (choice.team.isEmpty || choice == _all) return language;
  final team = _team(context, choice.team);
  return choice.language.isEmpty ? team : '$language · $team';
}

class ReaderTranslationButton extends StatelessWidget {
  const ReaderTranslationButton({
    super.key,
    required this.current,
    required this.onPressed,
  });

  final ReaderTranslation? current;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final choice = current;
    final label = choice == null
        ? context.t('Language and translation')
        : readerTranslationLabel(context, choice);
    return Tooltip(
      message: label,
      child: FilledButton.tonal(
        onPressed: onPressed,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.translate_rounded, size: 18),
            const SizedBox(width: AppSpacing.sm),
            Flexible(
              child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: AppSpacing.xs),
            const Icon(Icons.expand_more_rounded, size: 18),
          ],
        ),
      ),
    );
  }
}

/// Each key represents one source translation. Optional '*' totals can account
/// for chapters shared between teams. Only Apply commits a selection.
Future<ReaderTranslation?> chooseReaderTranslation(
  BuildContext context, {
  required Map<ReaderTranslation, int> options,
  required ReaderTranslation? current,
}) async {
  final groups = <String, List<ReaderTranslation>>{};
  for (final option in options.keys) {
    if (option.language == '*' || option.team == '*') continue;
    (groups[option.language] ??= []).add(option);
  }
  if (groups.isEmpty) return null;

  ReaderTranslation forLanguage(String language) {
    return groups[language]?.singleOrNull ?? (language: language, team: '*');
  }

  var selected = groups.length == 1 ? forLanguage(groups.keys.first) : _all;
  if (current != null && groups.containsKey(current.language)) {
    if (current.team == '*') {
      selected = forLanguage(current.language);
    } else if (options.containsKey(current)) {
      selected = current;
    }
  }
  final totals = <String, int>{};
  for (final entry in groups.entries) {
    totals[entry.key] =
        options[(language: entry.key, team: '*')] ??
        entry.value.fold<int>(0, (sum, key) => sum + options[key]!);
  }
  totals['*'] =
      options[_all] ?? totals.values.fold<int>(0, (sum, n) => sum + n);

  return showModalBottomSheet<ReaderTranslation>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black54,
    elevation: 0,
    showDragHandle: false,
    builder: (_) => StatefulBuilder(
      builder: (context, update) {
        final palette = AppThemeExtension.of(context);
        final theme = Theme.of(context);
        final teams = groups[selected.language] ?? const <ReaderTranslation>[];
        final count = options[selected] ?? totals[selected.language]!;
        Widget choice(String label, ReaderTranslation option, bool active) =>
            ChoiceChip(
              label: Text(
                label,
                softWrap: true,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              tooltip: label,
              selected: active,
              onSelected: (value) {
                if (value) update(() => selected = option);
              },
            );
        Widget section(String title, List<Widget> choices) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: AppSpacing.lg),
            Text(title, style: theme.textTheme.labelMedium),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: choices,
            ),
          ],
        );
        final languages = [if (groups.length > 1) '*', ...groups.keys];
        final translations = [
          if (teams.length > 1) forLanguage(selected.language),
          ...teams,
        ];
        final filters = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            section(context.t('Language'), [
              for (final code in languages)
                choice(
                  _language(context, code),
                  forLanguage(code),
                  code == selected.language,
                ),
            ]),
            if (translations.any((item) => item.team.isNotEmpty))
              section(context.t('Translation'), [
                for (final option in translations)
                  choice(
                    _team(context, option.team),
                    option,
                    option == selected,
                  ),
              ]),
          ],
        );
        final compact = MediaQuery.sizeOf(context).height < 480;
        return SafeArea(
          top: false,
          child: Container(
            constraints: BoxConstraints(
              maxHeight:
                  MediaQuery.sizeOf(context).height * (compact ? .96 : .88),
            ),
            margin: EdgeInsets.all(compact ? AppSpacing.sm : AppSpacing.md),
            padding: EdgeInsets.all(compact ? AppSpacing.sm : AppSpacing.lg),
            decoration: BoxDecoration(
              color: palette.surfaceColor,
              borderRadius: AppRadius.all(AppRadius.xxl),
              border: Border.all(color: palette.borderColor),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.translate_rounded),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Text(
                        context.t('Language and translation'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).closeButtonTooltip,
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                Flexible(child: SingleChildScrollView(child: filters)),
                const SizedBox(height: AppSpacing.md),
                Text(
                  context.tf(
                    count == 1 ? '{count} chapter' : '{count} chapters',
                    {'count': count},
                  ),
                  style: theme.textTheme.labelMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpacing.sm),
                FilledButton.icon(
                  onPressed: () => Navigator.pop(context, selected),
                  icon: const Icon(Icons.check_rounded),
                  label: Text(context.t('Apply')),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
