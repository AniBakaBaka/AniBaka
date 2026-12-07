import 'dart:convert';

import 'package:crypto/crypto.dart';

const kDefaultImage =
    'https://image.planet.youku.com/img/100/12/59443/i_1716805259443_ca83ed260c207767fc7f5b695e4fd0ad_b_w400h400.jpg';

final _suoRe = RegExp(r'suo.. ?([^)]+)\)');

/// 从帖子内容提取图片 URL：直链原样返回，`suo(...)` 格式解码返回，否则返回默认占位图。
String getSuo(String? content) {
  if (content == null || content.isEmpty) return kDefaultImage;
  if (content.startsWith('http://') || content.startsWith('https://')) {
    return content;
  }
  final src = _suoRe.firstMatch(content)?.group(1);
  return src == null ? kDefaultImage : Uri.decodeComponent(src);
}

String getAvatar({String avatar = '', int size = 640}) {
  if (_isDigits(avatar)) {
    return 'https://q1.qlogo.cn/g?b=qq&nk=$avatar&s=$size';
  }
  final cached = _avatarUrlCache[avatar];
  if (cached != null) return cached;

  if (_avatarUrlCache.length >= _avatarCacheLimit) {
    _avatarUrlCache.remove(_avatarUrlCache.keys.first);
  }
  final hash = md5.convert(utf8.encode(avatar));
  return _avatarUrlCache[avatar] = 'https://cravatar.cn/avatar/$hash?d=wavatar';
}

const _avatarCacheLimit = 64;
final _avatarUrlCache = <String, String>{};

bool _isDigits(String text) {
  if (text.isEmpty) return false;
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit < 0x30 || unit > 0x39) return false;
  }
  return true;
}
