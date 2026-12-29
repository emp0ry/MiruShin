import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase/supabase.dart';

import '../../../app/app_routes.dart';
import '../../../app/localization/app_localizations.dart';
import '../../../app/navigation_helpers.dart';
import '../../../app/theme/app_spacing.dart';
import '../../../core/platform/private_qa.dart';
import '../../../core/platform/url_opener.dart';
import '../../../core/widgets/compact_switch.dart';
import '../../reader/reader_repository.dart';
import '../../reader/reader_sync_setting.dart';
import '../../settings/presentation/mirushin_backup_file.dart';
import '../../settings/presentation/widgets/settings_widgets.dart';
import '../application/mirushin_id_controller.dart';
import '../application/portable_journal.dart';
import '../data/auth_attempt.dart';
import '../data/mirushin_id_client.dart';
import 'connection_sync.dart';
import 'public_addon_section.dart';

class MirushinIdSection extends ConsumerWidget {
  const MirushinIdSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(mirushinIdProvider);
    if (account == null) return const SizedBox.shrink();
    if (!PrivateQa.allowAccountCallback) {
      return SettingsSection(
        title: 'MiruShin ID',
        icon: Icons.person_outline_rounded,
        children: [
          Text(
            context.t(
              'Use the private macOS or Web build for MiruShin ID. This QA profile has no sign-in callback.',
            ),
          ),
        ],
      );
    }
    return ListenableBuilder(
      listenable: account,
      builder: (context, child) => SettingsSection(
        title: 'MiruShin ID',
        icon: Icons.person_outline_rounded,
        children: [
          Text(
            account.user?.email ??
                context.t(
                  'Use a separate account to sync selected MiruShin settings.',
                ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              onPressed: () => openMirushinAccount(context),
              icon: const Icon(Icons.manage_accounts_outlined),
              label: Text(
                context.t(account.user == null ? 'Sign in' : 'Manage account'),
              ),
            ),
          ),
          if (account.user == null &&
              !account.client.config.registrationEnabled)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                context.t('New account registration is currently unavailable.'),
              ),
            ),
        ],
      ),
    );
  }
}

Future<void> openMirushinAccount(BuildContext context) {
  final router = GoRouter.maybeOf(context);
  if (router != null) return router.push<void>(AppRoutes.account);
  // The account section can also be embedded in a standalone MaterialApp.
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(builder: (_) => const MirushinAccountPage()),
  );
}

class MirushinAccountPage extends ConsumerWidget {
  const MirushinAccountPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(mirushinIdProvider);
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(
          onPressed: () => goBackOrGo(context, AppRoutes.settingsConnections),
        ),
        title: const Text('MiruShin ID'),
      ),
      body: account == null
          ? Center(
              child: Text(context.t('MiruShin ID is unavailable. Try again.')),
            )
          : !PrivateQa.allowAccountCallback
          ? const SafeArea(child: MirushinIdSection())
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 580),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
                    child: ListenableBuilder(
                      listenable: account,
                      builder: (context, _) => _AccountForm(account: account),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

enum _FormMode { signIn, register, verify, recover, recoveryCode, password }

class _AccountForm extends StatefulWidget {
  const _AccountForm({required this.account});

  final MirushinIdController account;

  @override
  State<_AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends State<_AccountForm> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  _FormMode _mode = _FormMode.signIn;
  final _confirmation = TextEditingController();
  AuthAttempt? _pending;
  bool get _busy => _pending != null;
  bool _accepted = false;
  bool _visible = false;
  Timer? _countdown;
  int _remaining = 0;
  String? _recipient;

  void _cooldown() {
    _countdown?.cancel();
    final until = DateTime.now().add(MirushinIdConfig.resendInterval);
    _remaining = MirushinIdConfig.resendInterval.inSeconds;
    _countdown = Timer.periodic(const Duration(seconds: 1), (timer) {
      setState(
        () => _remaining = until
            .difference(DateTime.now())
            .inSeconds
            .clamp(0, 300),
      );
      if (_remaining == 0) timer.cancel();
    });
  }

  void _cancel() {
    final attempt = _pending;
    if (attempt == null) return;
    attempt.cancel();
    client.cancelBrowser();
    _pending = null;
  }

  ReturnIssue? _returnIssue;
  String? _message;
  String? _stage;

  MirushinIdController get model => widget.account;
  MirushinIdClient get client => model.client;

  @override
  void dispose() {
    _cancel();
    _countdown?.cancel();
    _confirmation.dispose();
    _email.dispose();
    _password.dispose();
    _code.dispose();
    super.dispose();
  }

  void _select(_FormMode mode) {
    setState(() {
      _mode = mode;
      _returnIssue = null;
      _message = null;
      _password.clear();
      _confirmation.clear();
      _visible = false;
      _accepted = false;
      _recipient = null;
      _code.clear();
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    final attempt = AuthAttempt();
    setState(() {
      _pending = attempt;
      _stage = null;
      _returnIssue = null;
      _message = null;
    });
    String? message;
    ReturnIssue? issue;
    try {
      await attempt.run(action);
    } on AccountDeadline {
      message = 'The browser did not return in time. Start a new sign-in.';
    } on AccountReturnError catch (error) {
      issue = error.issue;
      message = switch (issue) {
        ReturnIssue.signupClosed =>
          'New registrations are closed. Choose a Google account already linked to MiruShin ID.',
        ReturnIssue.providerRejected =>
          'The sign-in provider declined this request. Check the selected account.',
        ReturnIssue.expired =>
          'The sign-in request expired. Start a new sign-in.',
        _ => 'The browser response did not match this request. Try again.',
      };
    } on AuthCancelled {
      message = 'Cancelled. You can try again.';
    } on TimeoutException {
      message = _stage == 'Complete verification in your browser.'
          ? 'The browser did not return in time. Start a new sign-in.'
          : 'The request timed out. Try again.';
    } on PlatformException catch (error) {
      if (error.code == 'challenge_invalid_url') issue = ReturnIssue.launch;
      if (error.code == 'challenge_rejected') {
        issue = switch (error.details) {
          'authority' => ReturnIssue.nativeAuthority,
          'route' => ReturnIssue.nativeRoute,
          'missing' => ReturnIssue.nativeMissing,
          'duplicate' => ReturnIssue.nativeDuplicate,
          _ => ReturnIssue.nativeAttempt,
        };
      }
      message = switch (error.code) {
        'challenge_canceled' =>
          'The browser closed without returning. Try again.',
        'challenge_timeout' =>
          'The browser did not return in time. Start a new sign-in.',
        'challenge_invalid_url' || 'challenge_rejected' =>
          'The browser response did not match this request. Try again.',
        _ => 'Could not open the verification window. Try again.',
      };
    } on PostgrestException catch (error) {
      message = error.code == '42501'
          ? 'Sign in again to continue.'
          : 'MiruShin ID is unavailable. Try again.';
    } on AuthException catch (error) {
      if (!mounted || attempt.stopped) return;
      if (error.code == 'email_not_confirmed' && _mode == _FormMode.signIn) {
        _select(_FormMode.verify);
        _recipient = _email.text.trim();
      }
      message = switch (error.code) {
        'weak_password' =>
          'Use 12 or more characters with uppercase, lowercase and a number.',
        'email_not_confirmed' => 'Enter the code from your email.',
        'captcha_failed' =>
          'The server rejected the security check. Complete a new check.',
        'email_address_invalid' ||
        'validation_failed' => 'Check your email address and password.',
        'email_provider_disabled' => 'Registration is currently closed.',
        'over_email_send_rate_limit' ||
        'over_request_rate_limit' => 'Too many requests. Try again later.',
        'signup_disabled' => 'Registration is currently closed.',
        _
            when _mode == _FormMode.register &&
                client.config.environment == 'staging' &&
                error.message.startsWith('Registration is') =>
          'Staging admission denied. Check your invitation and try again later.',
        _
            when _mode == _FormMode.register &&
                error.message.toLowerCase().contains('sending confirmation') =>
          'Could not send the confirmation email. Try resending the code.',
        _ when _mode == _FormMode.register =>
          'Could not create the account. Check the details and try again.',
        _ => 'Check your credentials or code and try again.',
      };
    } on Object {
      message = 'MiruShin ID is unavailable. Try again.';
    } finally {
      attempt.cancel();
      if (mounted && _pending == attempt) {
        model.reconcileSession();
        setState(() {
          _pending = null;
          _returnIssue = issue;
          if (message != null) _message = message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = model.user;
    final snapshot = model.account;
    final signedIn = user != null && _mode == _FormMode.signIn;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSection(
          title: signedIn ? 'Manage account' : _title,
          icon: signedIn
              ? Icons.person_outline_rounded
              : Icons.lock_outline_rounded,
          children: [
            if (model.initializing)
              const LinearProgressIndicator()
            else if (signedIn)
              ..._profile(user, snapshot)
            else
              ..._form(),
            if (_busy) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
              if (_stage case final status?) Text(context.t(status)),
              if (!signedIn)
                TextButton.icon(
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() {
                    _cancel();
                    _message = 'Cancelled. You can try again.';
                  }),
                  label: Text(context.t('Cancel')),
                ),
            ],
            if (_message != null) ...[
              const SizedBox(height: 8),
              Semantics(
                identifier: 'mirushin-id-status',
                liveRegion: true,
                child: Text(
                  [
                    context.t(_message!),
                    if (_returnIssue case final issue?) 'ID · ${issue.name}',
                  ].join('\n'),
                ),
              ),
            ],
            if (model.storageError)
              Text(
                context.t(
                  'This device could not save or restore your sign-in.',
                ),
              ),
          ],
        ),
        if (signedIn)
          SettingsSection(
            title: 'Age confirmation',
            icon: Icons.shield_outlined,
            children: [
              SettingsRow(
                title: 'Age confirmation',
                subtitle: switch (snapshot?['age']) {
                  'adult_self_attested' =>
                    'You stated that you are 18 or older.',
                  'underage' => 'You stated that you are under 18.',
                  _ => 'You haven’t confirmed your age.',
                },
                trailing: snapshot?['age'] == 'unknown'
                    ? OutlinedButton(
                        onPressed: _busy ? null : () => _run(_confirmAge),
                        child: Text(context.t('Confirm age')),
                      )
                    : null,
              ),
            ],
          ),
      ],
    );
  }

  String get _title => switch (_mode) {
    _FormMode.signIn => 'Sign in',
    _FormMode.register => 'Create account',
    _FormMode.verify => 'Confirm email',
    _FormMode.recover => 'Forgot password?',
    _FormMode.recoveryCode => 'Verify recovery code',
    _FormMode.password => 'New password',
  };

  bool get _newPassword =>
      _mode == _FormMode.register || _mode == _FormMode.password;
  bool get _emailCode =>
      _mode == _FormMode.verify || _mode == _FormMode.recoveryCode;

  List<Widget> _form() {
    final label = switch (_mode) {
      _FormMode.recover => 'Send recovery code',
      _FormMode.password => 'Save password',
      _ => _title,
    };
    return [
      if (_mode == _FormMode.register && client.config.environment == 'staging')
        Text(
          context.t(
            'Private testing requires an active invitation for this email. Registration may be closed.',
          ),
        ),
      if (_mode == _FormMode.signIn)
        Text(
          context.t(
            'Use a separate account to sync selected MiruShin settings.',
          ),
        ),
      if (kIsWeb && _mode == _FormMode.signIn)
        Text(
          context.t(
            'This browser remembers your sign-in. Sign out when using a shared device.',
          ),
        ),
      if (_recipient != null) ...[
        Text(context.t('Enter the code from your email.')),
        SelectableText(_recipient!),
        TextButton(
          onPressed: _busy
              ? null
              : () => setState(() {
                  _recipient = null;
                  _code.clear();
                }),
          child: Text(context.t('Change email address')),
        ),
      ] else if (_mode != _FormMode.password)
        _field(
          _email,
          'Email',
          id: 'email',
          keyboard: TextInputType.emailAddress,
        ),
      if (_newPassword || _mode == _FormMode.signIn)
        _field(
          _password,
          _mode == _FormMode.password ? 'New password' : 'Password',
          id: 'password',
          secret: true,
        ),
      if (_newPassword) ...[
        const SizedBox(height: 6),
        Text(
          context.t(
            'Use 12 or more characters with uppercase, lowercase and a number.',
          ),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        _field(
          _confirmation,
          'Confirm password',
          id: 'confirmation',
          secret: true,
        ),
      ],
      if (_mode == _FormMode.register) ...[
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(
            context.t('I accept the Terms of Use and Privacy Policy.'),
          ),
          value: _accepted,
          onChanged: _busy
              ? null
              : (value) => setState(() => _accepted = value == true),
        ),
        Wrap(
          children: [
            for (final (text, path) in [
              ('Terms of Use', 'terms'),
              ('Privacy Policy', 'privacy'),
            ])
              TextButton(
                onPressed: () =>
                    openExternalUrl('https://mirushin.emp0ry.com/$path'),
                child: Text(context.t(text)),
              ),
          ],
        ),
      ],
      if (_emailCode)
        _field(_code, 'Email code', id: 'code', keyboard: TextInputType.number),
      const SizedBox(height: 16),
      Semantics(
        identifier: 'mirushin-id-submit-${_mode.name}',
        child: FilledButton(
          style: _authStyle(context),
          onPressed: _busy ? null : () => _run(_submit),
          child: Text(context.t(label)),
        ),
      ),
      if (_mode == _FormMode.signIn && client.config.supportsGoogle) ...[
        const SizedBox(height: AppSpacing.md),
        OutlinedButton(
          style: _authStyle(context),
          onPressed: _busy
              ? null
              : () => _run(() {
                  setState(
                    () => _stage = 'Continue with Google in your browser.',
                  );
                  return client.startGoogle();
                }),
          child: Text(context.t('Continue with Google')),
        ),
      ],
      if (_mode == _FormMode.signIn && !client.config.registrationEnabled)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            context.t('New account registration is currently unavailable.'),
          ),
        ),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          if (_mode == _FormMode.signIn) ...[
            if (client.config.registrationEnabled)
              _modeButton('Create account', _FormMode.register),
            _modeButton('Forgot password?', _FormMode.recover),
          ] else ...[
            if (_mode == _FormMode.recover) ...[
              _modeButton('I have a recovery code', _FormMode.recoveryCode),
              _modeButton('I have a confirmation code', _FormMode.verify),
            ],
            if (_emailCode)
              TextButton(
                onPressed: _busy || _remaining > 0
                    ? null
                    : () => _run(_resendConfirmation),
                child: Text(
                  [
                    context.t('Resend code'),
                    if (_remaining > 0) '($_remaining)',
                  ].join(' '),
                ),
              ),
            _modeButton(
              model.user == null ? 'Back to sign in' : 'Back',
              _FormMode.signIn,
            ),
          ],
        ],
      ),
    ];
  }

  ButtonStyle _authStyle(BuildContext context) =>
      _primaryStyle(context).copyWith(
        minimumSize: const WidgetStatePropertyAll(Size(0, 48)),
        shape: Theme.of(context).filledButtonTheme.style?.shape,
      );

  ButtonStyle _primaryStyle(BuildContext context) => FilledButton.styleFrom(
    textStyle: Theme.of(
      context,
    ).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
  );

  Widget _modeButton(String label, _FormMode mode) => Semantics(
    identifier: 'mirushin-id-open-${mode.name}',
    child: TextButton(
      onPressed: _busy ? null : () => _select(mode),
      child: Text(context.t(label)),
    ),
  );

  Widget _field(
    TextEditingController controller,
    String label, {
    required String id,
    bool secret = false,
    TextInputType? keyboard,
  }) => Padding(
    key: ValueKey(id),
    padding: const EdgeInsets.only(top: 8),
    child: Semantics(
      identifier: 'mirushin-id-$id',
      child: TextField(
        controller: controller,
        enabled: !_busy,
        autofillHints: [
          switch (id) {
            'email' => AutofillHints.email,
            'code' => AutofillHints.oneTimeCode,
            _ =>
              _newPassword ? AutofillHints.newPassword : AutofillHints.password,
          },
        ],
        decoration: InputDecoration(
          labelText: context.t(label),
          suffixIcon: id != 'password'
              ? null
              : IconButton(
                  tooltip: context.t(
                    _visible ? 'Hide password' : 'Show password',
                  ),
                  icon: Icon(
                    _visible
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                  ),
                  onPressed: () => setState(() => _visible = !_visible),
                ),
        ),
        onSubmitted: (_) => _run(_submit),
        keyboardType: keyboard,
        obscureText: secret && !_visible,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
      ),
    ),
  );

  /// Every title with a place in the cloud, by the key of its position.
  Map<String, String> _savedPlaces() {
    String number(double part) =>
        part == part.roundToDouble() ? '${part.round()}' : '$part';
    String place(String key, int season, double part, String detail) => [
      key.contains('.manga.')
          ? '${context.t("Chapter")} ${number(part)}'
          : 'S$season E${number(part)}',
      if (detail.isNotEmpty) detail,
    ].join(' · ');
    return {
      for (final MapEntry(:key, :value) in model.choices.entries)
        key: place(
          key,
          value.season,
          value.number,
          value.percent > 0 ? '${value.percent}%' : '',
        ),
      for (final MapEntry(:key, :value) in model.resumes.entries)
        if (parseResume(value) case final point?)
          key: place(
            key,
            point.season,
            point.part,
            key.contains('.manga.')
                ? '${context.t("Page")} ${point.offset + 1}'
                : '${Duration(seconds: point.offset)}'.split('.').first,
          ),
    };
  }

  List<Widget> _profile(User user, Map<String, dynamic>? snapshot) {
    final saved = _savedPlaces();
    final providers = user.identities
        ?.map(
          (identity) => switch (identity.provider) {
            'email' => context.t('Email'),
            'google' => 'Google',
            _ => context.t('Other login provider'),
          },
        )
        .toSet()
        .join(', ');
    return [
      SettingsRow(
        title: user.email ?? 'MiruShin ID',
        subtitle: user.emailConfirmedAt == null
            ? 'Email confirmation pending'
            : 'Email confirmed',
      ),
      if (providers?.isNotEmpty == true)
        SettingsRow(title: 'Connected login providers', subtitle: providers),
      if (snapshot != null)
        SettingsRow(
          title: 'Username',
          subtitle: snapshot['username'] as String?,
          trailing: OutlinedButton(
            onPressed: _busy ? null : () => _run(_editUsername),
            child: Text(context.t('Edit')),
          ),
        ),
      SettingsRow(
        title: 'Sync settings',
        subtitle: snapshot?['settings_enabled'] == false
            ? 'Cloud settings are temporarily paused.'
            : 'Sync theme, accent, startup page and layout preferences.',
        trailing: CompactSwitch(
          value: model.syncEnabled,
          onChanged: _busy
              ? null
              : (value) => _run(() async {
                  if (value) {
                    final approved = await showDialog<bool>(
                      context: context,
                      builder: (dialog) => AlertDialog(
                        title: Text(dialog.t('Sync settings')),
                        content: Text(
                          dialog.t(
                            'Use the cloud settings on this device if available. Otherwise, upload this device’s theme and layout settings.',
                          ),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(dialog),
                            child: Text(dialog.t('Cancel')),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(dialog, true),
                            child: Text(dialog.t('Sync now')),
                          ),
                        ],
                      ),
                    );
                    if (!mounted ||
                        approved != true ||
                        model.user?.id != user.id) {
                      return;
                    }
                  }
                  await model.setSyncEnabled(value);
                }),
        ),
      ),
      if (model.syncEnabled &&
          (model.viewsEnabled || snapshot?['view_settings'] is Map))
        SettingsRow(
          title: 'Sync search and library',
          subtitle:
              'Sync search languages, tab filters and sorting, AniList title language, start page, airing preferences and progress tracking. Searches and browser permissions stay on this device.',
          trailing: CompactSwitch(
            value: model.viewsEnabled,
            onChanged: _busy
                ? null
                : (value) => _run(() => model.setViewSync(value)),
          ),
        ),
      if (model.syncEnabled &&
          (model.portableEnabled || snapshot?['portable_enabled'] == true)) ...[
        SettingsRow(
          title: 'Resume across devices',
          subtitle: snapshot?['portable_choices'] == 1
              ? 'Sync language, player and reader options, up to 100 positions, and the addon, voiceover and quality of the last 40 titles. Addon addresses are not sent. Install addons on each device.'
              : snapshot?['portable_version'] == 2
              ? 'Sync language, player and reader options, up to 100 positions and 12 addon fingerprints. Configure addons on each device.'
              : 'Sync language, player and reader options, up to 16 positions and 12 addon fingerprints. Configure addons on each device.',
          trailing: CompactSwitch(
            value: model.portableEnabled,
            onChanged: _busy ? null : (v) => _run(() => model.setPortable(v)),
          ),
        ),
        if (model.portableEnabled) ...[
          if (model.canShareAddons)
            PublicAddonSection(model: model, key: ValueKey(user.id)),
          if (model.hasPending) Text(context.t('Waiting to sync')),
          if (model.portableConflict)
            Text(
              context.t(
                'Another device changed the same item. Its saved version was kept.',
              ),
            ),
          if (model.missingAddons > 0)
            Text(
              context.t(
                'Some addons need local setup. Install and approve each one in Addons.',
              ),
            ),
          if (saved.isNotEmpty)
            ExpansionTile(
              key: PageStorageKey('saved-positions-${user.id}'),
              tilePadding: EdgeInsets.zero,
              title: Text(context.t('Saved positions')),
              children: [
                for (final MapEntry(:key, value: place) in saved.entries)
                  ListTile(
                    title: Text(key.substring(2).replaceAll('.', ' · ')),
                    subtitle: Text(place),
                    trailing: IconButton(
                      tooltip: context.t('Remove cloud position'),
                      icon: const Icon(Icons.cloud_off_outlined),
                      onPressed: () => model.forget(key),
                    ),
                  ),
              ],
            ),
        ],
      ],
      if (model.syncEnabled && snapshot?['reader_sync_version'] == 1)
        Consumer(
          builder: (context, ref, _) {
            final store = ref.watch(readerRepositoryProvider);
            if (store == null || store.account != user.id) {
              return const SizedBox.shrink();
            }
            return ReaderSyncSetting(
              store: store,
              builder: (enabled) => SettingsRow(
                title: 'Sync reading position and settings',
                subtitle: 'Bookmarks and history stay on this device.',
                trailing: CompactSwitch(
                  value: enabled,
                  onChanged: _busy
                      ? null
                      : (value) => _run(() async {
                          await store.setConsent(value);
                          if (value) await store.prepare('');
                        }),
                ),
              ),
            );
          },
        ),
      ConnectionSync(
        key: ValueKey('connections-${user.id}'),
        automatic: model.automatic!,
        partyAutomatic: model.partyAutomatic,
        pushAutomatic: model.pushAutomatic,
        discordAutomatic: model.discordAutomatic,
        client: client,
        owner: user.id,
      ),
      if (!model.syncError && snapshot?['settings_enabled'] == true)
        Text(
          context.t(
            model.syncEnabled
                ? 'Cloud sync is active'
                : 'Sync is off on this device',
          ),
        ),
      if (model.lastSyncTime case final time?)
        Text(
          [
            context.t('Last sync time'),
            MaterialLocalizations.of(context).formatShortDate(time),
            MaterialLocalizations.of(context).formatTimeOfDay(
              TimeOfDay.fromDateTime(time),
              alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(
                context,
              ),
            ),
          ].join(' · '),
        ),
      if (model.syncError)
        Text(
          context.t(
            'Cloud settings are unavailable. Your local settings are saved.',
          ),
        ),
      Text(
        context.t(
          'This feature excludes your library, history and downloads. Connections sync only when you choose to save them.',
        ),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          _action('Sync now', model.refresh),
          _action('Change password', () async {
            final email = user.email;
            if (email == null) return;
            _email.text = email;
            _select(_FormMode.recover);
            await _submit();
          }),
          _action('Sign out other devices', () async {
            await client.auth
                .signOut(scope: SignOutScope.others)
                .timeout(MirushinIdClient.requestTimeout);
            if (mounted) {
              setState(() => _message = 'Other devices have been signed out.');
            }
          }),
          _action('Export account data', _export),
          _action('Delete cloud account', _delete),
          _action('Sign out', () async {
            try {
              await model.signOut();
            } finally {
              if (mounted && model.user == null) {
                _email.clear();
                _select(_FormMode.signIn);
              }
            }
          }),
        ],
      ),
    ];
  }

  Widget _action(String label, Future<void> Function() action) =>
      OutlinedButton(
        onPressed: _busy ? null : () => _run(action),
        child: Text(context.t(label)),
      );

  bool _validEmail(String email) {
    if (email.length > 254 ||
        email.startsWith('.') ||
        email.contains('..') ||
        email.contains('.@')) {
      return false;
    }
    return RegExp(
      r'^[^\s@<>(),:;"]{1,64}@(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}$',
    ).hasMatch(email);
  }

  Future<void> _submit() async {
    final email = _email.text.trim();
    final password = _password.text;
    final code = _code.text.trim();
    final attempt = _pending!;
    void invalid(String text) => setState(() => _message = text);
    if (_mode != _FormMode.password && !_validEmail(email)) {
      return invalid('Enter a valid email address.');
    }
    if (_mode == _FormMode.signIn && password.isEmpty) {
      return invalid('Enter your password.');
    }
    if (_newPassword) {
      if (password.isEmpty) return invalid('Enter your password.');
      if (utf8.encode(password).length > 72) {
        return invalid('Use a shorter password. The limit is 72 UTF-8 bytes.');
      }
      if (password.runes.length < 12 ||
          !RegExp('[A-Z]').hasMatch(password) ||
          !RegExp('[a-z]').hasMatch(password) ||
          !RegExp('[0-9]').hasMatch(password)) {
        return invalid(
          'Use 12 or more characters with uppercase, lowercase and a number.',
        );
      }
      if (password != _confirmation.text) {
        return invalid('Passwords do not match.');
      }
    }
    if (_mode == _FormMode.register) {
      if (!client.config.registrationEnabled) {
        return invalid('New account registration is currently unavailable.');
      }
      if (!_accepted) {
        return invalid(
          'Accept the Terms of Use and Privacy Policy to continue.',
        );
      }
    }
    if (_emailCode &&
        (code.length != MirushinIdConfig.codeLength ||
            !RegExp(r'^\d+$').hasMatch(code))) {
      return invalid('Enter the code from your email.');
    }
    String? token;
    if ({
      _FormMode.signIn,
      _FormMode.register,
      _FormMode.recover,
    }.contains(_mode)) {
      if (_mode == _FormMode.register) {
        setState(() => _stage = 'Checking registration availability…');
        await client.checkRegistration();
        attempt.check();
      }
      setState(() => _stage = 'Complete verification in your browser.');
      token = await client.getCaptchaToken();
      attempt.check();
      setState(
        () => _stage = 'Browser response received. Waiting for the server…',
      );
    }
    const timeout = MirushinIdClient.requestTimeout;
    switch (_mode) {
      case _FormMode.signIn:
        await client.auth
            .signInWithPassword(
              email: email,
              password: password,
              captchaToken: token,
            )
            .timeout(timeout);
        attempt.check();
        _password.clear();
      case _FormMode.register:
        await client
            .register(email, password, captchaToken: token)
            .timeout(timeout);
        attempt.check();
        _select(_FormMode.verify);
        _recipient = email;
        _cooldown();
      case _FormMode.verify:
      case _FormMode.recoveryCode:
        final recovery = _mode == _FormMode.recoveryCode;
        await client
            .verifyCode(email, code, recovery: recovery)
            .timeout(timeout);
        attempt.check();
        _select(recovery ? _FormMode.password : _FormMode.signIn);
        if (!recovery) {
          _message =
              'Email confirmed. Cloud sync and age confirmation are optional.';
        }
      case _FormMode.recover:
        await client.auth
            .resetPasswordForEmail(email, captchaToken: token)
            .timeout(timeout);
        attempt.check();
        _select(_FormMode.recoveryCode);
        _recipient = email;
        _cooldown();
        _message =
            'If the account can receive email, a recovery code was sent.';
      case _FormMode.password:
        await client.auth
            .updateUser(UserAttributes(password: password))
            .timeout(timeout);
        attempt.check();
        _select(_FormMode.signIn);
    }
  }

  Future<void> _resendConfirmation() async {
    final email = _email.text.trim();
    if (!_validEmail(email)) {
      setState(() => _message = 'Enter a valid email address.');
      return;
    }
    final attempt = _pending!;
    final token = await client.getCaptchaToken();
    attempt.check();
    final recovery = _mode == _FormMode.recoveryCode;
    try {
      await (recovery
              ? client.auth.resetPasswordForEmail(email, captchaToken: token)
              : client.resendConfirmation(email, captchaToken: token))
          .timeout(MirushinIdClient.requestTimeout);
    } on AuthException catch (error) {
      if (error.code != 'user_not_found' &&
          error.code != 'email_already_confirmed') {
        rethrow;
      }
    }
    attempt.check();
    _recipient = email;
    _cooldown();
    _message = recovery
        ? 'If the account can receive email, a recovery code was sent.'
        : 'If confirmation is needed, a new code was sent.';
  }

  Future<void> _editUsername() async {
    var edited = model.account?['username'] as String? ?? '';
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t('Username')),
        content: TextFormField(
          initialValue: edited,
          onChanged: (value) => edited = value,
          maxLength: 24,
          decoration: InputDecoration(
            helperText: context.t('Use 3–24 letters, numbers or underscores.'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.t('Cancel')),
          ),
          FilledButton(
            style: _primaryStyle(context),
            onPressed: () => Navigator.pop(context, edited.trim()),
            child: Text(context.t('Save')),
          ),
        ],
      ),
    );
    if (value == null) return;
    if (value.isNotEmpty && !RegExp(r'^[A-Za-z0-9_]{3,24}$').hasMatch(value)) {
      if (mounted) {
        setState(() => _message = 'Use 3–24 letters, numbers or underscores.');
      }
      return;
    }
    await client.username(value.isEmpty ? null : value);
    await model.refresh();
  }

  Future<void> _confirmAge() async {
    final owner = model.user?.id;
    final adult = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t('Age confirmation')),
        content: Text(
          context.t(
            'Choose your age group. We save the category and date of your answer.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.t('Cancel')),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.t('Under 18')),
          ),
          FilledButton(
            style: _primaryStyle(context),
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.t('18 or older')),
          ),
        ],
      ),
    );
    if (adult == null || owner == null || model.user?.id != owner) return;
    await client.age(adult);
    await model.refresh();
  }

  Future<void> _export() async {
    final data = await client.export();
    if (!mounted) return;
    await saveMiruShinBackupJson(
      context,
      const JsonEncoder.withIndent('  ').convert(data),
      filename: 'mirushin-id-export.json',
    );
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t('Delete cloud account')),
        content: Text(
          context.t(
            'This permanently deletes your MiruShin ID and cloud settings. Local libraries, downloads and external accounts remain on this device. Sign in again before deleting.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.t('Cancel')),
          ),
          FilledButton(
            style: _primaryStyle(context),
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.t('Delete cloud account')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await client.deleteAccount();
    await model.setSyncEnabled(false);
    await model.signOut();
  }
}
