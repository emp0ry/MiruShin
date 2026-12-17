part of 'reader_page.dart';

/// Keep display ownership on the route while chapter widgets and loading
/// states change. Leaving the route restores the window the reader entered.
class ReaderHost extends StatefulWidget {
  const ReaderHost({super.key, required this.child});
  final Widget child;
  @override
  State<ReaderHost> createState() => _ReaderHostState();
}

class _ReaderHostState extends State<ReaderHost> {
  final display = _ReaderWindow();
  @override
  Widget build(BuildContext context) => widget.child;

  @override
  void dispose() {
    display.dispose();
    super.dispose();
  }
}

class _ReaderWindow extends ValueNotifier<bool> {
  _ReaderWindow() : super(false) {
    _init();
  }
  static const channel = MethodChannel('mirushin/window');
  final browser = BrowserDisplay();
  bool original = false;
  bool _closed = false;
  bool resumeAuto = false;
  bool get mobile =>
      !kIsWeb &&
      const [
        TargetPlatform.android,
        TargetPlatform.iOS,
      ].contains(defaultTargetPlatform);

  Future<void> _init() async {
    try {
      if (kIsWeb) {
        original = browser.active;
        browser.listen((active) {
          if (!_closed) value = active;
        });
      } else if (!mobile) {
        original = await channel.invokeMethod<bool>('isFullscreen') ?? false;
      }
      if (!_closed) value = original;
    } on Object {
      // A missing channel does not prevent windowed reading.
    }
  }

  Future<bool> _set(bool enabled) async {
    if (kIsWeb) return browser.setFullscreen(enabled);
    if (mobile) {
      await SystemChrome.setEnabledSystemUIMode(
        enabled ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );
      return enabled;
    }
    return await channel.invokeMethod<bool>('setFullscreen', enabled) ?? false;
  }

  Future<bool> change(bool enabled) async {
    try {
      final result = await _set(enabled);
      if (_closed) {
        if (result != original) await _set(original);
        return false;
      }
      value = result;
      return result == enabled;
    } on Object {
      return false;
    }
  }

  @override
  void dispose() {
    _closed = true;
    if (value != original) _set(original).ignore();
    if (kIsWeb) browser.dispose();
    super.dispose();
  }
}
