import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';

Future<bool> requestGalleryWritePermission() async {
  if (Platform.isAndroid) {
    return (await DeviceInfoPlugin().androidInfo).version.sdkInt >= 29 ||
        (await Permission.storage.request()).isGranted;
  }
  final status = await Permission.photosAddOnly.request();
  return status.isGranted || status.isLimited;
}
