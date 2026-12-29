import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_fonts.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/content/distribution_profile.dart';
import '../../../core/diagnostics/app_log.dart';
import '../../../core/diagnostics/app_log_file_stub.dart'
    if (dart.library.io) '../../../core/diagnostics/app_log_file_io.dart';
import '../../../core/platform/url_opener.dart';
import '../../profile/application/anilist_profile_export.dart';

/// A console for errors and events. It reads the log and changes nothing else.
class AppLogPage extends StatefulWidget {
  const AppLogPage({this.log, this.openUrl = openExternalUrl, super.key});

  final AppLog? log;
  final Future<bool> Function(String url) openUrl;

  @override
  State<AppLogPage> createState() => _AppLogPageState();
}

class _AppLogPageState extends State<AppLogPage> {
  late final AppLog _log = widget.log ?? AppLog.instance;
  final _scroll = ScrollController();
  final _expanded = <DateTime>{};
  late List<AppLogEntry> _shown = _log.entries;
  bool _previous = false;
  bool _errorsOnly = false;
  bool _behind = false;
  bool _copied = false;
  Timer? _refresh;
  Timer? _copiedReset;

  @override
  void initState() {
    super.initState();
    _log.addListener(_changed);
    _scroll.addListener(_scrolled);
  }

  @override
  void dispose() {
    _refresh?.cancel();
    _copiedReset?.cancel();
    _log.removeListener(_changed);
    _scroll.dispose();
    super.dispose();
  }

  bool get _atEnd => !_scroll.hasClients || _scroll.offset < 24;

  // An error can arrive while a frame is being built, so update after it.
  void _changed() => _refresh ??= Timer(const Duration(milliseconds: 250), () {
    _refresh = null;
    if (!mounted) return;
    // Keep the lines still while the user reads older ones.
    setState(() => _atEnd ? _catchUp() : _behind = true);
  });

  void _scrolled() {
    if (_behind && _atEnd) setState(_catchUp);
  }

  void _catchUp() {
    _shown = _log.entries;
    _behind = false;
    if (_log.previous.isEmpty) _previous = false;
  }

  List<AppLogEntry> get _visible => [
    for (final entry in _previous ? _log.previous : _shown)
      if (!_errorsOnly || entry.level != AppLogLevel.info) entry,
  ];

  /// The report starts with the facts that every bug report needs.
  String get _report => [
    'MiruShin ${AppConstants.appVersion} · '
        '${DistributionProfile.current.name}',
    appLogSystem,
    '',
    ..._visible,
  ].join('\n');

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _report));
    if (!mounted) return;
    setState(() => _copied = true);
    _copiedReset?.cancel();
    _copiedReset = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  void _clear() {
    _log.clear();
    setState(_catchUp);
  }

  Future<void> _reportBug() async {
    final body = [
      '### ${context.t('What happened?')}',
      '',
      '',
      '### ${context.t('App log')}',
      '',
      '<!-- ${context.t('Paste the log here. It is already copied.')} -->',
      '```',
      '',
      '```',
    ].join('\n');
    await _copy();
    final url = Uri.https('github.com', '/emp0ry/MiruShin/issues/new', {
      'body': body,
    }).toString();
    if (!await widget.openUrl(url) && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: SelectableText('https://github.com/emp0ry/MiruShin/issues'),
        ),
      );
    }
  }

  Future<void> _save() => saveLibraryExportPayload(
    context,
    LibraryExportPayload(
      filename: 'mirushin-log_${DateTime.now().millisecondsSinceEpoch}.txt',
      bytes: utf8.encode(_report),
      mimeType: 'text/plain',
      fileExtension: 'txt',
      shareText: context.t('App log'),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final entries = _visible;
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(
          onPressed: () => goBackOrGo(context, AppRoutes.settingsData),
        ),
        title: Text(context.t('App log')),
        actions: [
          PopupMenuButton<VoidCallback>(
            tooltip: context.t('More'),
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              PopupMenuItem(
                value: _save,
                enabled: entries.isNotEmpty,
                child: Text(context.t('Save to file')),
              ),
              PopupMenuItem(value: _clear, child: Text(context.t('Clear log'))),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (_log.previous.isNotEmpty)
                        SegmentedButton<bool>(
                          showSelectedIcon: false,
                          segments: [
                            ButtonSegment(
                              value: false,
                              label: Text(context.t('This launch')),
                            ),
                            ButtonSegment(
                              value: true,
                              label: Text(context.t('Last launch')),
                            ),
                          ],
                          selected: {_previous},
                          onSelectionChanged: (value) =>
                              setState(() => _previous = value.single),
                        ),
                      FilterChip(
                        label: Text(context.t('Problems only')),
                        selected: _errorsOnly,
                        onSelected: (value) =>
                            setState(() => _errorsOnly = value),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: Material(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(16),
                      clipBehavior: Clip.antiAlias,
                      child: entries.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  context.t(
                                    _errorsOnly
                                        ? 'No problems found.'
                                        : 'The log is empty.',
                                  ),
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodyMedium,
                                ),
                              ),
                            )
                          : Stack(
                              children: [
                                // A short log starts at the top.
                                Align(
                                  alignment: Alignment.topCenter,
                                  child: SelectionArea(
                                    child: ListView.builder(
                                      key: ValueKey((_previous, _errorsOnly)),
                                      controller: _scroll,
                                      // The newest line stays at the bottom.
                                      reverse: true,
                                      shrinkWrap: true,
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 10,
                                      ),
                                      itemCount: entries.length,
                                      itemBuilder: (_, index) => _line(
                                        entries[entries.length - 1 - index],
                                      ),
                                    ),
                                  ),
                                ),
                                if (_behind && !_previous)
                                  Align(
                                    alignment: Alignment.bottomCenter,
                                    child: Padding(
                                      padding: const EdgeInsets.all(10),
                                      child: FilledButton.tonalIcon(
                                        onPressed: () => _scroll.jumpTo(0),
                                        icon: const Icon(
                                          Icons.arrow_downward_rounded,
                                          size: 18,
                                        ),
                                        label: Text(context.t('New entries')),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    context.t(
                      'The log stays on this device. Links, keys and e-mail addresses are hidden, but titles can remain. Look through it before you share it.',
                    ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  _buttons(entries.isNotEmpty),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buttons(bool hasEntries) {
    final copy = FilledButton.icon(
      onPressed: hasEntries ? _copy : null,
      icon: Icon(_copied ? Icons.check_rounded : Icons.copy_rounded, size: 18),
      label: Text(context.t(_copied ? 'Copied' : 'Copy')),
    );
    final report = OutlinedButton.icon(
      onPressed: _reportBug,
      icon: const Icon(Icons.bug_report_outlined, size: 18),
      label: Text(context.t('Report a bug')),
    );
    return LayoutBuilder(
      builder: (context, box) =>
          box.maxWidth >= MediaQuery.textScalerOf(context).scale(440)
          ? Row(children: [copy, const SizedBox(width: 10), report])
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [copy, const SizedBox(height: 8), report],
            ),
    );
  }

  Widget _line(AppLogEntry entry) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final color = switch (entry.level) {
      AppLogLevel.error => colors.error,
      AppLogLevel.warning =>
        theme.brightness == Brightness.dark
            ? AppColors.warning
            : const Color(0xFF8A5A00),
      AppLogLevel.info => colors.onSurface,
    };
    final style = theme.textTheme.bodySmall!.copyWith(
      fontFamily: AppFonts.mono,
      height: 1.45,
      color: color,
    );
    final long = '\n'.allMatches(entry.message).length > 3;
    final open = _expanded.contains(entry.time);
    final text = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '${entry.clock}  ',
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
            TextSpan(text: entry.message),
            if (entry.repeats > 1)
              TextSpan(
                text: '  ×${entry.repeats}',
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
          ],
        ),
        maxLines: long && !open ? 3 : null,
        overflow: long && !open ? TextOverflow.ellipsis : null,
        style: style,
      ),
    );
    if (!long) return text;
    return InkWell(
      onTap: () => setState(
        () => open ? _expanded.remove(entry.time) : _expanded.add(entry.time),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: text),
          Padding(
            padding: const EdgeInsets.only(top: 3, right: 10),
            child: Icon(
              open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
              size: 18,
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
