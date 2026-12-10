import 'dart:async';
import 'dart:typed_data';
import 'package:baka/source/hls/hls_ad_filter.dart';
import 'package:baka/source/hls/mpeg_ts.dart';
import 'package:baka/source/hls/hls_playlist.dart';
import 'package:flutter_test/flutter_test.dart';
import '../support/ts_prefix_fixtures.dart';

/// 正片指纹：1920x816、level 4.0、High profile。
const HlsVideoFingerprint _content = (
  width: 1920,
  height: 816,
  levelIdc: 40,
  profileIdc: 100,
);

/// 广告指纹：1920x1080、level 5.0、High profile（实测样本）。
const HlsVideoFingerprint _ad = (
  width: 1920,
  height: 1080,
  levelIdc: 50,
  profileIdc: 100,
);

final _manifestUri = Uri.parse('https://cdn.example/hls/index.m3u8');

/// 每个块是一个 `#EXT-X-DISCONTINUITY` 分组；块内每个名字生成一个 4 秒分片，
/// 分片名带指纹前缀，探测函数据此前缀返回指纹。
String _build(List<List<String>> blocks) {
  final lines = <String>[
    '#EXTM3U',
    '#EXT-X-VERSION:3',
    '#EXT-X-TARGETDURATION:8',
    '#EXT-X-MEDIA-SEQUENCE:0',
    '#EXT-X-PLAYLIST-TYPE:VOD',
  ];
  var index = 0;
  for (final names in blocks) {
    lines.add('#EXT-X-DISCONTINUITY');
    for (final name in names) {
      lines.add('#EXTINF:4.000,');
      lines.add('${name}_$index.ts');
      index++;
    }
  }
  lines.add('#EXT-X-ENDLIST');
  return lines.join('\n');
}

List<String> _contentBlock([int count = 5]) =>
    List<String>.filled(count, 'content');

List<String> _adBlock(int count) => List<String>.filled(count, 'ad');

Future<HlsVideoFingerprint?> _probe(Uri uri) async {
  final name = uri.pathSegments.last;
  if (name.startsWith('content')) return _content;
  if (name.startsWith('ad')) return _ad;
  return null;
}

final _baseUri = Uri.parse('https://vip.example/20260906/35899/index.m3u8');

void main() {
  group('HLS TS prefix', () {
    test('removes an image prefix split across network chunks', () async {
      final wrapped = Uint8List.fromList([
        137,
        80,
        78,
        71,
        13,
        10,
        26,
        10,
        ...List.filled(459, 0),
        ...contentPrefixBytes,
      ]);
      final offsets = <int>[];
      final output = await stripMpegTsPrefix(
        Stream.fromIterable([
          wrapped.sublist(0, 3),
          wrapped.sublist(3, 800),
          wrapped.sublist(800, 1000),
          wrapped.sublist(1000),
        ]),
        onTransportStream: offsets.add,
      ).expand((bytes) => bytes).toList();
      expect(offsets, [467]);
      expect(output, contentPrefixBytes);
    });
  });

  group('ad filtering', () {
    test('异编码片段占多数时不会反过来把正片当广告删掉', () async {
      // 广告 80s 比正片 40s 还长：多数票会落在“广告”指纹上，占比上限兜住。
      final manifest = _build([
        _adBlock(20),
        _contentBlock(5),
        _contentBlock(5),
      ]);

      final playlist = HlsPlaylist.parse(manifest, _manifestUri);

      final outcome = await HlsAdFilter.apply(playlist, probe: _probe);

      expect(outcome.changed, isFalse);
      expect(playlist.render(removed: outcome.removed), manifest);
      expect(
        playlist.render(removed: outcome.removed),
        contains('content_20.ts'),
      );
      expect(outcome.detail, contains('15% 上限'));
    });

    test('无法安全裁剪时保留清单原文，跳过探测', () async {
      for (final tag in [
        '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n#EXTINF:4,',
        '#EXT-X-MAP:URI="init.mp4"\n#EXTINF:4,',
        '#EXT-X-BYTERANGE:100@200\n#EXTINF:4,',
        '#EXTINF:NaN,',
        '',
      ]) {
        final body = _build([
          _contentBlock(),
          _adBlock(1),
          _contentBlock(),
        ]).replaceFirst('#EXTINF:4.000,', tag);
        final playlist = HlsPlaylist.parse(body, _manifestUri);
        final outcome = await HlsAdFilter.apply(
          playlist,
          probe: (_) => fail('unexpected probe for $tag'),
        );
        expect(outcome.changed, isFalse, reason: tag);
        expect(
          playlist.render(removed: outcome.removed),
          same(body),
          reason: tag,
        );
      }
    });
  });

  group('master playlists', () {
    test('跳过缺少 BANDWIDTH 的线路，按声明带宽选取最高可用线路', () {
      const manifest =
          '#EXTM3U\n'
          '#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=100000,BANDWIDTH=2000000\n'
          'high.m3u8\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=1000000\n'
          'low.m3u8\n'
          '#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=3000000\nunknown.m3u8\n';
      expect(
        HlsPlaylist.parse(manifest, _baseUri).variant!.uri.path,
        endsWith('/high.m3u8'),
      );
    });
  });

  test(
    'CRLF filtering preserves tags, URI attributes and retained boundaries',
    () async {
      final body = _build([
        _contentBlock(20),
        _adBlock(3),
        _contentBlock(20),
      ]).replaceAll('\n', '\r\n');
      final playlist = HlsPlaylist.parse(body, _manifestUri);
      final outcome = await HlsAdFilter.apply(playlist, probe: _probe);
      expect(outcome.removedSegments, 3);
      expect(
        playlist.render(removed: outcome.removed),
        body.replaceFirst(
          '#EXT-X-DISCONTINUITY\r\n#EXTINF:4.000,\r\nad_20.ts\r\n'
              '#EXTINF:4.000,\r\nad_21.ts\r\n#EXTINF:4.000,\r\nad_22.ts\r\n',
          '',
        ),
      );
      final encrypted = HlsPlaylist.parse(
        '#EXTM3U\r\n#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\r\n'
        '#EXT-X-MAP:URI="init.mp4"\r\n#EXTINF:4,\r\nsegment.ts\r\n#EXT-X-ENDLIST\r\n',
        _manifestUri,
      );
      final resources = <({Uri uri, bool segment})>[];
      final rendered = encrypted.render(
        rewrite: (uri, segment) {
          resources.add((uri: uri, segment: segment));
          return 'http://localhost/${resources.length}';
        },
      );
      expect(resources.map((r) => r.segment), [false, false, true]);
      expect(resources.map((r) => r.uri.toString()), [
        'https://cdn.example/hls/key.bin',
        'https://cdn.example/hls/init.mp4',
        'https://cdn.example/hls/segment.ts',
      ]);
      expect(rendered, contains('URI="http://localhost/1"\r\n'));
      expect(rendered, contains('http://localhost/3\r\n#EXT-X-ENDLIST'));
    },
  );

  group('TS fingerprints', () {
    test('从分块的实际 TS 样本解出裁剪后的尺寸、level 和 profile', () {
      for (final (fixture, expected) in [
        (contentPrefixBytes, _content),
        (adPrefixBytes, _ad),
      ]) {
        const chunkSize = MpegTsFingerprint.packetSize - 1;
        final reader = MpegTsFingerprint();
        HlsVideoFingerprint? result;
        for (var end = chunkSize; end < fixture.length; end += chunkSize) {
          result = reader.read(Uint8List.sublistView(fixture, 0, end));
          if (result != null) break;
        }
        expect(result ?? reader.read(fixture), expected);
      }
    });
  });
}
