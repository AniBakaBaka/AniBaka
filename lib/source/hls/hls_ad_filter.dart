import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:baka/source/hls/hls_playlist.dart';
import 'package:baka/source/hls/mpeg_ts_fingerprint.dart';
import 'package:baka/source/runtime/source_operation.dart';

class HlsAdFilterOutcome {
  const HlsAdFilterOutcome({
    required this.detail,
    this.removedSegments = 0,
    this.removedSeconds = 0,
    this.removed,
    this.timelineKey = 'original',
  });

  final int removedSegments;
  final double removedSeconds;
  final Uint8List? removed;
  final String detail;
  final String timelineKey;
  bool get changed => removedSegments > 0;
}

/// Samples each discontinuity group, then confirms only mismatching segments.
abstract final class HlsAdFilter {
  static const double _maxRunSeconds = 60;
  static const double _maxRemovableFraction = 0.15;

  static Future<HlsAdFilterOutcome> apply(
    HlsPlaylist playlist, {
    required Future<HlsVideoFingerprint?> Function(Uri) probe,
    int concurrency = 4,
  }) async {
    assert(concurrency > 0);
    SourceOperation.check();
    final segments = <({int start, int end, double duration})>[];
    final groups = <({int first, int end, double seconds})>[];
    var first = 0;
    var seconds = 0.0;
    var totalSeconds = 0.0;
    var duration = 0.0;
    for (final match in playlist.lines) {
      final raw = match.text;
      final line = raw.trim();
      if (line.startsWith('#EXTINF:')) {
        final comma = line.indexOf(',', 8);
        duration =
            double.tryParse(line.substring(8, comma < 0 ? null : comma)) ?? 0;
      } else if (line == '#EXT-X-DISCONTINUITY' && segments.length > first) {
        groups.add((first: first, end: segments.length, seconds: seconds));
        first = segments.length;
        seconds = 0;
      } else if (line.startsWith('#EXT-X-KEY:') ||
          line.startsWith('#EXT-X-MAP:') ||
          line.startsWith('#EXT-X-BYTERANGE:')) {
        return const HlsAdFilterOutcome(detail: '清单含加密、初始化段或字节范围，保留原清单');
      } else if (line.isNotEmpty && !line.startsWith('#')) {
        if (!duration.isFinite || duration <= 0) {
          return const HlsAdFilterOutcome(detail: '分片时长无效，保留原清单');
        }
        segments.add((
          start: match.start,
          end: match.start + raw.length,
          duration: duration,
        ));
        seconds += duration;
        totalSeconds += duration;
        duration = 0;
      }
    }
    if (segments.length > first) {
      groups.add((first: first, end: segments.length, seconds: seconds));
    }
    if (segments.length < 4 || groups.length < 2) {
      return const HlsAdFilterOutcome(detail: '分片或分组过少，跳过去广告');
    }

    final probes = <Uri, Future<HlsVideoFingerprint?>>{};
    Future<HlsVideoFingerprint?> fingerprintAt(int index) {
      SourceOperation.check();
      final segment = segments[index];
      final uri = playlist.uri.resolve(
        playlist.body.substring(segment.start, segment.end).trim(),
      );
      return probes.putIfAbsent(uri, () => probe(uri));
    }

    final heads = List<HlsVideoFingerprint?>.filled(groups.length, null);
    await runConcurrent(groups.length, concurrency, (i) async {
      heads[i] = await fingerprintAt(groups[i].first);
    });
    SourceOperation.check();

    final weights = <HlsVideoFingerprint, double>{};
    for (var i = 0; i < groups.length; i++) {
      final head = heads[i];
      if (head != null) {
        weights[head] = (weights[head] ?? 0) + groups[i].seconds;
      }
    }
    if (weights.isEmpty) {
      return const HlsAdFilterOutcome(detail: '没有任何分片指纹可读，跳过去广告');
    }
    final dominant = weights.entries
        .reduce((a, b) => b.value > a.value ? b : a)
        .key;
    final format =
        '${dominant.width}x${dominant.height}/L${dominant.levelIdc}/P${dominant.profileIdc}';
    if (weights.length == 1) {
      return HlsAdFilterOutcome(detail: '全部已知分组为 $format，未发现异编码片段');
    }

    final drop = Uint8List(segments.length);
    const pending = 2;
    for (var i = 0; i < groups.length; i++) {
      if (heads[i] == null || heads[i] == dominant) continue;
      final group = groups[i];
      drop[group.first] = 1;
      drop.fillRange(group.first + 1, group.end, pending);
    }
    final maxSeconds = totalSeconds * _maxRemovableFraction;
    var removedSeconds = 0.0;
    var removedSegments = 0;
    var runSeconds = 0.0;
    var checked = 0;
    String? limit;
    // Account in playback order even when probes finish out of order.
    void countConfirmed() {
      while (checked < drop.length &&
          drop[checked] != pending &&
          limit == null) {
        final i = checked++;
        if (drop[i] == 0) {
          runSeconds = 0;
          continue;
        }
        removedSegments++;
        removedSeconds += segments[i].duration;
        runSeconds += segments[i].duration;
        if (runSeconds > _maxRunSeconds) {
          limit = '连续异编码片段超过 60s 上限，跳过去广告';
        } else if (removedSeconds > maxSeconds) {
          limit = '已确认异编码片段超过整条清单的 15% 上限，跳过去广告';
        }
      }
    }

    countConfirmed();
    var next = drop.indexOf(pending);
    await runConcurrent(concurrency, concurrency, (_) async {
      while (next >= 0 && limit == null) {
        final i = next;
        next = drop.indexOf(pending, i + 1);
        final fingerprint = await fingerprintAt(i);
        drop[i] = fingerprint != null && fingerprint != dominant ? 1 : 0;
        countConfirmed();
      }
    });
    SourceOperation.check();
    if (limit != null) return HlsAdFilterOutcome(detail: limit!);

    // Preserve existing timeline IDs without building a nested JSON list.
    var timelineKey = '';
    final hash = sha256.startChunkedConversion(
      ChunkedConversionSink.withCallback(
        (digests) => timelineKey = 'hls:${digests.single}',
      ),
    );
    final encoded = utf8.encoder.startChunkedConversion(hash)..add('[');
    for (var i = 0; i < segments.length; i++) {
      if (i > 0) encoded.add(',');
      encoded.add('[${(segments[i].duration * 1000).round()},${drop[i] == 1}]');
    }
    encoded
      ..add(']')
      ..close();
    return HlsAdFilterOutcome(
      removed: drop,
      timelineKey: timelineKey,
      removedSegments: removedSegments,
      removedSeconds: removedSeconds,
      detail:
          '主体指纹 $format，删除 $removedSegments 个异编码分片，共 ${removedSeconds.toStringAsFixed(3)}s',
    );
  }
}
