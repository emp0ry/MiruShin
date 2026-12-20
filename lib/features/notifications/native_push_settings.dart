import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/localization/app_localizations.dart';
import '../../core/platform/url_opener.dart';
import '../../core/widgets/worker_pairing_form.dart';
import '../settings/presentation/widgets/settings_widgets.dart';
import 'native_push_device.dart';

class NativePushSettings extends StatelessWidget {
  const NativePushSettings(this.controller, this.viewer, {super.key});
  final NativePushController controller;
  final int viewer;

  @override
  Widget build(BuildContext context) {
    final link = controller.value;
    return SettingsRow(
      title: 'Background notifications',
      subtitle: controller.failed
          ? 'Unable to check your Worker. Check the connection and try again.'
          : link == null
          ? 'Set up your personal Worker to receive Web Push while MiruShin is closed.'
          : link.ready
          ? 'Connected via Web Push. Choose events below. Keep the browser subscription installed.'
          : 'Finish setup in your browser, then return to MiruShin.',
      trailing: OutlinedButton.icon(
        icon: Icon(
          link?.ready == true
              ? Icons.cloud_done_outlined
              : Icons.cloud_outlined,
        ),
        label: const Text('Web Push'),
        onPressed: () =>
            showDialog<void>(context: context, builder: (_) => _Setup(viewer)),
      ),
    );
  }
}

class _Setup extends ConsumerStatefulWidget {
  const _Setup(this.viewer);
  final int viewer;
  @override
  ConsumerState<_Setup> createState() => _SetupState();
}

class _SetupState extends ConsumerState<_Setup> {
  bool busy = false;
  bool error = false;
  String? message;
  void _notice(String? text, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      message = text;
      this.error = error;
    });
  }

  Future<bool> _perform(Future<bool> Function() action, String success) async {
    if (busy) return false;
    setState(() {
      busy = true;
      message = null;
    });
    var ok = false;
    try {
      ok = await action();
    } on Object {
      // Transport and keychain errors may contain private device data.
    }
    if (mounted) {
      busy = false;
      _notice(
        ok
            ? success
            : 'Unable to check your Worker. Check the connection and try again.',
        error: !ok,
      );
    }
    return ok;
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(nativePushProvider);
    final lang = Localizations.localeOf(context).languageCode;
    final suffix = ['ru', 'ja'].contains(lang) ? '.$lang' : '';
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final link = controller.value;
        if (link != null && link.viewer != widget.viewer) {
          return AlertDialog(
            content: Text(
              context.t(
                'Unable to check your Worker. Check the connection and try again.',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(context.t('Close')),
              ),
            ],
          );
        }
        return AlertDialog(
          scrollable: true,
          title: Row(
            children: [
              const Expanded(child: Text('Web Push')),
              IconButton(
                icon: const Icon(Icons.close_rounded),
                tooltip: context.t('Close'),
                onPressed: busy ? null : () => Navigator.pop(context),
              ),
            ],
          ),
          content: SizedBox(
            width: 440,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (link == null) ...[
                  Text(
                    context.t(
                      'Set up your personal Worker to receive Web Push while MiruShin is closed.',
                    ),
                  ),
                  const SizedBox(height: 12),
                ] else if (!link.ready) ...[
                  Text(
                    context.t(
                      'Open the receiver and allow notifications. On iPhone or iPad, add it to your Home Screen, open the new icon and paste the code.',
                    ),
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    icon: const Icon(Icons.open_in_browser_rounded),
                    label: Text(context.t('Open receiver')),
                    onPressed: busy
                        ? null
                        : () async {
                            if (!await openExternalUrl(
                              '${link.origin}/push/#${link.id}',
                            )) {
                              _notice(
                                'Unable to check your Worker. Check the connection and try again.',
                                error: true,
                              );
                            }
                          },
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.copy_rounded),
                    label: Text(context.t('Copy 10-minute code')),
                    onPressed: busy
                        ? null
                        : () => _perform(() async {
                            await Clipboard.setData(
                              ClipboardData(text: link.id),
                            );
                            return true;
                          }, 'Code copied'),
                  ),
                  OutlinedButton(
                    onPressed: busy
                        ? null
                        : () => _perform(() async {
                            await controller.activate(widget.viewer);
                            return controller.value?.ready == true;
                          }, 'Connected. Choose events in Notifications.'),
                    child: Text(context.t('Check connection')),
                  ),
                ] else ...[
                  Text(context.t('Connected. Choose events in Notifications.')),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.notifications_active_outlined),
                    label: Text(context.t('Send test notification')),
                    onPressed: busy
                        ? null
                        : () => _perform(
                            () async => await link.send('test') == 204,
                            'Test notification sent',
                          ),
                  ),
                ],
                if (message != null) ...[
                  const SizedBox(height: 8),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      context.t(message!),
                      style: TextStyle(
                        color: error
                            ? Theme.of(context).colorScheme.error
                            : Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
                ],
                if (link != null) const Divider(height: 24),
                WorkerPairingForm(
                  kind: WorkerKind.push,
                  address: link?.origin,
                  connected: link != null,
                  busy: busy,
                  onConnect: (address, key) => _perform(
                    () =>
                        controller.connect(widget.viewer, address.trim(), key),
                    key.isEmpty
                        ? 'Worker verified.'
                        : 'Finish setup in your browser, then return to MiruShin.',
                  ),
                  onDisconnect: () => _perform(
                    () => controller.disconnect(link!),
                    'Worker disconnected.',
                  ),
                  onNotice: _notice,
                  guide: TextButton.icon(
                    icon: const Icon(Icons.menu_book_outlined),
                    label: Text(context.t('Setup guide')),
                    onPressed: () => openExternalUrl(
                      'https://github.com/emp0ry/MiruShin/blob/main/airing-push/README$suffix.md',
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
