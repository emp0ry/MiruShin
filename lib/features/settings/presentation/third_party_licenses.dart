import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/platform/url_opener.dart';

typedef LicenseIndex = Map<String, List<LicenseEntry>>;

/// Read the registry only when the page opens. Retain every notice, including
/// shared entries and multiple licenses for the same package. Defer paragraph
/// expansion until a package is selected.
Future<LicenseIndex> indexLicenses(Stream<LicenseEntry> source) async {
  final entries = <String, List<LicenseEntry>>{};
  await for (final entry in source) {
    final names = entry.packages.toSet();
    if (names.isEmpty) names.add('MiruShin');
    for (final name in names) {
      entries.putIfAbsent(name, () => []).add(entry);
    }
  }
  final names = entries.keys.toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return {for (final key in names) key: entries[key]!};
}

class ThirdPartyLicenses extends StatefulWidget {
  const ThirdPartyLicenses({this.package, super.key});
  final String? package;
  @override
  State<ThirdPartyLicenses> createState() => _ThirdPartyLicensesState();
}

class _ThirdPartyLicensesState extends State<ThirdPartyLicenses> {
  late Future<LicenseIndex> _licenses = indexLicenses(LicenseRegistry.licenses);
  final _search = TextEditingController();
  final _scroll = ScrollController();
  String _query = '';

  void _filter(String value) {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _query = value.toLowerCase().trim());
  }

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final package = widget.package;
    if (package != null) {
      return FutureBuilder<LicenseIndex>(
        future: _licenses,
        builder: (context, snapshot) {
          final entries = snapshot.data?[package];
          if (entries != null) return _LicenseDetail(package, entries);
          return Scaffold(
            appBar: AppBar(
              leading: BackButton(
                onPressed: () => goBackOrGo(context, AppRoutes.licenses),
              ),
              title: Text(context.t('Third-party licenses')),
            ),
            body: Center(
              child: snapshot.connectionState == ConnectionState.done
                  ? Text(context.t('No matching packages'))
                  : const CircularProgressIndicator(),
            ),
          );
        },
      );
    }
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(
          onPressed: () => goBackOrGo(context, AppRoutes.settingsApp),
        ),
        title: Text(context.t('Third-party licenses')),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: FutureBuilder<LicenseIndex>(
              future: _licenses,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(
                    child: FilledButton(
                      onPressed: () => setState(
                        () =>
                            _licenses = indexLicenses(LicenseRegistry.licenses),
                      ),
                      child: Text(context.t('Retry')),
                    ),
                  );
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final licenses = snapshot.data!;
                final names = licenses.keys
                    .where((name) => name.toLowerCase().contains(_query))
                    .toList();
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.code_rounded,
                                color: theme.colorScheme.primary,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'MiruShin ${AppConstants.appVersion}',
                                  style: theme.textTheme.titleMedium,
                                ),
                              ),
                              TextButton(
                                onPressed: () => openExternalUrl(
                                  'https://mirushin.emp0ry.com/licenses',
                                ),
                                child: Text(context.t('Notices')),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: _search,
                            onChanged: _filter,
                            decoration: InputDecoration(
                              hintText: context.t('Search packages'),
                              prefixIcon: const Icon(Icons.search_rounded),
                              suffixIcon: _search.text.isEmpty
                                  ? null
                                  : IconButton(
                                      tooltip: context.t('Clear'),
                                      onPressed: () {
                                        _search.clear();
                                        _filter('');
                                      },
                                      icon: const Icon(Icons.close),
                                    ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          Row(
                            children: [
                              Text(
                                context.t('Packages'),
                                style: theme.textTheme.titleSmall,
                              ),
                              const Spacer(),
                              Text(
                                '${names.length} / ${licenses.length}',
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: theme.colorScheme.primary,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (names.isEmpty)
                      Expanded(
                        child: Center(
                          child: Text(context.t('No matching packages')),
                        ),
                      )
                    else
                      Expanded(
                        child: ListView.separated(
                          controller: _scroll,
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                          itemCount: names.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final name = names[index];
                            return ListTile(
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 4,
                              ),
                              leading: Container(
                                width: 38,
                                height: 38,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: theme.colorScheme.primary.withValues(
                                    alpha: .1,
                                  ),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Text(
                                  name.isEmpty
                                      ? '#'
                                      : name.characters.first.toUpperCase(),
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                              ),
                              title: Text(name),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => context.push(
                                Uri(
                                  path: AppRoutes.licenses,
                                  queryParameters: {'package': name},
                                ).toString(),
                              ),
                            );
                          },
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _LicenseDetail extends StatelessWidget {
  const _LicenseDetail(this.name, this.entries);
  final String name;
  final List<LicenseEntry> entries;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(
          onPressed: () => goBackOrGo(context, AppRoutes.licenses),
        ),
        title: Text(name),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: SelectionArea(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(22, 14, 22, 40),
                itemCount: entries.length,
                separatorBuilder: (_, _) => const Divider(height: 44),
                itemBuilder: (context, i) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '${context.t("License")}  ${i + 1} / ${entries.length}',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: 16),
                    for (final paragraph in entries[i].paragraphs)
                      Padding(
                        padding: EdgeInsets.only(
                          left: paragraph.indent.clamp(0, 6) * 10.0,
                          bottom: 12,
                        ),
                        child: Text(
                          paragraph.text,
                          textAlign:
                              paragraph.indent ==
                                  LicenseParagraph.centeredIndent
                              ? TextAlign.center
                              : TextAlign.start,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            height: 1.55,
                          ),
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
