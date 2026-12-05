import 'package:baka/core/account_session.dart';
import 'package:baka/services/account/bangumi_session.dart';
import 'package:baka/utils/bgm_utils.dart';
import 'package:baka/utils/reg_utils.dart';

extension MineProfile on AccountSession {
  bool get isBangumiLogin => bangumiSession.isConnected;

  bool get hasIdentity => isLoggedIn || isBangumiLogin;

  String get displayName {
    if (isLoggedIn) return user.value.name;
    final account = bangumiSession.isConnected ? bangumiSession.account : null;
    if (account != null) {
      return account.nickname.isNotEmpty ? account.nickname : account.username;
    }
    return '游客，你好';
  }

  String get displaySubtitle {
    if (isLoggedIn) {
      final sign = user.value.sign;
      return sign.isEmpty ? '这个人很懒，还没有签名' : sign;
    }
    if (isBangumiLogin) return 'Bangumi 登录 · 播放历史仅保存在本机';
    return '你还未登录哦〒▽〒';
  }

  String get avatarUrl {
    if (isLoggedIn) return getAvatar(avatar: user.value.qq);
    if (!isBangumiLogin) return '';
    return BgmUtils.bgmImageProxyUrl(
      bangumiSession.account?.avatarUrl ?? '',
      width: 240,
    );
  }
}
