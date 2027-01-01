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
  void didChangeDependencies() {
    super.didChangeDependencies();
    display.setRouteCurrent(ModalRoute.isCurrentOf(context) ?? false);
  }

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
  static const _android = OptionalMethodChannel('mirushin/reader');
  static _ReaderWindow? _leftEdgeOwner;
  final browser = BrowserDisplay();
  bool original = false;
  bool _closed = false;
  bool resumeAuto = false;
  // A chapter can open before an asynchronous options write completes, or
  // without local storage. Keep edits for this route and reader owner only.
  ({
    String book,
    ReaderRepository? repo,
    bool personal,
    Map<String, int> options,
  })?
  chapterOptions;
  bool automaticFullscreen = false;
  Timer? _restoreBarsTimer;
  bool _keyboardVisible = false;
  bool _routeCurrent = false;

  bool get mobile =>
      !kIsWeb &&
      const [
        TargetPlatform.android,
        TargetPlatform.iOS,
      ].contains(defaultTargetPlatform);

  // The route stays immersive while the next manga chapter loads. A text
  // chapter uses the regular window controls, even in the same reader.
  void setContent({required bool image}) {
    if (!mobile || automaticFullscreen == image) return;
    automaticFullscreen = image;
    _restoreBarsTimer?.cancel();
    _keyboardVisible = false;
    unawaited(change(image));
    _updateLeftEdge();
  }

  void setRouteCurrent(bool current) {
    if (_routeCurrent == current) return;
    _routeCurrent = current;
    _updateLeftEdge();
  }

  void _updateLeftEdge() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final active = _routeCurrent && automaticFullscreen;
    if (active) {
      if (_leftEdgeOwner == this) return;
      _leftEdgeOwner = this;
    } else {
      if (_leftEdgeOwner != this) return;
      _leftEdgeOwner = null;
    }
    _android.invokeMethod<void>('setLeftEdgePaging', active).ignore();
  }

  void keyboardChanged(bool visible) {
    if (visible == _keyboardVisible) return;
    _keyboardVisible = visible;
    _restoreBarsTimer?.cancel();
    if (visible) return;
    // Android blocks hiding the system bars for a second after the keyboard
    // closes. A chapter change during that delay keeps the same window.
    _restoreBarsTimer = Timer(const Duration(seconds: 1), () {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(change(true));
      }
    });
  }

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
      if (defaultTargetPlatform == TargetPlatform.android &&
          await _android.invokeMethod<bool>('setImmersive', enabled) == true) {
        return enabled;
      }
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
    setRouteCurrent(false);
    _restoreBarsTimer?.cancel();
    if (value != original) _set(original).ignore();
    if (kIsWeb) browser.dispose();
    super.dispose();
  }
}
