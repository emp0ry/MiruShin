import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/platform/browser_oauth_popup.dart';
import '../../../core/platform/private_qa.dart';
import '../../../core/platform/tv_platform.dart';
import '../../tracking/data/oauth_code_listener.dart';
import '../../tracking/data/oauth_token_bundle.dart';
import '../application/google_drive_sync_controller.dart';
import '../data/drive_projection.dart';
import '../data/google_drive_cloud_replica.dart';
import '../data/google_drive_native_auth.dart';
import '../data/google_drive_oauth_service.dart';

enum GoogleDriveLoginRoute { device, native, desktop }

@visibleForTesting
GoogleDriveLoginRoute chooseGoogleDriveLoginRoute({
  required bool isAndroidTv,
  required bool nativeSupported,
  bool isWeb = false,
}) {
  if (isAndroidTv || isWeb) return GoogleDriveLoginRoute.device;
  if (nativeSupported) return GoogleDriveLoginRoute.native;
  return GoogleDriveLoginRoute.desktop;
}

Future<void> loginGoogleDrive(BuildContext context, WidgetRef ref) async {
  final GoogleDriveLoginRoute route = chooseGoogleDriveLoginRoute(
    isAndroidTv: TvPlatform.isAndroidTv,
    nativeSupported: GoogleDriveNativeAuthService.isSupported,
    // Device-code authorization does not redirect to production app schemes.
    isWeb:
        kIsWeb ||
        (PrivateQa.isolated &&
            (defaultTargetPlatform == TargetPlatform.iOS ||
                defaultTargetPlatform == TargetPlatform.android)),
  );
  if (route == GoogleDriveLoginRoute.device) {
    await _loginGoogleDriveDevice(context, ref);
    return;
  }
  if (!AppConstants.googleOAuthConfigured) {
    throw StateError('Google OAuth is not configured for this platform.');
  }
  if (route == GoogleDriveLoginRoute.native) {
    try {
      final String accessToken = await const GoogleDriveNativeAuthService()
          .signIn();
      final GoogleDriveTokenBundle tokens = GoogleDriveTokenBundle(
        accessToken: accessToken,
        refreshToken: '',
        expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 50)),
      );
      if (context.mounted) await _finishDriveLogin(context, ref, tokens);
      return;
    } on GoogleSignInException catch (error) {
      if (error.code == GoogleSignInExceptionCode.canceled) rethrow;
      // Native sign-in is the normal iOS/Android path. If a private or
      // containerized install cannot use its registered bundle/signature, the
      // Worker-backed browser handoff remains available as a fallback.
      if (!context.mounted) return;
      await _loginGoogleDriveDevice(context, ref);
      return;
    } on PlatformException {
      if (!context.mounted) return;
      await _loginGoogleDriveDevice(context, ref);
      return;
    } on MissingPluginException {
      if (!context.mounted) return;
      await _loginGoogleDriveDevice(context, ref);
      return;
    }
  }
  final String clientId = AppConstants.googleOAuthClientId.trim();
  if (clientId.isEmpty) {
    throw StateError(
      'Google OAuth is not configured for this build. Set GOOGLE_OAUTH_CLIENT_ID.',
    );
  }
  const String redirectUri = AppConstants.googleOAuthDesktopRedirectUri;
  final GoogleDriveOAuthService service = GoogleDriveOAuthService();
  final String verifier = GoogleDriveOAuthService.generateCodeVerifier();
  final String state = List<int>.generate(
    24,
    (_) => Random.secure().nextInt(36),
  ).map((int value) => value.toRadixString(36)).join();
  final Uri uri = service.buildAuthorizeUri(
    clientId: clientId,
    redirectUri: redirectUri,
    codeVerifier: verifier,
    state: state,
  );
  final OAuthCodeResult? result = await _obtainCode(
    context,
    uri: uri,
    redirectUri: redirectUri,
    expectedState: state,
  );
  if (result == null) return;
  if (result.state != state) {
    throw StateError('Google OAuth state verification failed.');
  }
  final GoogleDriveTokenBundle tokens = await service.exchangeCode(
    redirectUri: redirectUri,
    code: result.code,
    codeVerifier: verifier,
  );
  if (context.mounted) await _finishDriveLogin(context, ref, tokens);
}

/// Keep the new grant transient until the user chooses an operation. A
/// foreign permission id can inspect its own backup metadata but cannot
/// attach to a previous owner's writable journal or receive a local upload.
Future<void> _finishDriveLogin(
  BuildContext context,
  WidgetRef ref,
  GoogleDriveTokenBundle tokens,
) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.t('Google Drive')),
      content: Text(
        context.t(
          'Merge eligible changes with the linked account or inspect backup sizes without changing this device. A different account can only be inspected.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.t('Cancel')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(context.t('Inspect backup')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(context.t('Connect and merge')),
        ),
      ],
    ),
  );
  if (result == null || !context.mounted) return;
  var mismatch = false;
  if (result) {
    final controller = ref.read(googleDriveSyncControllerProvider.notifier);
    try {
      await controller.connect(tokens);
    } on DriveOwnerMismatch {
      mismatch = true;
    }
    if (!mismatch) {
      await controller.syncNow();
      return;
    }
  }
  if (!context.mounted) return;
  final preview = await GoogleDriveCloudReplica(
    accessToken: tokens.accessToken,
  ).inspectBackup();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.t('Inspect backup')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (mismatch)
            Text(
              context.t('This library belongs to a different Drive account.'),
            ),
          Text(context.tf('Backup files: {count}', {'count': preview.files})),
          Text('${(preview.bytes / 1048576).toStringAsFixed(2)} MiB'),
          Text(
            context.t(
              'Read only. Your library and connected account have not changed.',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.t('Close')),
        ),
      ],
    ),
  );
}

Future<void> _loginGoogleDriveDevice(
  BuildContext context,
  WidgetRef ref,
) async {
  if (!AppConstants.googleOAuthTvConfigured) {
    throw StateError('Google browser sign-in is not configured in this build.');
  }
  final popup = kIsWeb ? reserveBrowserOAuthPopup() : null;
  final GoogleDriveOAuthService service = GoogleDriveOAuthService();
  final GoogleDriveDeviceAuthorization authorization;
  try {
    authorization = await service.requestDeviceAuthorization(browser: kIsWeb);
  } catch (_) {
    popup?.close();
    rethrow;
  }
  if (!context.mounted) {
    popup?.close();
    return;
  }
  final browserOpened = popup?.navigate(authorization.verificationUri) ?? false;
  final GoogleDriveTokenBundle? tokens =
      await showDialog<GoogleDriveTokenBundle>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext context) => _GoogleDriveDeviceDialog(
          service: service,
          authorization: authorization,
          browserOpened: browserOpened,
        ),
      );
  if (tokens == null) return;
  if (context.mounted) await _finishDriveLogin(context, ref, tokens);
}

class _GoogleDriveDeviceDialog extends StatefulWidget {
  const _GoogleDriveDeviceDialog({
    required this.service,
    required this.authorization,
    required this.browserOpened,
  });

  final GoogleDriveOAuthService service;
  final GoogleDriveDeviceAuthorization authorization;
  final bool browserOpened;

  @override
  State<_GoogleDriveDeviceDialog> createState() =>
      _GoogleDriveDeviceDialogState();
}

class _GoogleDriveDeviceDialogState extends State<_GoogleDriveDeviceDialog> {
  bool _cancelled = false;
  late bool _browserOpened = widget.browserOpened;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_poll());
  }

  Future<void> _poll() async {
    try {
      final GoogleDriveTokenBundle tokens = await widget.service
          .pollDeviceAuthorization(
            authorization: widget.authorization,
            browser: kIsWeb,
            isCancelled: () => _cancelled,
          );
      if (mounted) Navigator.of(context).pop(tokens);
    } on Object catch (error) {
      debugPrint('Google Drive browser sign-in failed: ${error.runtimeType}');
      if (mounted && !_cancelled) setState(() => _error = error);
    }
  }

  @override
  void dispose() {
    _cancelled = true;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Uri verificationUri = widget.authorization.verificationUri;
    return AlertDialog(
      title: Text(context.t('Connect Google Drive')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (kIsWeb)
              Text(
                context.t(
                  _browserOpened
                      ? 'Approve access in the browser, then return to MiruShin.'
                      : 'Could not open the browser.',
                ),
              )
            else ...[
              Text(
                context.t(
                  'Scan the QR code with your phone, allow access, then return to MiruShin.',
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: QrImageView(
                    data: verificationUri.toString(),
                    size: 176,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SelectableText(
                verificationUri.toString(),
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              if (widget.authorization.userCode.isNotEmpty) ...<Widget>[
                const SizedBox(height: 12),
                SelectableText(
                  widget.authorization.userCode,
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    letterSpacing: 3,
                  ),
                ),
              ],
            ],
            const SizedBox(height: 12),
            if (_error == null) ...<Widget>[
              const CircularProgressIndicator(),
              const SizedBox(height: 8),
              Text(context.t('Waiting for Google…')),
            ] else
              Text(
                context.t('Google sign-in failed. Please try again.'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
                textAlign: TextAlign.center,
              ),
          ],
        ),
      ),
      actions: <Widget>[
        if (kIsWeb && !_browserOpened && _error == null)
          FilledButton.icon(
            onPressed: () {
              if (openBrowserOAuthPopup(verificationUri)) {
                setState(() => _browserOpened = true);
              }
            },
            icon: const Icon(Icons.open_in_new_rounded),
            label: Text(context.t('Open login page')),
          ),
        if (!kIsWeb)
          TextButton.icon(
            onPressed: () => Clipboard.setData(
              ClipboardData(
                text: widget.authorization.userCode.isNotEmpty
                    ? widget.authorization.userCode
                    : widget.authorization.verificationUri.toString(),
              ),
            ),
            icon: const Icon(Icons.copy_rounded),
            label: Text(
              widget.authorization.userCode.isNotEmpty
                  ? context.t('Copy code')
                  : context.t('Copy link'),
            ),
          ),
        TextButton(
          onPressed: () {
            _cancelled = true;
            Navigator.of(context).pop();
          },
          child: Text(context.t('Cancel')),
        ),
      ],
    );
  }
}

Future<OAuthCodeResult?> _obtainCode(
  BuildContext context, {
  required Uri uri,
  required String redirectUri,
  required String expectedState,
}) async {
  if (kIsWeb) return _manualCode(context, uri);
  final OAuthCodeListener listener = await startOAuthCodeListener(
    provider: OAuthProviderLabel.googleDrive,
    port: AppConstants.googleOAuthDesktopCallbackPort,
    expectedPath: Uri.parse(redirectUri).path,
    expectedState: expectedState,
  );
  try {
    final bool opened = await launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
    );
    if (!opened) {
      await listener.cancel();
      return null;
    }
  } catch (_) {
    await listener.cancel();
    rethrow;
  }
  return waitForGoogleDriveOAuthCallback(listener);
}

@visibleForTesting
Future<OAuthCodeResult?> waitForGoogleDriveOAuthCallback(
  OAuthCodeListener listener,
) async {
  try {
    // `await` is essential here. Returning listener.wait() directly from a
    // try/finally executes finally immediately and closes the callback server
    // before the browser can reach it.
    return await listener.wait();
  } finally {
    await listener.cancel();
  }
}

Future<OAuthCodeResult?> _manualCode(BuildContext context, Uri uri) async {
  String input = '';
  return showDialog<OAuthCodeResult>(
    context: context,
    builder: (BuildContext dialogContext) => AlertDialog(
      title: Text(context.t('Google Drive')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            context.t(
              'Open Google, then paste the returned link or code here.',
            ),
          ),
          const SizedBox(height: 12),
          TextField(onChanged: (String value) => input = value),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text(context.t('Cancel')),
        ),
        OutlinedButton(
          onPressed: () => launchUrl(uri, mode: LaunchMode.externalApplication),
          child: Text(context.t('Open Google')),
        ),
        FilledButton(
          onPressed: () {
            final Uri? pasted = Uri.tryParse(input.trim());
            final String code = pasted?.queryParameters['code'] ?? input.trim();
            final String? state = pasted?.queryParameters['state'];
            if (code.isNotEmpty) {
              Navigator.of(
                dialogContext,
              ).pop(OAuthCodeResult(code: code, state: state));
            }
          },
          child: Text(context.t('Continue')),
        ),
      ],
    ),
  );
}
