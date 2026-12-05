import 'dart:math' as math;

import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/utils/title_matcher.dart';

/// 一次匹配会话的查询上下文。
class SourceMatchContext {
  SourceMatchContext({
    required this.primaryTitle,
    this.manualAliases = const <String>[],
    this.automaticAliases = const <String>[],
    this.bgmEpisodeCount,
  });

  final String primaryTitle;
  final List<String> manualAliases;
  final List<String> automaticAliases;
  final int? bgmEpisodeCount;

  Iterable<String> get _titles sync* {
    yield primaryTitle;
    yield* manualAliases;
    yield* automaticAliases;
  }

  late final List<TitleFingerprint> _queryFingerprints = _uniqueFingerprints();

  List<TitleFingerprint> _uniqueFingerprints() {
    final seen = <String>{};
    final result = <TitleFingerprint>[];
    for (final title in _titles) {
      final fingerprint = TitleFingerprint(title);
      if (!fingerprint.isEmpty && seen.add(fingerprint.normalized)) {
        result.add(fingerprint);
      }
    }
    return result;
  }

  late final int? _querySeason = _titles
      .map(extractSeason)
      .nonNulls
      .firstOrNull;
}

class SourceMatchScore {
  SourceMatchScore._(
    this.candidate,
    this.titleSimilarity,
    this._baseConfidence,
    this._limit,
  ) : confidence = _baseConfidence.clamp(0.0, _limit);

  final SourceSearchResult candidate;

  /// 综合置信度 ∈ [0,1]，排序与阈值判断的唯一依据。
  final double confidence;
  final double titleSimilarity;
  final double _baseConfidence;
  final double _limit;

  int scoreForCurrentSource(String? currentSource) {
    final adjusted = candidate.source == currentSource
        ? (_baseConfidence + 0.02).clamp(0.0, _limit)
        : confidence;
    return (adjusted * 100).round();
  }

  /// 结果刚到时立刻发起「目录 + 媒体」探针。
  bool get shouldProbeImmediately =>
      confidence >= SourceMatchEngine.immediateProbeConfidence;
}

/// 候选源排序：标题相似度为主，季度/集数/类型做有界修正。
class SourceMatchEngine {
  const SourceMatchEngine();

  static final _movieRe = RegExp(
    r'剧场版|劇場版|映画|movie|the\s+movie|ova|oad|special',
    caseSensitive: false,
  );

  /// 结果刚到达时的展示准入：低于此分的结果不进入列表。
  static const double admissionConfidence = 0.18;

  /// 结果刚到时立刻发起「目录 + 媒体」探针（唯一的探针准入线）。
  static const double immediateProbeConfidence = 0.70;

  /// 自动匹配探针并发（同时按「手动点选」路径处理的候选数）。
  static const int raceConcurrency = 6;

  /// 自动匹配时并行查询的视频源数量。
  static const int autoSearchConcurrency = 10;

  /// 排序比较器：置信度降序，相同时按标题相似度降序。
  static int compareScores(SourceMatchScore a, SourceMatchScore b) {
    final byConf = b.confidence.compareTo(a.confidence);
    return byConf != 0
        ? byConf
        : b.titleSimilarity.compareTo(a.titleSimilarity);
  }

  SourceMatchScore score(
    SourceSearchResult candidate,
    SourceMatchContext context,
  ) {
    final fingerprint = TitleFingerprint(candidate.title);
    var similarity = 0.0;
    for (final query in context._queryFingerprints) {
      final v = fingerprint.similarityTo(query);
      if (v > similarity) similarity = v;
      if (similarity >= 1) break;
    }
    if (similarity == 0) return SourceMatchScore._(candidate, 0, 0, 0);

    final qSeason = context._querySeason;
    final cSeason = qSeason == null ? null : extractSeason(candidate.title);
    final seasonConflict =
        qSeason != null && cSeason != null && qSeason != cSeason;

    // 标题主导；精确命中额外加权，低相似度强惩罚。
    var confidence = similarity * 0.88;
    if (similarity == 1) {
      confidence += 0.08;
    } else if (similarity < 0.40) {
      confidence *= 0.45;
    }

    if (qSeason != null && cSeason != null) {
      confidence += cSeason == qSeason ? 0.10 : -0.22;
    } else if (qSeason != null && cSeason == null && similarity >= 0.85) {
      // 候选无季号但标题很像：轻微加分，避免被有错误季号的条目挤掉。
      confidence += 0.02;
    }

    final expected = context.bgmEpisodeCount;
    var limit = seasonConflict ? 0.28 : 1.0;
    if (expected != null && expected > 0) {
      final actual = candidate.episodeCount;
      if (actual != null) {
        final extra = actual - expected;
        if (extra == 0) {
          confidence += 0.06;
        } else if (extra.abs() == 1) {
          confidence += 0.03;
        } else if (extra > math.max(3, (expected * 0.35).ceil())) {
          confidence -= 0.06;
          if (extra > math.max(3, (expected / 2).ceil())) {
            limit = math.min(limit, 0.32);
          }
        }
      }
      if (_movieRe.hasMatch(candidate.title)) {
        if (expected >= 6 && (actual ?? 1) <= 2) {
          confidence -= 0.08;
        } else if (expected <= 2) {
          confidence += 0.04;
        }
      }
    }

    return SourceMatchScore._(candidate, similarity, confidence, limit);
  }
}
