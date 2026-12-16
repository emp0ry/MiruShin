class BrowserDisplay {
  bool get active => false;
  bool get supportsPip => false;
  void listen(void Function(bool) onChange) {}
  void dispose() {}
  Future<bool> setFullscreen(bool enabled) async => false;
  Future<bool> togglePip() async => false;
}
