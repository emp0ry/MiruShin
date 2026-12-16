import '../../../core/security/app_secure_storage.dart';

class IdSessionStore {
  const IdSessionStore();

  Future<String?> read(String project) =>
      const AppSecureStorage().readMirushinIdSession(project);

  Future<void> write(String project, String? data) =>
      const AppSecureStorage().writeMirushinIdSession(project, data);
}
