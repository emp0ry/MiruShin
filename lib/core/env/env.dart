import 'package:envied/envied.dart';

part 'env.g.dart';

/// Compile-time configuration bundled into the app.
///
/// These values are recoverable from distributed binaries and Web builds.
/// Only pass public configuration to `envied`. Regenerate after editing `.env`:
///
///   dart run build_runner build --delete-conflicting-outputs
///
/// CI recreates both untracked files from distribution configuration.
@Envied(path: '.env', obfuscate: true)
abstract final class Env {
  /// Optional TMDB read credential expressly approved for public clients.
  /// Personal credentials are entered through Settings > API Connections.
  @EnviedField(varName: 'TMDB_PUBLIC_READ_ACCESS_TOKEN', defaultValue: '')
  static final String tmdbReadAccessToken = _Env.tmdbReadAccessToken;

  /// Public addon catalog used to resolve a short addon id (e.g.
  /// "Ag9V") typed in the Add Addon dialog to its manifest URL. Obfuscated so
  /// the endpoint is not a plain string in the source or compiled binary.
  @EnviedField(varName: 'MODULE_LIBRARY_URL', obfuscate: true)
  static final String moduleLibraryUrl = _Env.moduleLibraryUrl;

  /// Optional public Fanart.tv project credential for Media Details galleries.
  @EnviedField(varName: 'FANART_TV_PUBLIC_API_KEY', defaultValue: '')
  static final String fanartTvApiKey = _Env.fanartTvApiKey;
}
