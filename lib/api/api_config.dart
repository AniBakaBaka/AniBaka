import 'package:baka/instance.dart';
import 'package:flutter/foundation.dart';

class ApiConfig extends ChangeNotifier implements ValueListenable<String> {
  ApiConfig._();

  static final server = ApiConfig._();
  static const defaultHost = 'www.anibaka.com';
  static const alternateHost = 'doro.bakaup.com';
  static String get host => 'https://${server.value}';

  @override
  String get value => Instances.sp.getString('host') ?? defaultHost;

  Future<void> switchHost() async {
    final next = value == defaultHost ? alternateHost : defaultHost;
    try {
      if (!await Instances.sp.setString('host', next)) {
        throw StateError('线路保存失败');
      }
    } catch (_) {
      // SharedPreferences updates its in-memory value before the write completes.
      await Instances.sp.reload();
      rethrow;
    } finally {
      notifyListeners();
    }
  }
}
