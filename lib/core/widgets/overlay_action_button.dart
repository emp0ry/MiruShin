import 'package:flutter/material.dart';

ButtonStyle overlayActionButtonStyle() {
  return FilledButton.styleFrom(
    backgroundColor: Colors.black.withValues(alpha: .85),
    foregroundColor: Colors.white,
    side: const BorderSide(color: Colors.white24),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
  );
}
