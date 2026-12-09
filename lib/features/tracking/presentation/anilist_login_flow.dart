import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation/app_page_transition.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/platform/tv_platform.dart';
import '../../../shared/models/anilist_models.dart';
import '../../settings/application/settings_state.dart';
import '../application/anilist_library_provider.dart';
import '../application/tracker_sync_coordinator.dart';
import '../data/anilist_api_client.dart';
import '../data/anilist_oauth_service.dart';
import 'anilist_login_page.dart';

/// Launches the platform-appropriate AniList OAuth flow and, on success,
/// stores the token and refreshes the library providers.
Future<void> loginAniList(BuildContext context, WidgetRef ref) async {
  final SettingsController controller = ref.read(settingsProvider.notifier);
  final SettingsState current = ref.read(settingsProvider);
  final bool isMobile =
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);
  final String clientId = isMobile
      ? current.anilistMobileClientId
      : current.anilistDesktopClientId;
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);

  if (clientId.trim().isEmpty) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(context.t('Configure an AniList client ID first.')),
      ),
    );
    return;
  }

  try {
    final AniListOAuthService oauthService = const AniListOAuthService();
    AniListOAuthResult? oauth;
    final bool useBrowser =
        kIsWeb ||
        (isMobile &&
            !TvPlatform.isAndroidTv &&
            clientId.trim() == AppConstants.aniListMobileClientId);
    final browserResult = useBrowser
        ? await showDialog<({AniListOAuthResult? oauth, bool fallback})>(
            context: context,
            builder: (_) => const _AniListBrowserLoginDialog(),
          )
        : (oauth: null, fallback: true);
    if (!context.mounted || browserResult == null) return;
    if (!browserResult.fallback) {
      oauth = browserResult.oauth;
    } else if (kIsWeb) {
      oauth = await _loginOnWeb(context, oauthService, clientId);
    } else if (isMobile) {
      oauth = await Navigator.of(context).push<AniListOAuthResult>(
        appPageRoute<AniListOAuthResult>(
          (BuildContext ctx) => AniListLoginPage(
            authUrl: oauthService
                .buildImplicitAuthUri(clientId: clientId)
                .toString(),
          ),
        ),
      );
    } else {
      oauth = await oauthService.loginWithDesktopBrowser(
        clientId: clientId,
        port: current.anilistDesktopPort,
      );
    }

    if (oauth == null) {
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(context.t('AniList login canceled or failed.'))),
      );
      return;
    }

    final AniListViewer viewer = await AniListApiClient(
      accessToken: oauth.accessToken,
    ).fetchViewer();
    await controller.connectAniList(oauth: oauth, viewer: viewer);
    if (!context.mounted) return;
    invalidateAniListLibraryProviders(ref.invalidate);
    unawaited(
      ref
          .read(trackerSyncCoordinatorProvider)
          .recheckAniListSession()
          .catchError((Object error) {
            debugPrint(
              'Could not refresh AniList after sign-in (${error.runtimeType}).',
            );
          }),
    );
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          context.tf('AniList connected · {name}', <String, Object?>{
            'name': viewer.name,
          }),
        ),
      ),
    );
  } catch (_) {
    if (!context.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(context.t('Could not connect your AniList account.')),
      ),
    );
  }
}

class _AniListBrowserLoginDialog extends StatefulWidget {
  const _AniListBrowserLoginDialog();

  @override
  State<_AniListBrowserLoginDialog> createState() =>
      _AniListBrowserLoginDialogState();
}

class _AniListBrowserLoginDialogState
    extends State<_AniListBrowserLoginDialog> {
  final CancelToken _availabilityRequest = CancelToken();
  bool? _browserAvailable;
  CancelToken? _cancelToken;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_checkAvailability());
  }

  Future<void> _checkAvailability() async {
    final available = await AniListBrowserLogin().checkAvailability(
      _availabilityRequest,
    );
    if (mounted) setState(() => _browserAvailable = available);
  }

  Future<void> _openBrowser() async {
    final login = AniListBrowserLogin();
    final cancelToken = CancelToken();
    setState(() {
      _cancelToken = cancelToken;
      _error = null;
    });
    try {
      final launched = await launchUrl(
        login.authorizeUri,
        mode: LaunchMode.externalApplication,
        webOnlyWindowName: '_blank',
      );
      if (!mounted) return;
      if (!launched) {
        setState(() => _error = 'Could not open the browser.');
        return;
      }
      final result = await login.waitForLogin(cancelToken);
      if (mounted) Navigator.of(context).pop((oauth: result, fallback: false));
    } on AniListBrowserLoginException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = switch (error) {
          AniListBrowserLoginException(unavailable: true) =>
            'AniList browser sign-in is unavailable.',
          AniListBrowserLoginException(expired: true) =>
            'AniList sign-in expired. Open the browser again.',
          AniListBrowserLoginException(denied: true) =>
            'AniList sign-in was declined.',
          _ => 'Could not connect your AniList account.',
        };
      });
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not connect your AniList account.');
      }
    } finally {
      if (mounted) setState(() => _cancelToken = null);
    }
  }

  @override
  void dispose() {
    _availabilityRequest.cancel();
    _cancelToken?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final waiting = _cancelToken != null;
    final message = switch (_browserAvailable) {
      null => 'Checking AniList browser sign-in…',
      false => 'AniList browser sign-in is unavailable.',
      true when waiting =>
        'Waiting for AniList. Return to MiruShin after approving access.',
      true => 'Open AniList in your browser to connect your account.',
    };
    return AlertDialog(
      title: Text(context.t('Login with AniList')),
      content: Text(context.t(_error ?? message)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.t('Cancel')),
        ),
        TextButton(
          onPressed: () {
            _cancelToken?.cancel();
            Navigator.of(context).pop((oauth: null, fallback: true));
          },
          child: Text(
            context.t(kIsWeb ? 'Enter token manually' : 'Use in-app login'),
          ),
        ),
        FilledButton(
          onPressed: waiting || _browserAvailable != true ? null : _openBrowser,
          child: Text(context.t('Open AniList')),
        ),
      ],
    );
  }
}

Future<AniListOAuthResult?> _loginOnWeb(
  BuildContext context,
  AniListOAuthService oauthService,
  String clientId,
) async {
  final Uri authUri = oauthService.buildImplicitAuthUri(clientId: clientId);
  String rawInput = '';
  String? errorText;
  return showDialog<AniListOAuthResult>(
    context: context,
    builder: (BuildContext dialogContext) {
      return StatefulBuilder(
        builder: (BuildContext ctx, StateSetter setState) {
          return AlertDialog(
            title: Text(ctx.t('Login with AniList')),
            content: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 560,
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.55,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      ctx.t(
                        'Web cannot listen on localhost. Open AniList, approve access, then paste the redirected URL or access_token here.',
                      ),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    TextField(
                      minLines: 1,
                      maxLines: 4,
                      onChanged: (String value) => rawInput = value,
                      decoration: InputDecoration(
                        labelText: ctx.t('AniList access token'),
                        errorText: errorText,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text(ctx.t('Cancel')),
              ),
              OutlinedButton.icon(
                onPressed: () =>
                    launchUrl(authUri, mode: LaunchMode.externalApplication),
                icon: const Icon(Icons.open_in_new_rounded),
                label: Text(ctx.t('Open AniList')),
              ),
              FilledButton.icon(
                onPressed: () {
                  final AniListOAuthResult? result = _parseToken(rawInput);
                  if (result == null) {
                    setState(() {
                      errorText = ctx.t('Paste a valid AniList access token.');
                    });
                    return;
                  }
                  Navigator.of(dialogContext).pop(result);
                },
                icon: const Icon(Icons.check_rounded),
                label: Text(ctx.t('Connect account')),
              ),
            ],
          );
        },
      );
    },
  );
}

AniListOAuthResult? _parseToken(String rawInput) {
  final String raw = rawInput.trim();
  if (raw.isEmpty) return null;
  String token = raw;
  String? expiresIn;
  final int fragmentIndex = raw.indexOf('#');
  final int queryIndex = raw.indexOf('?');
  final String rawParams = fragmentIndex >= 0
      ? raw.substring(fragmentIndex + 1)
      : queryIndex >= 0
      ? raw.substring(queryIndex + 1)
      : raw;
  if (rawParams.contains('access_token=')) {
    try {
      final Map<String, String> params = Uri.splitQueryString(rawParams);
      token = params['access_token'] ?? '';
      expiresIn = params['expires_in'];
    } catch (_) {
      return null;
    }
  }
  if (token.trim().isEmpty || token.contains(' ')) return null;
  final int validSeconds = int.tryParse(expiresIn ?? '') ?? 31536000;
  return AniListOAuthResult(
    accessToken: token.trim(),
    expiresAt: DateTime.now().add(Duration(seconds: validSeconds)),
  );
}
