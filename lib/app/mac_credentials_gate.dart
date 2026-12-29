import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../core/platform/native_exit_handshake.dart';
import '../core/security/mac_credentials.dart';
import '../core/utils/settings_preferences.dart';
import 'localization/app_localizations.dart';
import 'theme/app_theme.dart';

class MacCredentialsGate extends StatefulWidget {
  const MacCredentialsGate({
    super.key,
    required this.credentials,
    required this.child,
  });
  final MacCredentials credentials;
  final Widget child;

  @override
  State<MacCredentialsGate> createState() => _MacCredentialsGateState();
}

class _MacCredentialsGateState extends State<MacCredentialsGate> {
  @override
  void initState() {
    super.initState();
    // Cmd-Q can arrive while the user is deciding. No providers or databases
    // have opened yet. MiruShinApp replaces this handler when it mounts.
    NativeExitHandshake().attach(() async {});
    unawaited(widget.credentials.open());
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.credentials;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        if (store.access == MacAccess.ready) return widget.child;
        final language = store.preferences.get(
          SettingsPreferences.appLanguageKey,
        );
        final locale = language is String
            ? Locale(language.split('-').first)
            : null;
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.dark(locale: locale),
          locale: AppLocalizations.supportedLocales.contains(locale)
              ? locale
              : null,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: Scaffold(
            body: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(28),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 450),
                  child: Builder(builder: (context) => _panel(context, store)),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _panel(BuildContext context, MacCredentials store) {
    final theme = Theme.of(context);
    final busy = store.access == MacAccess.checking;
    final failed = store.access == MacAccess.failed;
    final migrate = store.access == MacAccess.migrate;
    if (busy && store.count == 0) {
      return const Center(child: CircularProgressIndicator());
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: Icon(
            failed ? Icons.lock_outline_rounded : Icons.key_rounded,
            color: theme.colorScheme.primary,
            size: 38,
          ),
        ),
        const SizedBox(height: 18),
        Text(
          context.t('Saved connections'),
          style: theme.textTheme.headlineSmall,
        ),
        const SizedBox(height: 10),
        if (busy) ...[
          Text(
            context.tf('Moving connections · {done} of {count}', {
              'done': store.completed,
              'count': store.count,
            }),
          ),
          const SizedBox(height: 12),
          LinearProgressIndicator(value: store.completed / store.count),
        ] else ...[
          Text(
            failed
                ? context.t(
                    'MiruShin could not open the login keychain. You can retry without restarting.',
                  )
                : migrate
                ? context.tf(
                    'MiruShin will move {count} saved items into one Keychain entry. macOS may ask for each item. Old entries are removed only after the new copy is verified.',
                    {'count': store.count},
                  )
                : context.t(
                    'After an update, macOS may ask you to allow MiruShin to use your saved connections.',
                  ),
          ),
          const SizedBox(height: 10),
          Text(
            context.t(
              'Only enter your login keychain password in the macOS dialog.',
            ),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: () => store.open(requested: true),
            child: Text(
              failed
                  ? context.t('Retry')
                  : migrate
                  ? context.t('Move saved connections')
                  : context.t('Open Keychain'),
            ),
          ),
          if (store.canStartFresh) ...[
            const SizedBox(height: 10),
            OutlinedButton(
              onPressed: store.startFresh,
              child: Text(context.t('Set up new connections')),
            ),
            Text(
              context.t(
                'You will need to sign in again. The old entries stay in Keychain and MiruShin will stop using them.',
              ),
              style: theme.textTheme.bodySmall,
            ),
          ],
          const SizedBox(height: 16),
          TextButton(
            onPressed: store.continueTemporarily,
            child: Text(context.t('Open for this session only')),
          ),
          Text(
            context.t(
              'Saved connections stay locked. New sign-ins and preference changes will be forgotten when you quit.',
            ),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ],
    );
  }
}

/// Keep the router mounted while showing a failed save or temporary session.
class MacCredentialNotice extends StatelessWidget {
  const MacCredentialNotice({
    super.key,
    required this.credentials,
    required this.child,
  });
  final MacCredentials credentials;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      ListenableBuilder(
        listenable: credentials,
        builder: (context, _) {
          if (!credentials.temporary && !credentials.writeFailed) {
            return const SizedBox.shrink();
          }
          return Material(
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  const Icon(Icons.lock_outline_rounded, size: 18),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      credentials.temporary
                          ? context.t(
                              'Temporary session. Restart MiruShin to unlock your saved connections.',
                            )
                          : context.t(
                              'Keychain could not save your changes. Retry before quitting.',
                            ),
                    ),
                  ),
                  if (credentials.writeFailed)
                    TextButton(
                      onPressed: credentials.retrySave,
                      child: Text(context.t('Retry')),
                    ),
                ],
              ),
            ),
          );
        },
      ),
      Expanded(child: child),
    ],
  );
}
