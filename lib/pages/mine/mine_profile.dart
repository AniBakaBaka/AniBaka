import 'package:baka/app/app_runtime.dart';
import 'package:baka/core/account_session.dart';
import 'package:baka/services/account/bangumi_session.dart';
import 'package:baka/utils/bgm_utils.dart';
import 'package:baka/utils/reg_utils.dart';

class MineProfile {
  const MineProfile(this.account, this.bangumi);

  final AccountSession account;
  final BangumiSession bangumi;

  bool get isLoggedIn => account.isLoggedIn;
  bool get isBangumiLogin => bangumi.isConnected;
  bool get hasIdentity => isLoggedIn || isBangumiLogin;

  String get displayName {
    if (isLoggedIn) return account.user.value.name;
    final linked = bangumi.isConnected ? bangumi.account : null;
    if (linked != null) {
      return linked.nickname.isNotEmpty ? linked.nickname : linked.username;
    }
    return '游客，你好';
  }

  String get displaySubtitle {
    if (isLoggedIn) {
      final sign = account.user.value.sign;
      return sign.isEmpty ? '这个人很懒，还没有签名' : sign;
    }
    if (isBangumiLogin) return 'Bangumi 登录 · 播放历史仅保存在本机';
    return '你还未登录哦〒▽〒';
  }

  String get avatarUrl {
    if (isLoggedIn) return getAvatar(avatar: account.user.value.qq);
    if (!isBangumiLogin) return '';
    return BgmUtils.bgmImageProxyUrl(
      bangumi.account?.avatarUrl ?? '',
      width: 240,
    );
  }
}

extension RuntimeProfile on AppRuntime {
  MineProfile get profile => MineProfile(account, bangumi);
}
