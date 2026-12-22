/// The browser signs in to Drive through the Worker, in a separate window. The
/// page never loads Google's own sign-in script: the content policy blocks it,
/// and waiting for it would never end. So there is no SDK session here.
class GoogleDriveNativeAuthService {
  const GoogleDriveNativeAuthService();

  static bool get isSupported => true;

  Future<String> signIn() =>
      throw UnsupportedError('The browser signs in through the Worker.');

  Future<String?> restoreAccessToken() async => null;

  Future<void> signOut() async {}
}
