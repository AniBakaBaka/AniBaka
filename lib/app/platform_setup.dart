import 'dart:io';

import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:baka/instance.dart';
import 'package:baka/core/app_logger.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:win32_registry/win32_registry.dart';

Future<void> configurePlatform() async {
  if (Platform.isWindows) _registerWindowsScheme();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(statusBarColor: Colors.transparent),
  );

  if (Platform.isAndroid) {
    const platformChannel = MethodChannel('baka/platform');
    try {
      Instances.isTV =
          await platformChannel.invokeMethod<bool>('isTV') ?? false;
    } catch (error, stackTrace) {
      Instances.isTV = false;
      Log.w(
        'Display',
        'Android TV detection failed; using phone behavior',
        error,
        stackTrace,
      );
    }

    if (Instances.isTV) {
      await Future.wait([
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]),
      ]);
    } else {
      // Let Android TV keep the display mode selected by the system. Forcing
      // the highest phone refresh mode can make Flutter and video textures
      // alternate frames on TV firmware with incomplete mode support.
      try {
        await FlutterDisplayMode.setHighRefreshRate();
        Log.i(
          'Display',
          'Android rendering policy: high refresh mode request completed',
        );
      } catch (error, stackTrace) {
        Log.w(
          'Display',
          'Android high refresh mode request failed',
          error,
          stackTrace,
        );
      }
    }
  }

  if (Instances.isDesktopPlatform) {
    doWhenWindowReady(() {
      appWindow.minSize = const Size(800, 600);
      appWindow.size = const Size(1280, 720);
      appWindow.alignment = Alignment.center;
      appWindow.title = 'Baka';
      appWindow.show();
    });
  }
}

void _registerWindowsScheme() {
  RegistryKey? root;
  RegistryKey? scheme;
  RegistryKey? command;
  try {
    root = Registry.currentUser;
    scheme = root.createKey(r'Software\Classes\anibaka');
    scheme.createValue(
      const RegistryValue.string('', 'URL:AniBaka Watch Party'),
    );
    scheme.createValue(const RegistryValue.string('URL Protocol', ''));
    command = scheme.createKey(r'shell\open\command');
    command.createValue(
      RegistryValue.string('', '"${Platform.resolvedExecutable}" "%1"'),
    );
  } catch (error, stackTrace) {
    Log.w(
      'WatchParty',
      'Unable to register anibaka:// protocol',
      error,
      stackTrace,
    );
  } finally {
    command?.close();
    scheme?.close();
    root?.close();
  }
}
