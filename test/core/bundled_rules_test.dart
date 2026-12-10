import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import 'package:baka/models/custom_source_config.dart';
import 'package:baka/services/source/source_codec.dart';
import 'package:baka/source/engine/pipeline_interpreter.dart';
import 'package:baka/source/engine/rule_validator.dart';
import 'package:baka/source/source_registry.dart';
import 'package:baka/source/store/bundled_rule_store.dart';

import '../support/fake_pipeline_host.dart';

void main() {
  const engine = PipelineInterpreter();

  final assetDirectory = Directory('assets/rules');
  final assetFiles = assetDirectory
      .listSync()
      .whereType<File>()
      .where(
        (file) =>
            file.path.toLowerCase().endsWith('.json') &&
            file.uri.pathSegments.last != 'index.json',
      )
      .toList(growable: false);

  test('numeric series IDs come from the detail path', () {
    final source = AdapterRegistry.descriptorFor('xifanacg')!;
    const nested = 'https://example.com/search?next=/anime/42';
    expect(source.resolveNumericId(nested), stableSourceId(nested));
    expect(
      source.resolveNumericId('https://example.com/anime/7?q=/anime/42'),
      7,
    );
    expect(source.resolveNumericId('42'), 42);
  });

  test('all built-in assets contain valid v2 pipeline rules', () {
    for (final file in assetFiles) {
      final name = file.uri.pathSegments.last;
      final decoded = SourceCodec.decode(file.readAsStringSync().trim());
      expect(decoded, isA<Map>(), reason: '$name must contain a JSON object');

      // Use the same parser as BundledRuleStore, without import normalization.
      final rule = CustomSourceConfig.fromJson(
        Map<String, dynamic>.from(decoded as Map),
      ).rule;
      expect(
        AdapterRegistry.isBuiltinSource(rule.id) &&
            BundledRuleStore.assetFor(rule.id) ==
                file.path.replaceAll(r'\', '/'),
        isTrue,
        reason: '$name registry mismatch',
      );
      expect(rule.baseUrl, isNotEmpty, reason: '$name missing baseUrl');
      expect(rule.search, isNotEmpty, reason: '$name missing search pipeline');
      expect(rule.detail, isNotEmpty, reason: '$name missing detail pipeline');
      expect(rule.play, isNotEmpty, reason: '$name missing play pipeline');

      final validation = RuleValidator.validate(rule);
      expect(
        validation.isValid,
        isTrue,
        reason: '$name invalid: ${validation.errors.join('; ')}',
      );
    }
  });

  test('bundled revisions identify the exact shipped rule contents', () {
    final index =
        jsonDecode(File(BundledRuleStore.indexAsset).readAsStringSync()) as Map;
    expect(index['format'], 'anx-rulehub/2');
    final entries = (index['entries'] as List).cast<Map>();
    final keys = AdapterRegistry.builtinSources.map((source) => source.key);
    expect(entries.map((entry) => entry['key']).toSet(), keys.toSet());
    expect(entries.length, keys.length);
    for (final entry in entries) {
      final path = BundledRuleStore.assetFor(entry['key'] as String);
      expect(path, 'assets/rules/${entry['ref']}');
      final body = File(path).readAsStringSync().replaceAll('\r\n', '\n');
      expect(
        sha256.convert(utf8.encode(body)).toString(),
        entry['sha256'],
        reason: '${entry['key']}: sync content and rev together',
      );
      expect(entry['rev'], isNonNegative);
    }
  });

  test(
    'Xifan requests playback for the source selected on the episode page',
    () async {
      final asset = File(BundledRuleStore.assetFor('xifanacg'));
      final rule = CustomSourceConfig.fromJson(
        jsonDecode(asset.readAsStringSync()) as Map<String, dynamic>,
      ).rule;
      const page =
          'https://next.xifanacg.com/anime/3252/play/47463?source=xfxf1';
      const endpoint =
          'https://api.xifanacg.com/functions/v1/issue-web-playback';
      const media = 'https://cdn.example/episode.mp4';
      final host = FakeHost({
        page:
            r'<script>self.__next_f.push([1,"{\"initialSourceId\":4}"])</script>',
        endpoint: jsonEncode({'url': media}),
      });
      expect((await engine.runPlayMedia(rule, host, page)).url, media);
      expect(host.requests.map((request) => request.url), [page, endpoint]);
      expect(jsonDecode(host.requests.last.body as String), {
        'action': 'fallback',
        'episode_id': 47463,
        'source_id': 4,
      });

      final missingSource = FakeHost({page: '<html></html>'});
      expect(
        (await engine.runPlayMedia(rule, missingSource, page)).url,
        isEmpty,
      );
      expect(missingSource.requests.map((request) => request.url), [page]);
    },
  );
}
