import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../../../app/localization/app_localizations.dart';
import '../data/browser_oauth_handoff.dart';
import 'browser_tracker_popup_stub.dart'
    if (dart.library.js_interop) 'browser_tracker_popup_web.dart';

Future<T?> openBrowserTrackerLogin<T>(
  BuildContext context, {
  required String provider,
  required Uri authorizeUri,
  required Future<T> Function(CancelToken) waitForLogin,
}) {
  // Open synchronously from the click so Safari accepts the new tab.
  final launched = _openSite(authorizeUri);
  return showDialog<T>(
    context: context,
    builder: (_) => _BrowserTrackerLoginDialog<T>(
      provider: provider,
      authorizeUri: authorizeUri,
      launched: launched,
      waitForLogin: waitForLogin,
    ),
  );
}

bool _openSite(Uri uri) {
  try {
    return openTrackerPopup(uri);
  } catch (_) {
    return false;
  }
}

class _BrowserTrackerLoginDialog<T> extends StatefulWidget {
  const _BrowserTrackerLoginDialog({
    required this.provider,
    required this.authorizeUri,
    required this.launched,
    required this.waitForLogin,
  });

  final String provider;
  final Uri authorizeUri;
  final bool launched;
  final Future<T> Function(CancelToken) waitForLogin;

  @override
  State<_BrowserTrackerLoginDialog<T>> createState() =>
      _BrowserTrackerLoginDialogState<T>();
}

class _BrowserTrackerLoginDialogState<T>
    extends State<_BrowserTrackerLoginDialog<T>> {
  final _request = CancelToken();
  String? _error;
  bool _blocked = false;

  @override
  void initState() {
    super.initState();
    _complete(widget.launched);
  }

  Future<void> _complete(bool launched) async {
    try {
      if (!launched) {
        if (mounted) setState(() => _blocked = true);
        return;
      }
      if (!mounted) return;
      final result = await widget.waitForLogin(_request);
      if (mounted) Navigator.of(context).pop(result);
    } on BrowserOAuthHandoffException catch (error) {
      if (!mounted) return;
      setState(
        () => _error = switch (error) {
          BrowserOAuthHandoffException(denied: true) => 'Sign-in was declined.',
          BrowserOAuthHandoffException(expired: true) =>
            'Sign-in expired. Close this dialog and connect again.',
          BrowserOAuthHandoffException(unavailable: true) =>
            'Browser sign-in is unavailable.',
          _ => 'Could not complete sign-in.',
        },
      );
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not complete sign-in.');
    }
  }

  @override
  void dispose() {
    _request.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final waiting = _error == null && !_blocked;
    return AlertDialog(
      icon: Icon(waiting ? Icons.open_in_new_rounded : Icons.link_rounded),
      title: Text(
        context.tf('Connect to {provider}', {'provider': widget.provider}),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (waiting) const LinearProgressIndicator(),
          if (waiting) const SizedBox(height: 16),
          Text(
            context.t(
              _error ??
                  (_blocked
                      ? 'Could not open the browser.'
                      : 'Approve access in the browser, then return to MiruShin.'),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.t(waiting || _blocked ? 'Cancel' : 'Close')),
        ),
        if (_blocked)
          FilledButton(
            onPressed: () {
              final launched = _openSite(widget.authorizeUri);
              setState(() => _blocked = false);
              _complete(launched);
            },
            child: Text(context.t('Open login page')),
          ),
      ],
    );
  }
}
