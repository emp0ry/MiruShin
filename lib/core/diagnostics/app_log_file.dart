/// The copy of the app log that outlives a crash.
abstract class AppLogFile {
  /// The log of the last launch.
  String get previous;

  /// All current lines. They replace a file that grew too large.
  String Function() text = () => '';

  void append(String value);
  void clear();
}
