part of 'reader_page.dart';

extension _ReaderPanels on _ReaderState {
  Future<void> _panel(
    String title,
    Widget Function(BuildContext, StateSetter) content,
  ) async {
    _cancelChapterTurn();
    _pause();
    final id = ++panelId;
    menu = true;
    hideTimer?.cancel();
    final small = MediaQuery.sizeOf(context).width < 680;
    Widget panel(BuildContext dialog) {
      final height = MediaQuery.sizeOf(dialog).height;
      final keyboard = MediaQuery.viewInsetsOf(dialog).bottom;
      final panelHeight = small && keyboard == 0 ? height * .87 : height;
      return SizedBox(
        width: small ? double.infinity : 416,
        height: panelHeight,
        child: SafeArea(
          child: Padding(
            padding: EdgeInsets.only(bottom: keyboard.clamp(0, height * .55)),
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Keep search and its first result above a landscape keyboard.
                final compact =
                    small && keyboard > 0 && constraints.maxHeight < 240;
                return Column(
                  children: [
                    if (small) const SheetDragHandle(),
                    if (!compact)
                      Padding(
                        padding: EdgeInsets.fromLTRB(20, small ? 0 : 8, 8, 4),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                dialog.t(title),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(dialog).textTheme.titleLarge,
                              ),
                            ),
                            const CloseButton(),
                          ],
                        ),
                      ),
                    Expanded(
                      child: StatefulBuilder(
                        builder: (ctx, set) => mounted
                            ? content(ctx, set)
                            : const SizedBox.shrink(),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
    }

    final noAnimation = MediaQuery.disableAnimationsOf(context);
    if (small) {
      await showModalBottomSheet<void>(
        context: context,
        useRootNavigator: true,
        useSafeArea: true,
        isScrollControlled: true,
        showDragHandle: false,
        backgroundColor: Theme.of(context).colorScheme.surface,
        barrierLabel: context.t('Close'),
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
        sheetAnimationStyle: noAnimation ? AnimationStyle.noAnimation : null,
        builder: panel,
      );
    } else {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: context.t('Close'),
        transitionDuration: noAnimation
            ? Duration.zero
            : const Duration(milliseconds: 180),
        transitionBuilder: (_, a, _, child) => SlideTransition(
          position: Tween(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
          child: child,
        ),
        pageBuilder: (dialog, _, _) => Align(
          alignment: Alignment.centerRight,
          child: Material(
            color: Theme.of(dialog).colorScheme.surface,
            child: panel(dialog),
          ),
        ),
      );
    }
    if (!mounted || id != panelId) return;
    menu = false;
    _focus.requestFocus();
    _show();
  }

  void _change(ReaderOption key, int value) {
    if (key != ReaderOption.speed && key != ReaderOption.seconds) _anchor();
    _update(() {
      prefs[key] = value;
      if (key != ReaderOption.speed && key != ReaderOption.seconds) {
        geometry = null;
      }
      if (key == ReaderOption.mode || key == ReaderOption.fit) session.zoom = 1;
    });
    _awake();
    _persistOptions();
  }

  void _persistOptions() {
    final target = personal ? book : '';
    final store = repo;
    display.chapterOptions = (
      book: book,
      repo: store,
      personal: personal,
      options: prefs.json(),
    );
    if (store != null) {
      store.put(target, 'options', '', prefs.json()).then((_) {
        if (source?.offline != true) store.schedule(target);
      }).ignore();
    }
  }

  void _settings() {
    final store = repo;
    _panel('Reader settings', (ctx, update) {
      Widget label(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(
          ctx.t(text),
          style: Theme.of(ctx).textTheme.titleSmall?.copyWith(
            color: Theme.of(ctx).colorScheme.primary,
          ),
        ),
      );
      Widget choices(ReaderOption k, String name, List<String> items) =>
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(ctx.t(name), style: Theme.of(ctx).textTheme.labelLarge),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 2,
                  children: [
                    for (int i = 0; i < items.length; i++)
                      ChoiceChip(
                        showCheckmark: false,
                        label: Text(ctx.t(items[i])),
                        selected: opt(k) == i,
                        onSelected: (_) => update(() => _change(k, i)),
                      ),
                  ],
                ),
              ],
            ),
          );
      Widget adjust(
        ReaderOption k,
        String name, {
        int step = 1,
        String unit = '{count}',
      }) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(child: Text(ctx.t(name))),
                Text(ctx.tf(unit, {'count': opt(k)})),
              ],
            ),
            Slider(
              min: k.min.toDouble(),
              max: k.max.toDouble(),
              divisions: ((k.max - k.min) / step).round(),
              value: opt(k).toDouble(),
              onChanged: (v) => update(() => _change(k, v.round())),
            ),
          ],
        ),
      );
      Widget toggle(ReaderOption k, String name) => CompactSwitchTile(
        title: Text(ctx.t(name)),
        value: yes(k),
        onChanged: (v) => update(() => _change(k, v ? 1 : 0)),
      );
      Widget item(IconData icon, String key, VoidCallback action) => ListTile(
        leading: Icon(icon),
        title: Text(ctx.t(key)),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () {
          Navigator.pop(ctx);
          action();
        },
      );
      return ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          if (source != null) item(Icons.list_rounded, 'Chapters', _chapters),
          if (source?.sources != null)
            item(
              Icons.manage_search_rounded,
              'Find Sources',
              () => _chapter(source!.sources),
            ),
          if (novel)
            item(Icons.search_rounded, 'Search', () => _overview(find: true)),
          item(
            novel ? Icons.menu_book_rounded : Icons.grid_view_rounded,
            novel ? 'Table of contents' : 'Page overview',
            _overview,
          ),
          if (store != null) ...[
            item(Icons.bookmarks_outlined, 'Bookmarks', _marks),
            item(
              Icons.history_rounded,
              'Reading history',
              () => _marks(recent: true),
            ),
            if (!completed && _isReady(index))
              item(
                Icons.done_rounded,
                'Mark chapter read',
                () => _finish(false),
              ),
          ],
          if (source != null && store != null)
            CompactSwitchTile(
              secondary: const Icon(Icons.tune_rounded),
              title: Text(ctx.t('Settings for this title')),
              value: personal,
              onChanged: (value) async {
                if (!value) {
                  final defaults = await store.read('', 'options');
                  if (!mounted || !ctx.mounted) return;
                  _anchor();
                  prefs.reset();
                  prefs.apply(defaults ?? {});
                  display.chapterOptions = null;
                  store.remove(book, 'options').then((_) {
                    if (source?.offline == false) store.schedule(book);
                  }).ignore();
                }
                update(() {
                  personal = value;
                  _update(() {
                    geometry = null;
                  });
                });
                if (value) _persistOptions();
                _awake();
              },
            ),
          if (image) ...[
            choices(ReaderOption.mode, 'Reading mode', [
              'Automatic',
              'Webtoon',
              'Vertical scroll',
              'Horizontal scroll',
              'Single page',
              'Vertical pages',
              'Two pages',
            ]),
            choices(ReaderOption.direction, 'Reading direction', [
              'Use addon direction',
              'Left to right',
              'Right to left',
            ]),
            choices(ReaderOption.fit, 'Scale mode', [
              'Automatic',
              'Fit width',
              'Fit height',
              'Fit screen',
              'Original size',
            ]),
            if (session.mode == ReadingMode.spread)
              toggle(ReaderOption.cover, 'Separate cover'),
            if (opt(ReaderOption.fit) == ReaderFit.automatic.index &&
                (session.mode == ReadingMode.vertical ||
                    session.mode == ReadingMode.webtoon))
              adjust(ReaderOption.width, 'Reading width', step: 20),
            if (session.mode == ReadingMode.vertical ||
                session.horizontal ||
                session.mode == ReadingMode.spread)
              adjust(ReaderOption.spacing, 'Page spacing', step: 2),
          ] else ...[
            choices(ReaderOption.paged, 'Reading mode', [
              'Vertical scroll',
              'Paged',
            ]),
            choices(ReaderOption.font, 'Font', [
              'Rubik',
              'M PLUS Rounded 1c',
              'Serif',
              'JetBrains Mono',
            ]),
            adjust(ReaderOption.size, 'Font size'),
            adjust(ReaderOption.weight, 'Font weight'),
            adjust(
              ReaderOption.height,
              'Line height',
              step: 5,
              unit: '{count}%',
            ),
            adjust(
              ReaderOption.tracking,
              'Letter spacing',
              unit: '{count} × 0.1',
            ),
            adjust(ReaderOption.paragraph, 'Paragraph spacing'),
            adjust(ReaderOption.indent, 'Indent'),
            adjust(ReaderOption.margin, 'Margins'),
            adjust(ReaderOption.novelWidth, 'Reading width', step: 20),
            choices(ReaderOption.align, 'Alignment', [
              'Start',
              'Justify',
              'Center',
            ]),
          ],
          choices(ReaderOption.paper, 'Appearance', [
            'System',
            'Light',
            'Dark',
            'AMOLED',
            'Sepia',
            'Custom',
          ]),
          if (opt(ReaderOption.paper) == 5)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextFormField(
                initialValue: opt(
                  ReaderOption.color,
                ).toRadixString(16).substring(2),
                maxLength: 6,
                decoration: const InputDecoration(prefixText: '#'),
                onChanged: (s) {
                  final rgb = int.tryParse(s, radix: 16);
                  if (rgb != null && s.length == 6) {
                    update(() => _change(ReaderOption.color, 0xff000000 + rgb));
                  }
                },
              ),
            ),
          adjust(ReaderOption.light, 'Brightness', unit: '{count}%'),
          if (image) ...[
            if (!session.continuous) toggle(ReaderOption.crop, 'Crop margins'),
            toggle(ReaderOption.gray, 'Grayscale'),
            toggle(ReaderOption.invert, 'Invert colors'),
          ],
          label('Automatic scrolling'),
          ValueListenableBuilder<bool>(
            valueListenable: _pageTimer,
            builder: (_, timer, _) => timer
                ? adjust(
                    ReaderOption.seconds,
                    'Page interval',
                    unit: '{count}s',
                  )
                : adjust(
                    ReaderOption.speed,
                    'Speed',
                    step: 5,
                    unit: '{count} px/s',
                  ),
          ),
          if (widget.nextChapter != null)
            CompactSwitchTile(
              secondary: const Icon(Icons.play_circle_outline_rounded),
              title: Text(ctx.t('Open next chapter automatically')),
              value: yes(ReaderOption.autoNext),
              onChanged: (v) =>
                  update(() => _change(ReaderOption.autoNext, v ? 1 : 0)),
            ),
          ?widget.progressControl,
          if (widget.discord != null) const ReaderDiscordSwitch(),
          label('Controls'),
          if (!kIsWeb &&
              [
                TargetPlatform.iOS,
                TargetPlatform.android,
              ].contains(defaultTargetPlatform))
            toggle(ReaderOption.haptics, 'Haptic feedback'),
          choices(ReaderOption.pinned, 'Reader panels', [
            'Auto-hide',
            'Keep controls visible',
            'Tap only',
          ]),
          toggle(ReaderOption.awake, 'Keep screen awake'),
          choices(ReaderOption.taps, 'Tap zones', [
            'Off',
            'Default',
            'Reversed',
          ]),
          if (const [
            TargetPlatform.macOS,
            TargetPlatform.linux,
            TargetPlatform.windows,
          ].contains(defaultTargetPlatform))
            choices(ReaderOption.mouse, 'Middle mouse button', [
              'Show controls',
              'Automatic scrolling',
              'Bookmark',
            ]),
          item(Icons.keyboard_rounded, 'Keyboard shortcuts', _shortcuts),
          if (store != null && store.connected && source?.offline == false) ...[
            label('MiruShin ID'),
            ReaderSyncSetting(
              store: store,
              builder: (enabled) => CompactSwitchTile(
                title: Text(ctx.t('Sync reading position and settings')),
                subtitle: Text(
                  ctx.t(
                    store.supported
                        ? 'Bookmarks and history stay on this device.'
                        : 'Update your MiruShin ID server to enable sync.',
                  ),
                ),
                value: enabled,
                onChanged: store.supported || enabled
                    ? (value) async {
                        try {
                          await store.setConsent(value);
                          if (value && mounted) await _sync();
                        } on Object {
                          _message('Sync failed');
                        }
                      }
                    : null,
              ),
            ),
            if (store.supported) ...[
              ListTile(
                leading: const Icon(Icons.sync),
                title: Text(ctx.t('Sync now')),
                onTap: _sync,
              ),
              ListTile(
                title: Text(ctx.t('Delete synced reader data')),
                onTap: () async {
                  final ok = await showDialog<bool>(
                    context: ctx,
                    builder: (dialog) => AlertDialog(
                      title: Text(ctx.t('Delete synced reader data')),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(dialog),
                          child: Text(ctx.t('Cancel')),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(dialog, true),
                          child: Text(ctx.t('Delete')),
                        ),
                      ],
                    ),
                  );
                  if (ok == true) {
                    try {
                      await store.erase();
                    } on Object {
                      _message('Sync failed');
                    }
                  }
                },
              ),
            ],
          ],
          ListTile(
            leading: const Icon(Icons.restore_rounded),
            title: Text(ctx.t('Reset to defaults')),
            onTap: () {
              _anchor();
              update(() {
                prefs.reset();
                _update(() {
                  geometry = null;
                  session.zoom = 1;
                });
              });
              _awake();
              _persistOptions();
            },
          ),
        ],
      );
    });
  }

  Future<void> _sync() async {
    final storage = repo;
    if (storage == null) return;
    if (!await storage.consent) {
      _message('Sync disabled');
      return;
    }
    try {
      _flush();
      for (final id in ['', book]) {
        final conflict = await storage.sync(id);
        if (!mounted) return;
        if (conflict != null) {
          final point = ReaderPosition.parse(conflict['data']?['point']);
          final target = source?.chapters
              .where((c) => c.id == conflict['data']?['point']?['chapter'])
              .firstOrNull;

          final choice = await showDialog<bool>(
            context: context,
            builder: (dialog) => AlertDialog(
              title: Text(context.t('Reading data changed on another device.')),
              content: target == null || point == null
                  ? null
                  : Text(
                      "${context.t('Local position')} · ${widget.title} · $_count\n${context.t('Cloud position')} · ${target.title} · ${novel ? '¶' : context.t('Page')} ${point.page + 1}",
                    ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: Text(context.t('Keep local')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: Text(context.t('Use cloud')),
                ),
              ],
            ),
          );
          if (choice == null || !mounted) return;
          final retried = await storage.sync(id, keepLocal: choice);
          if (retried != null) throw StateError('Concurrent edit');
          if (!choice && target != null && target.id != chapter && mounted) {
            Navigator.maybePop(context);
            _chapter(() => source!.select(source!.chapters.indexOf(target)));
            return;
          }
        }
      }
      if (mounted) {
        geometry = null;
        await _load();
        _message('Synced');
      }
    } on Object {
      _message('Sync failed');
    }
  }

  void _chapters() {
    final src = source;
    if (src == null) return;
    String query = '';
    bool reverseOrder = false;
    int filter = 0;
    _panel('Chapters', (ctx, update) {
      final rows = src.chapters.asMap().entries.where((e) {
        final ch = e.value;
        return '${ch.group} ${ch.title} ${ch.translation}'
                .toLowerCase()
                .contains(query) &&
            switch (filter) {
              1 => readChapters.contains(ch.id),
              2 => !readChapters.contains(ch.id),
              3 => bookmarks.any((r) => r['chapter'] == ch.id),
              4 => ch.downloaded,
              _ => true,
            };
      }).toList();
      final chapters = reverseOrder ? rows.reversed.toList() : rows;
      return _searchPanel(
        field: Row(
          children: [
            Expanded(
              child: _field(ctx, (s) => update(() => query = s.toLowerCase())),
            ),
            IconButton(
              icon: const Icon(Icons.swap_vert_rounded),
              onPressed: () => update(() => reverseOrder = !reverseOrder),
            ),
          ],
        ),
        actions: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              if (src.translations case final menu?)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: ReaderTranslationButton(
                    current: menu.current,
                    onPressed: () async {
                      final choice = await chooseReaderTranslation(
                        ctx,
                        options: menu.options,
                        current: menu.current,
                      );
                      if (!mounted ||
                          !ctx.mounted ||
                          choice == null ||
                          choice == menu.current) {
                        return;
                      }
                      Navigator.pop(ctx);
                      _chapter(() => menu.select(choice));
                    },
                  ),
                ),
              for (final x in [
                'All',
                'Chapter read',
                'Unread',
                'Bookmarks',
                'Downloaded',
              ].asMap().entries)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(ctx.t(x.value)),
                    selected: filter == x.key,
                    onSelected: (_) => update(() => filter = x.key),
                  ),
                ),
            ],
          ),
        ),
        results: ListView.builder(
          itemCount: chapters.length,
          itemBuilder: (context, i) {
            final e = chapters[i], ch = e.value;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (ch.gapBefore case final message?
                    when !reverseOrder && filter == 0 && query.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Text(
                      message,
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                  ),
                if (ch.group.isNotEmpty &&
                    (i == 0 || chapters[i - 1].value.group != ch.group))
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                    child: Text(
                      "${ctx.t('Volume')} ${ch.group}",
                      style: Theme.of(ctx).textTheme.titleSmall,
                    ),
                  ),
                ListTile(
                  selected: e.key == src.index,
                  title: Text(ch.title),
                  subtitle: ch.translation.isEmpty
                      ? null
                      : Text(ch.translation),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (ch.downloaded)
                        const Icon(Icons.download_done_rounded),
                      if (bookmarks.any((m) => m['chapter'] == ch.id))
                        const Icon(Icons.bookmark_rounded),
                      if (readChapters.contains(ch.id))
                        const Icon(Icons.check_circle_outline_rounded),
                      if (e.key == src.index)
                        const Icon(Icons.menu_book_rounded),
                    ],
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    if (e.key != src.index) {
                      _chapter(() => src.select(e.key));
                    }
                  },
                ),
              ],
            );
          },
        ),
      );
    });
  }

  // A landscape keyboard may leave room for only one row above the results.
  // Keep the field in the same place in the tree so it retains focus.
  Widget _searchPanel({
    required Widget field,
    required Widget? actions,
    required Widget results,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      final inline = constraints.maxHeight < 160;
      return Column(
        children: [
          Row(
            children: [
              Expanded(child: field),
              if (inline && actions != null) Expanded(child: actions),
            ],
          ),
          if (!inline && actions != null) actions,
          Expanded(child: results),
        ],
      );
    },
  );

  Widget _field(BuildContext ctx, ValueChanged<String> change) => Padding(
    padding: EdgeInsets.symmetric(
      horizontal: 12,
      vertical: MediaQuery.viewInsetsOf(ctx).bottom > 0 ? 0 : 12,
    ),
    child: TextField(
      decoration: InputDecoration(
        prefixIcon: const Icon(Icons.search),
        counterText: '',
        hintText: ctx.t('Search'),
      ),
      maxLength: 256,
      onChanged: change,
    ),
  );
  void _link(String anchor) {
    final blocks = widget.document.blocks;
    final i = blocks.indexWhere((b) => b.anchor == anchor);
    if (i < 0) return;
    _pause();
    if (blocks[i].kind == 'aside') {
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          content: SelectableText(blocks[i].text),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(ctx.t('Close')),
            ),
          ],
        ),
      );
    } else {
      _go(ReaderPosition(i));
    }
  }

  void _overview({bool find = false}) {
    if (!novel) {
      final previews = ReaderResourceManager(
        resources.load,
        (_, _) {},
        budget: 6 << 20,
        parallel: 2,
      );
      _panel(
        'Page overview',
        (ctx, update) => GridView.builder(
          padding: const EdgeInsets.all(16),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 120,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: .72,
          ),
          itemCount: widget.count,
          itemBuilder: (context, i) {
            final bytes = resources.cache[i];
            return Material(
              color: i == index
                  ? Theme.of(ctx).colorScheme.primaryContainer
                  : Theme.of(ctx).colorScheme.surfaceContainer,
              borderRadius: BorderRadius.circular(10),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () {
                  Navigator.pop(ctx);
                  _move(i, direct: false);
                },
                child: Column(
                  children: [
                    Expanded(
                      child: ReaderThumbnail(
                        key: ValueKey(i),
                        index: i,
                        previews: previews,
                        cached: bytes,
                      ),
                    ),
                    Text('${i + 1}'),
                    const SizedBox(height: 6),
                  ],
                ),
              ),
            );
          },
        ),
      ).whenComplete(previews.dispose);
      return;
    }
    String query = find ? search : '';
    final blocks = widget.document.blocks;
    final headings = blocks.any((b) => b.kind == 'heading');
    _panel(find ? 'Search' : 'Table of contents', (ctx, update) {
      final matches = <(int, int)>[];
      final pattern = RegExp(
        RegExp.escape(query),
        caseSensitive: false,
        unicode: true,
      );
      for (var i = 0; i < blocks.length; i++) {
        final b = blocks[i];
        if (query.isEmpty) {
          if (!headings || b.kind == 'heading') matches.add((i, 0));
        } else {
          for (final match in pattern.allMatches(b.text)) {
            matches.add((i, match.start));
            if (matches.length >= 5000) break;
          }
          if (matches.length >= 5000) break;
        }
      }
      return _searchPanel(
        field: _field(ctx, (v) => update(() => query = v)),
        actions: search.isEmpty
            ? null
            : TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  _anchor();
                  _update(() {
                    search = '';
                    geometry = null;
                  });
                },
                child: Text(ctx.t('Clear search')),
              ),
        results: matches.isEmpty
            ? Center(child: Text(ctx.t('No results')))
            : ListView.builder(
                itemCount: matches.length,
                itemBuilder: (context, n) {
                  final (i, c) = matches[n];
                  return ListTile(
                    selected: i == index,
                    title: Text(
                      blocks[i].text.substring(math.max(0, c - 36)),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () {
                      Navigator.pop(ctx);
                      search = query;
                      _go(ReaderPosition(i, character: c));
                    },
                  );
                },
              ),
      );
    });
  }

  ReaderMap? _currentMark() => bookmarks
      .where(
        (m) =>
            m['chapter'] == chapter &&
            m['p'] == index &&
            (novel
                ? m['c'] == _position().character
                : ((m['fraction'] as num) - _progress()).abs() < .0001),
      )
      .firstOrNull;
  void _bookmark() {
    if (repo == null || !_isReady(index)) return;
    final current = _currentMark();
    if (current != null) {
      repo!.remove(book, 'bookmark', current['slot']).ignore();
      _update(() => bookmarks.remove(current));
      return;
    }
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final row = {
      'chapter': chapter,
      'slot': id,
      'fraction': _progress(),
      ..._position().json(),
    };
    repo!.put(book, 'bookmark', id, row).ignore();
    _update(() => bookmarks.insert(0, row));
  }

  void _marks({bool recent = false}) {
    final src = source, store = repo;
    if (src == null || store == null) return;
    if (recent) _flush();
    final values = recent ? history : bookmarks;
    _panel(
      recent ? 'Reading history' : 'Bookmarks',
      (ctx, update) => Column(
        children: [
          if (recent && values.isNotEmpty)
            TextButton(
              onPressed: () {
                _hasInteraction = false;
                store.remove(book, 'history').ignore();
                update(values.clear);
              },
              child: Text(ctx.t('Clear history')),
            ),
          Expanded(
            child: values.isEmpty
                ? Center(child: Text(ctx.t('No results')))
                : ListView.builder(
                    itemCount: values.length,
                    itemBuilder: (context, i) {
                      final m = values[i], p = ReaderPosition.parse(m);
                      final dest = src.chapters.indexWhere(
                        (ch) => ch.id == m[recent ? 'slot' : 'chapter'],
                      );
                      if (dest < 0 || p == null) return const SizedBox.shrink();
                      final id = m['slot'] as String;
                      return ListTile(
                        title: Text(src.chapters[dest].title),
                        subtitle: Text(
                          m['label'] ??
                              (novel
                                  ? '¶ ${p.page + 1}'
                                  : "${ctx.t('Page')} ${p.page + 1}"),
                        ),
                        trailing: recent
                            ? null
                            : Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    icon: const Icon(Icons.edit_outlined),
                                    onPressed: () async {
                                      final name = await showDialog<String>(
                                        context: ctx,
                                        builder: (dialog) => AlertDialog(
                                          title: Text(ctx.t('Bookmark')),
                                          content: TextFormField(
                                            initialValue: m['label'],
                                            autofocus: true,
                                            maxLength: 100,
                                            onFieldSubmitted: (v) =>
                                                Navigator.pop(dialog, v),
                                          ),
                                        ),
                                      );
                                      if (name != null && ctx.mounted) {
                                        update(() => m['label'] = name);
                                        store
                                            .put(book, 'bookmark', id, m)
                                            .ignore();
                                      }
                                    },
                                  ),
                                  IconButton(
                                    icon: const Icon(
                                      Icons.delete_outline_rounded,
                                    ),
                                    onPressed: () {
                                      store
                                          .remove(book, 'bookmark', id)
                                          .ignore();
                                      update(
                                        () => _update(() => values.remove(m)),
                                      );
                                    },
                                  ),
                                ],
                              ),
                        onTap: () async {
                          Navigator.pop(ctx);
                          if (dest == src.index) {
                            _go(p);
                            return;
                          }
                          await store.put(
                            book,
                            'position',
                            src.chapters[dest].id,
                            p.json(),
                          );
                          if (mounted) _chapter(() => src.select(dest));
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  void _shortcuts() {
    void save() {
      SharedPreferences.getInstance()
          .then((p) => p.setString('reader.keys.v1', actions.save()))
          .ignore();
    }

    _panel(
      'Keyboard shortcuts',
      (ctx, update) => ListView(
        children: [
          for (final a in ReaderAction.values.where(
            (a) => a != ReaderAction.fullscreen || !display.automaticFullscreen,
          ))
            ListTile(
              title: Text(ctx.t(a.label)),
              subtitle: Wrap(
                spacing: 6,
                children: [
                  for (final key in actions.keys(a))
                    InputChip(
                      label: Text(key),
                      onDeleted: () => update(() {
                        actions.remove(a, key);
                        save();
                      }),
                    ),
                  ActionChip(
                    label: const Icon(Icons.add_rounded, size: 18),
                    onPressed: () async {
                      String? error;
                      await showDialog<void>(
                        context: ctx,
                        builder: (dialog) => StatefulBuilder(
                          builder: (context, refresh) => AlertDialog(
                            title: Text(ctx.t(a.label)),
                            content: Focus(
                              autofocus: true,
                              onKeyEvent: (node, e) {
                                if (e is! KeyDownEvent) {
                                  return KeyEventResult.handled;
                                }
                                final chord = readerChord(e);
                                if (chord == null) {
                                  return KeyEventResult.handled;
                                }
                                if (!actions.assign(a, chord)) {
                                  refresh(
                                    () => error = ctx.t(
                                      'Shortcut already assigned',
                                    ),
                                  );
                                  return KeyEventResult.handled;
                                }
                                save();
                                Navigator.pop(dialog);
                                return KeyEventResult.handled;
                              },
                              child: Text(error ?? ctx.t('Press a shortcut')),
                            ),
                          ),
                        ),
                      );
                      if (ctx.mounted) update(() {});
                    },
                  ),
                ],
              ),
              trailing: IconButton(
                icon: const Icon(Icons.restore_rounded),
                onPressed: () => update(() {
                  actions.reset(a);
                  save();
                }),
              ),
            ),
          TextButton(
            onPressed: () => update(() {
              actions.reset();
              save();
            }),
            child: Text(ctx.t('Reset to defaults')),
          ),
        ],
      ),
    );
  }
}
