import 'package:flutter/foundation.dart';

import 'app_log_file.dart';

String get appLogSystem => 'web · ${defaultTargetPlatform.name}';

/// A browser keeps the log only in memory.
Future<AppLogFile?> openAppLogFile() async => null;
