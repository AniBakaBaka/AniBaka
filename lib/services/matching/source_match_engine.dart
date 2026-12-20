import 'dart:math' as math;

import 'package:baka/source/models/source_search_result.dart';
import 'package:baka/utils/title_matcher.dart';

class SourceMatchScore {
  SourceMatchScore._(
    this.candidate,
    this.titleSimilarity,
    double base,
    this._limit,
  ) : confidence = base.clamp(0.0, _limit);

  final SourceSearchResult candidate;

  /// 综合置信度 ∈ [0,1]，排序与阈值判断的唯一依据。
  final double confidence;
  final double titleSimilarity;
  final double _limit;

  double confidenceFor(String? currentSource) =>
      candidate.source == currentSource
      ? (confidence + 0.02).clamp(0.0, _limit)
      : confidence;

  /// 结果刚到时立刻发起「目录 + 媒体」探针。
  bool get shouldProbeImmediately =>
      confidence >= SourceMatchEngine.immediateProbeConfidence;
}

/// 候选源排序：标题相似度为主，季度/集数/类型做有界修正。
class SourceMatchEngine {
  SourceMatchEngine(Iterable<String> titles, {this.bgmEpisodeCount}) {
    for (final title in titles) {
      final fingerprint = TitleFingerprint(title);
      if (!fingerprint.isEmpty) _titles[fingerprint.normalized] = fingerprint;
      _season ??= extractSeason(title);
    }
  }

  final int? bgmEpisodeCount;
  final _titles = <String, TitleFingerprint>{};
  int? _season;

  /// 结果刚到达时的展示准入：低于此分的结果不进入列表。
  static const double admissionConfidence = 0.18;

  /// 结果刚到时立刻发起「目录 + 媒体」探针（唯一的探针准入线）。
  static const double immediateProbeConfidence = 0.70;

  /// 排序比较器：置信度降序，相同时按标题相似度降序。
  static int compareScores(
    SourceMatchScore a,
    SourceMatchScore b, {
    String? currentSource,
  }) {
    final byConf = b
        .confidenceFor(currentSource)
        .compareTo(a.confidenceFor(currentSource));
    if (byConf != 0) return byConf;
    final byTitle = b.titleSimilarity.compareTo(a.titleSimilarity);
    return byTitle != 0 ? byTitle : a.candidate.key.compareTo(b.candidate.key);
  }

  /// 按条目 ID 去重并按置信度降序排列，过滤低于 [minConfidence] 的候选。
  List<SourceMatchScore> rank(
    Iterable<SourceSearchResult> rows, {
    double minConfidence = admissionConfidence,
  }) {
    final retained = <String, SourceMatchScore>{};
    for (final item in rows) {
      final next = score(item);
      if (next.confidence < minConfidence) continue;
      final previous = retained[item.key];
      if (previous == null || compareScores(next, previous) < 0) {
        retained[item.key] = next;
      }
    }
    return retained.values.toList(growable: false)..sort(compareScores);
  }

  SourceMatchScore score(SourceSearchResult candidate) {
    final fingerprint = TitleFingerprint(candidate.title);
    var similarity = _titles.containsKey(fingerprint.normalized) ? 1.0 : 0.0;
    if (similarity == 0 && !fingerprint.isEmpty) {
      for (final query in _titles.values) {
        similarity = math.max(similarity, fingerprint.similarityTo(query));
      }
    }
    if (similarity == 0) return SourceMatchScore._(candidate, 0, 0, 0);

    final qSeason = _season;
    final cSeason = qSeason == null ? null : extractSeason(candidate.title);
    final seasonConflict =
        qSeason != null && cSeason != null && qSeason != cSeason;

    // 标题主导；精确命中额外加权。
    var confidence = similarity * 0.88 + (similarity == 1 ? 0.08 : 0);

    if (qSeason != null && cSeason != null) {
      confidence += cSeason == qSeason ? 0.10 : -0.22;
    }

    final expected = bgmEpisodeCount;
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
      if (fingerprint.isSpecialEdition) {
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
