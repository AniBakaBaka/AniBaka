import 'package:baka/app/app_scope.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/app/page_routes.dart';
import 'package:baka/features/watch_party/watch_party_service.dart';
import 'package:baka/features/watch_party/watch_party_sheet.dart';
import 'package:baka/instance.dart';
import 'package:baka/models/playback_request.dart';
import 'package:baka/pages/login/login_page.dart';
import 'package:baka/pages/download/download_page.dart';
import 'package:baka/pages/player/player_page.dart';
import 'package:baka/pages/search/search_page.dart';
import 'package:baka/pages/source/source_management_page.dart';
import 'package:baka/widgets/anime_detail/anime_detail_placeholder.dart';
import 'package:baka/widgets/platform/tv/tv_anime_detail.dart';
import 'package:baka/widgets/platform/tv/tv_search_page.dart';
import 'package:flutter/material.dart';

Route<void>? buildAppRoute(RouteSettings settings) {
  MaterialPageRoute<void> page(WidgetBuilder builder) =>
      AppPageRoute<void>(settings: settings, builder: builder);

  return switch ((settings.name, settings.arguments)) {
    (AppRoute.detail, final DetailRouteArgs args) => _detailRoute(
      settings,
      args,
    ),
    (AppRoute.playback, final PlaybackRouteArgs args) => page(
      (_) => PlayerPage(
        request: args.request,
        posIndex: args.posIndex,
        autoMatch: args.autoMatch,
        searchController: args.searchController,
      ),
    ),
    (AppRoute.search, final SearchRouteArgs args) => page(
      (_) => Instances.isTV
          ? Scaffold(
              body: SafeArea(
                child: TvSearchPage(
                  initialKeyword: args.keyword,
                  initialSource: args.initialSource,
                ),
              ),
            )
          : SearchPage(k: args.keyword, initialSource: args.initialSource),
    ),
    (AppRoute.sources, null) => page((_) => const SourceManagementPage()),
    (AppRoute.login, null) => page((_) => const Login()),
    (AppRoute.downloads, null) => page((_) => const DownloadManagerPage()),
    _ => null,
  };
}

final _desktopFade = CurveTween(curve: Curves.easeInOutCubic);

Route<void> _detailRoute(RouteSettings settings, DetailRouteArgs args) {
  if (Instances.isTV) {
    return MaterialPageRoute<void>(
      settings: settings,
      builder: (_) => TvAnimeDetailPlaceholder(
        data: args.data,
        episodeIndex: args.posIndex,
      ),
    );
  }
  final detail = AnimeDetailPlaceholder(
    data: args.data,
    heroTag: args.heroTag,
    episodeIndex: args.posIndex,
  );
  if (!Instances.isDesktopPlatform) {
    return AppPageRoute<void>(
      settings: settings,
      origin: args.origin,
      builder: (_) => detail,
    );
  }
  final duration = args.disableAnimations
      ? Duration.zero
      : const Duration(milliseconds: 220);
  return PageRouteBuilder<void>(
    settings: settings,
    transitionDuration: duration,
    reverseTransitionDuration: duration,
    pageBuilder: (_, _, _) => detail,
    transitionsBuilder: (_, animation, _, child) =>
        FadeTransition(opacity: animation.drive(_desktopFade), child: child),
  );
}

void openJoinedWatchParty(WatchPartyService party) {
  final context = Instances.navigatorKey.currentContext;
  if (context == null || !context.mounted) return;
  final media = party.state.value.snapshot?.media;
  if (media != null &&
      media.bgmSubjectId != null &&
      !party.matchesAttachedMedia(media)) {
    NavigationService.toPlayback(
      context,
      PlaybackRequest(
        source: 'bgm',
        episodeIndex: media.episodeIndex,
        metadata: {
          'id': media.bgmSubjectId,
          'bgmId': media.bgmSubjectId,
          'title': media.title,
        },
      ),
    );
  }
  WatchPartySheet.show(
    context,
    party,
    avatarUrl: AppScope.of(context).profile.avatarUrl,
  );
}