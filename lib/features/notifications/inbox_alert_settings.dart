import 'package:flutter/material.dart';

import '../../app/localization/app_localizations.dart';
import '../../core/widgets/compact_switch.dart';
import '../settings/presentation/widgets/settings_widgets.dart';
import 'inbox_event.dart';

class InboxAlertSettings extends StatelessWidget {
  const InboxAlertSettings({
    required this.selected,
    required this.onSave,
    this.web = false,
    this.backgroundRefresh = false,
    super.key,
  });

  final Set<InboxEvent> selected;
  final Future<bool> Function(Set<InboxEvent>)? onSave;
  final bool web;
  final bool backgroundRefresh;

  @override
  Widget build(BuildContext context) {
    final save = onSave;
    return SettingsRow(
      title: 'AniList alerts on this device',
      subtitle: web
          ? 'Optional. Your personal Worker checks selected events every 10 minutes, even when MiruShin is closed.'
          : backgroundRefresh
          ? 'Checks every 5 minutes while open, when you return and when iOS allows background refresh.'
          : 'Checks every 5 minutes while MiruShin is open and when you return. Episode reminders work separately.',
      trailing: OutlinedButton.icon(
        icon: Icon(
          selected.isEmpty
              ? Icons.notifications_none_rounded
              : Icons.notifications_active_outlined,
        ),
        label: Text(
          selected.isEmpty
              ? context.t('Choose events')
              : context.tf('{count} enabled', {'count': selected.length}),
        ),
        onPressed: save == null
            ? null
            : () => showDialog<void>(
                context: context,
                builder: (_) =>
                    _Picker(initial: selected, web: web, save: save),
              ),
      ),
    );
  }
}

class _Picker extends StatefulWidget {
  const _Picker({required this.initial, required this.web, required this.save});
  final Set<InboxEvent> initial;
  final bool web;
  final Future<bool> Function(Set<InboxEvent>) save;

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  late final selected = {...widget.initial};
  bool busy = false;
  bool failed = false;

  Future<void> _apply() async {
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      if (await widget.save(selected)) {
        if (mounted) Navigator.pop(context);
        return;
      }
    } on Object {
      // Never display provider errors or connection details.
    }
    if (mounted) {
      setState(() {
        busy = false;
        failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 12, 0),
      title: Row(
        children: [
          Expanded(
            child: Text(
              context.t('Notifications'),
              style: theme.textTheme.titleLarge,
            ),
          ),
          TextButton(
            onPressed: busy || selected.isEmpty
                ? null
                : () => setState(selected.clear),
            child: Text(context.t('Clear all')),
          ),
        ],
      ),
      contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
      content: SizedBox(
        width: 430,
        child: Scrollbar(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.web)
                  Text(
                    context.t(
                      'Update your personal Worker and set its ANILIST_TOKEN secret first. This token gives broad account access. MiruShin sends only your AniList ID and event choices in addition to the push schedule.',
                    ),
                    style: theme.textTheme.bodySmall,
                  ),
                for (final group in InboxGroup.values) ...[
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Icon(
                        switch (group) {
                          InboxGroup.titles => Icons.movie_outlined,
                          InboxGroup.social => Icons.people_outline,
                          InboxGroup.forum => Icons.forum_outlined,
                          InboxGroup.submissions => Icons.edit_note_rounded,
                        },
                        size: 20,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          context.t(group.label),
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  for (final event in InboxEvent.values)
                    if (event != InboxEvent.airing && event.group == group)
                      MergeSemantics(
                        child: InkWell(
                          onTap: busy ? null : () => _toggle(event),
                          child: Row(
                            children: [
                              Expanded(child: Text(context.t(event.label))),
                              CompactSwitch(
                                value: selected.contains(event),
                                onChanged: busy ? null : (_) => _toggle(event),
                              ),
                            ],
                          ),
                        ),
                      ),
                  if (group != InboxGroup.submissions) const Divider(height: 1),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        if (failed)
          Text(
            context.t(
              widget.web
                  ? 'Could not update alerts. AniList may be blocking your Worker. If not, check its version, secret and AniList account.'
                  : 'Could not save alerts. Check notification permissions.',
            ),
            style: TextStyle(color: theme.colorScheme.error),
          ),
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: Text(context.t('Cancel')),
        ),
        FilledButton(
          onPressed: busy ? null : _apply,
          child: busy
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(context.t('Apply')),
        ),
      ],
    );
  }

  void _toggle(InboxEvent event) => setState(() {
    if (!selected.remove(event)) selected.add(event);
  });
}
