import 'package:baka/app/page_routes.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/services/matching/video_source_search_controller.dart';
import 'package:flutter/material.dart';

typedef DetailRouteArgs = ({
  Map data,
  int? posIndex,
  Object? heroTag,
  WeakReference<RenderBox>? origin,
  bool disableAnimations,
});
typedef PlaybackRouteArgs = ({
  PlaybackRequest request,
  int? posIndex,
  bool autoMatch,
  VideoSourceSearchController? searchController,
});
typedef SearchRouteArgs = ({String? keyword, int? initialSource});

abstract final class AppRoute {
  static const detail = '/detail';
  static const playback = '/playback';
  static const search = '/search';
  static const sources = '/sources';
  static const login = '/login';
  static const downloads = '/downloads';
}

abstract final class NavigationService {
  // Feature panels can have their own Navigator. App routes belong to MaterialApp.
  static NavigatorState _root(BuildContext context) =>
      Navigator.of(context, rootNavigator: true);

  static Future<T?> push<T>(BuildContext context, Widget page) =>
      Navigator.of(context).push<T>(AppPageRoute<T>(builder: (_) => page));

  static void toDetail(
    BuildContext context,
    Map data, {
    int? posIndex,
    Object? heroTag,
    bool fromCard = false,
  }) {
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final DetailRouteArgs args = (
      data: data,
      posIndex: posIndex,
      heroTag: heroTag,
      origin: fromCard && !reduce
          ? TransitionOriginClip.capture(context)
          : null,
      disableAnimations: reduce,
    );
    _root(context).pushNamed<void>(AppRoute.detail, arguments: args);
  }

  static Future<void> toPlayback(
    BuildContext context,
    PlaybackRequest request, {
    int? posIndex,
    bool popFirst = false,
    bool autoMatch = true,
    VideoSourceSearchController? searchController,
  }) {
    final PlaybackRouteArgs args = (
      request: request,
      posIndex: posIndex,
      autoMatch: autoMatch,
      searchController: searchController,
    );
    final navigator = _root(context);
    return popFirst
        ? navigator.pushReplacementNamed<void, void>(
            AppRoute.playback,
            arguments: args,
          )
        : navigator.pushNamed<void>(AppRoute.playback, arguments: args);
  }

  static void toSearch(
    BuildContext context, {
    String? keyword,
    int? initialSource,
  }) {
    final SearchRouteArgs args = (
      keyword: keyword,
      initialSource: initialSource,
    );
    _root(context).pushNamed<void>(AppRoute.search, arguments: args);
  }

  static Future<void> toSourceManagement(BuildContext context) =>
      _root(context).pushNamed<void>(AppRoute.sources);

  static void toLogin(BuildContext context) =>
      _root(context).pushNamed<void>(AppRoute.login);

  static void toDownloads(BuildContext context) =>
      _root(context).pushNamed<void>(AppRoute.downloads);
}
