import 'dart:io';

import 'package:baka/app/app_runtime.dart';
import 'package:baka/app/app_scope.dart';
import 'package:baka/app/baka_app.dart';
import 'package:baka/app/page_routes.dart';
import 'package:baka/core/app_logger.dart';
import 'package:flutter/foundation.dart' show kProfileMode;
import 'package:flutter/widgets.dart';

Future<void> main() => Log.runZoned(() async {
  final startup = kProfileMode ? (Stopwatch()..start()) : null;
  if (Platform.isAndroid || Platform.isIOS) MobileRouteBinding();
  final runtime = await AppRuntime.start();
  final readyMs = startup?.elapsedMilliseconds;
  runApp(AppScope(runtime: runtime, child: const BakaApp()));
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  if (startup != null) {
    Log.d(
      'Startup',
      'runtime=${readyMs}ms firstFrame=${startup.elapsedMilliseconds}ms',
    );
  }
  runtime.markReady();
});
