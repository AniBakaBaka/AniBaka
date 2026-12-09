import 'package:baka/app/navigation.dart';
import 'package:baka/core/app_logger.dart';
import 'package:baka/services/source/source_repository.dart';
import 'package:baka/source/models/source_search_result.dart';
import 'package:flutter/material.dart';

final _openingSeries = <(BuildContext, SourceSearchResult)>{};

Future<void> openSearchSeries(
  BuildContext context,
  SourceSearchResult item,
  SourceAdapterService repository,
) async {
  final selection = (context, item);
  if (!_openingSeries.add(selection)) return;
  final route = ModalRoute.of(context);
  String message;
  try {
    final request = await repository.buildPlaybackRequest(item);
    if (!context.mounted || route?.isCurrent == false) return;
    if (request != null) {
      NavigationService.toPlayback(context, request, autoMatch: false);
      return;
    }
    message = '未找到剧集数据: ${item.displayName}';
  } catch (error, stack) {
    Log.w('Search', '打开 ${item.displayName} 失败', error, stack);
    message = '打开失败: ${item.displayName}';
  } finally {
    _openingSeries.remove(selection);
  }
  if (context.mounted && route?.isCurrent != false) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }
}
