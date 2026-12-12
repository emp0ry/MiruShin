import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase/supabase.dart';

import '../../../app/localization/app_localizations.dart';
import '../../settings/presentation/mirushin_backup_file.dart';
import '../../settings/presentation/widgets/settings_widgets.dart';
import '../application/mirushin_id_controller.dart';
import '../data/mirushin_id_client.dart';

class MirushinIdSection extends ConsumerWidget {
  const MirushinIdSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(mirushinIdProvider);
    if (account == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: account,
      builder: (context, child) => _AccountForm(account: account),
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
  bool _busy = false;
  String? _message;

  MirushinIdController get model => widget.account;
  MirushinIdClient get client => model.client;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _code.dispose();
    super.dispose();
  }

  void _select(_FormMode mode) {
    setState(() {
      _mode = mode;
      _message = null;
      _password.clear();
      _code.clear();
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    String? message;
    try {
      await action();
    } on PostgrestException catch (error) {
      message = error.code == '42501'
          ? 'Sign in again to continue.'
          : 'MiruShin ID is unavailable. Try again.';
    } on AuthException catch (error) {
      message = switch (error.code) {
        'weak_password' =>
          'Use 12 or more characters with uppercase, lowercase and a number.',
        'email_not_confirmed' =>
          'Check your credentials or code and try again.',
        'captcha_failed' => 'Complete the security check and try again.',
        'over_email_send_rate_limit' ||
        'over_request_rate_limit' => 'Too many requests. Try again later.',
        'signup_disabled' => 'Registration is currently closed.',
        _ => 'Check your credentials or code and try again.',
      };
    } on Object {
      message = 'MiruShin ID is unavailable. Try again.';
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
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
          title: 'MiruShin ID',
          icon: Icons.person_outline_rounded,
          children: [
            if (model.initializing)
              const LinearProgressIndicator()
            else if (signedIn)
              ..._profile(user, snapshot)
            else
              ..._form(),
            if (_message != null) ...[
              const SizedBox(height: 8),
              Semantics(
                identifier: 'mirushin-id-status',
                liveRegion: true,
                child: Text(context.t(_message!)),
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

  List<Widget> _form() {
    final emailCode =
        _mode == _FormMode.verify || _mode == _FormMode.recoveryCode;
    final needsPassword = {
      _FormMode.signIn,
      _FormMode.register,
      _FormMode.password,
    }.contains(_mode);
    final label = switch (_mode) {
      _FormMode.signIn => 'Sign in',
      _FormMode.register => 'Create account',
      _FormMode.verify => 'Confirm email',
      _FormMode.recover => 'Send recovery code',
      _FormMode.recoveryCode => 'Verify recovery code',
      _FormMode.password => 'Save password',
    };
    return [
      if (_mode == _FormMode.signIn)
        Text(
          context.t(
            'Use a separate account to sync selected MiruShin settings.',
          ),
        ),
      if (_mode != _FormMode.password)
        _field(
          _email,
          'Email',
          id: 'email',
          keyboard: TextInputType.emailAddress,
        ),
      if (needsPassword)
        _field(
          _password,
          _mode == _FormMode.password ? 'New password' : 'Password',
          id: 'password',
          secret: true,
        ),
      if (emailCode)
        _field(_code, 'Email code', id: 'code', keyboard: TextInputType.number),
      if (_mode == _FormMode.verify)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            onPressed: _busy ? null : () => _run(_resendConfirmation),
            child: Text(context.t('Send another confirmation code')),
          ),
        ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          Semantics(
            identifier: 'mirushin-id-submit-${_mode.name}',
            child: FilledButton(
              style: _primaryStyle(context),
              onPressed: _busy ? null : () => _run(_submit),
              child: Text(context.t(label)),
            ),
          ),
          if (_mode == _FormMode.signIn) ...[
            _modeButton('Create account', _FormMode.register),
            _modeButton('Confirm email', _FormMode.verify),
            _modeButton('Forgot password?', _FormMode.recover),
            if (client.config.supportsGoogle)
              OutlinedButton(
                onPressed: _busy ? null : () => _run(client.startGoogle),
                child: Text(context.t('Continue with Google')),
              ),
          ] else ...[
            if (_mode == _FormMode.recover)
              _modeButton('I have a recovery code', _FormMode.recoveryCode),
            _modeButton('Back to sign in', _FormMode.signIn),
          ],
        ],
      ),
    ];
  }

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
    padding: const EdgeInsets.only(top: 8),
    child: Semantics(
      identifier: 'mirushin-id-$id',
      child: TextField(
        controller: controller,
        enabled: !_busy,
        decoration: InputDecoration(labelText: context.t(label)),
        keyboardType: keyboard,
        obscureText: secret,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
      ),
    ),
  );

  List<Widget> _profile(User user, Map<String, dynamic>? snapshot) {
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
        trailing: Switch.adaptive(
          value: model.syncEnabled,
          onChanged: _busy
              ? null
              : (value) => _run(() => model.setSyncEnabled(value)),
        ),
      ),
      if (model.syncError)
        Text(
          context.t(
            'Cloud settings are unavailable. Your local settings are saved.',
          ),
        ),
      Text(
        context.t(
          'Your library, history, downloads and tracker accounts stay separate from MiruShin ID.',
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
            await client.auth.signOut().timeout(
              MirushinIdClient.requestTimeout,
            );
            if (mounted) _select(_FormMode.signIn);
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

  Future<void> _submit() async {
    final email = _email.text.trim();
    final password = _password.text;
    final code = _code.text.trim();
    if (_mode != _FormMode.password &&
        (!email.contains('@') || email.length > 254)) {
      setState(() => _message = 'Enter a valid email address.');
      return;
    }
    if ((_mode == _FormMode.verify || _mode == _FormMode.recoveryCode) &&
        !RegExp(r'^\d{6,10}$').hasMatch(code)) {
      setState(() => _message = 'Enter the code from your email.');
      return;
    }
    switch (_mode) {
      case _FormMode.signIn:
        await client.auth
            .signInWithPassword(
              email: email,
              password: password,
              captchaToken: await client.getCaptchaToken(),
            )
            .timeout(MirushinIdClient.requestTimeout);
      case _FormMode.register:
        await client
            .register(
              email,
              password,
              captchaToken: await client.getCaptchaToken(),
            )
            .timeout(MirushinIdClient.requestTimeout);
        if (mounted) _select(_FormMode.verify);
      case _FormMode.verify:
        await client
            .verifyCode(email, code, recovery: false)
            .timeout(MirushinIdClient.requestTimeout);
        if (mounted) _select(_FormMode.signIn);
      case _FormMode.recover:
        await client.auth
            .resetPasswordForEmail(
              email,
              captchaToken: await client.getCaptchaToken(),
            )
            .timeout(MirushinIdClient.requestTimeout);
        if (mounted) {
          _select(_FormMode.recoveryCode);
          setState(
            () => _message =
                'If the account can receive email, a recovery code was sent.',
          );
        }
      case _FormMode.recoveryCode:
        await client
            .verifyCode(email, code, recovery: true)
            .timeout(MirushinIdClient.requestTimeout);
        if (mounted) _select(_FormMode.password);
      case _FormMode.password:
        await client.auth
            .updateUser(UserAttributes(password: password))
            .timeout(MirushinIdClient.requestTimeout);
        if (mounted) _select(_FormMode.signIn);
    }
  }

  Future<void> _resendConfirmation() async {
    final email = _email.text.trim();
    if (!email.contains('@') || email.length > 254) {
      setState(() => _message = 'Enter a valid email address.');
      return;
    }
    final captchaToken = await client.getCaptchaToken();
    try {
      await client
          .resendConfirmation(email, captchaToken: captchaToken)
          .timeout(MirushinIdClient.requestTimeout);
    } on AuthException catch (error) {
      // Keep the response the same for missing and already confirmed accounts.
      if (error.code != 'user_not_found' &&
          error.code != 'email_already_confirmed') {
        rethrow;
      }
    }
    if (mounted) {
      setState(
        () => _message = 'If confirmation is needed, a new code was sent.',
      );
    }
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
    await client.auth.signOut().timeout(MirushinIdClient.requestTimeout);
  }
}
