/// Replaced only by tool/stage_private_qa.py inside disposable source copies.
/// Never derive isolation from a mutable preference or a user-provided link.
abstract final class PrivateQa {
  static const profile = '';
  static const isolated = profile != '';
  static const sessionBoundCallback = profile == 'macos';
  static const allowAccountCallback = !isolated || sessionBoundCallback;
  static String key(String key) => isolated ? 'qa.$profile.$key' : key;
}
