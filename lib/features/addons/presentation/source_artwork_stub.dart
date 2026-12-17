import 'package:flutter/widgets.dart';

Widget sourceArtworkLayer(Widget child) => child;
Widget readerArtworkLayer(Widget child) => child;
Widget sourceThumbnail(
  String url,
  Widget fallback,
  double? size, {
  bool readerCover = false,
}) => fallback;
