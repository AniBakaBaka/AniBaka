import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:html/dom.dart' show Element;

import 'package:baka/core/app_logger.dart';
import 'package:baka/source/engine/pipeline_host.dart';
import 'package:baka/source/engine/rule_language_spec.dart';
import 'package:baka/source/engine/torrent_records.dart';
import 'package:baka/source/hls/hls_playlist.dart';
import 'package:baka/source/html_parser.dart';
import 'package:baka/source/models/series.dart';
import 'package:baka/source/models/source.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/runtime/request_scheduler.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/video_url_extractor.dart';
import 'package:baka/utils/title_matcher.dart';

typedef _Lookup = String? Function(String);
typedef _Media = ({
  Map<String, String> headers,
  List<String> cookieNames,
  List<String> cookiePrefixes,
});
typedef _FirstFrame = ({
  List<PipelineStep> resume,
  int nextStep,
  int stepCount,
  Iterator<List<PipelineStep>> alternatives,
  int mark,
  bool? matched,
  Object? value,
  String? page,
  _Media media,
});

typedef PipelinePlayResult = ({
  String url,
  HlsPlaylist? playlist,
  Map<String, String> mediaHeaders,
  List<String> cookieNames,
  List<String> cookiePrefixes,
});

final class _TokenNode {
  Map<int, _TokenNode>? children;
  String? value;
}

/// 每次搜索、详情或播放各自持有一份数据和解析缓存。
class _PipelineRun {
  _PipelineRun(this.host, String base, String inputName, String input)
    : priority = inputName == 'episodeId'
          ? RequestPriority.play
          : RequestPriority.search,
      entryId = inputName == 'keyword' ? null : input.trim(),
      entryUrl = inputName == 'keyword'
          ? ''
          : VideoUrlExtractor.toAbsolute(input, base),
      vars = {
        'baseUrl': base,
        inputName: input,
        'timestamp': DateTime.now().millisecondsSinceEpoch.toString(),
      },
      value = input;

  final PipelineHost host;
  final RequestPriority priority;
  final String? entryId;
  final String entryUrl;
  final Map<String, String> vars;
  final branches = <_FirstFrame>[];
  late final undo = <(String, String?)>[];
  late final _templates = <String, String Function(_Lookup)>{};
  Object? value;
  String? loadedUrl;
  _Media media = const (headers: {}, cookieNames: [], cookiePrefixes: []);
  late final htmlParser = HtmlParser();
  late final seriesById = <String, Series>{};
  late final sources = <Source>[];

  String? _jsonText;
  Object? _decoded;
  Object? get json {
    final input = value;
    if (input is! String) return input;
    if (!identical(input, _jsonText)) {
      _decoded = PipelineInterpreter._asJson(input);
      _jsonText = input;
    }
    return _decoded;
  }

  String get currentString => value is String ? value as String : '';
  String get baseUrl => vars['baseUrl']!;
  String get pageUrl => loadedUrl ?? entryUrl;
  String get resolutionBase => pageUrl.isEmpty ? baseUrl : pageUrl;
  String baseFor(String link) =>
      loadedUrl == null && link.trim() == entryId ? baseUrl : resolutionBase;
  String? resolve(String name) => name == 'url' ? currentString : vars[name];
  String render(String? template) {
    if (template == null) return currentString;
    if (!template.contains('{')) return template;
    final render = _templates[template] ??=
        PipelineInterpreter._compileTemplate(template);
    return render(resolve);
  }

  bool addSources(Iterable<Source> found) {
    final before = sources.length;
    sources.addAll(found);
    return sources.length != before;
  }

  void setVar(String name, String value) {
    if (branches.isNotEmpty) undo.add((name, vars[name]));
    vars[name] = value;
  }
}

/// anx-rule/2 顺序解释器；实例无状态，可并发复用。
class PipelineInterpreter {
  const PipelineInterpreter();

  static final RegExp _templatePattern = RuleLanguageSpec.templatePlaceholder;
  static final RegExp _viewportMetaPattern = RegExp(
    r'''<meta\b(?=[^>]*\bname\s*=\s*["']viewport["'])[^>]*\bid\s*=\s*["']([^"']+)["'][^>]*>''',
    caseSensitive: false,
  );
  static final RegExp _charsetMetaPattern = RegExp(
    r'''<meta\b(?=[^>]*\bcharset\s*=)[^>]*\bid\s*=\s*["']([^"']+)["'][^>]*>''',
    caseSensitive: false,
  );
  static final RegExp _macCmsChallengePattern = RegExp(
    r'身份验证|安全验证|点击访问|smart_verify|请输入验证码|verify_check|/verify/index\.html|雷池 WAF|altcha-widget|aegis_altcha',
    caseSensitive: false,
  );
  static final RegExp _smartVerifyButtonPattern = RegExp(
    r'''\bid\s*=\s*["']smart-verify-btn["']''',
    caseSensitive: false,
  );
  static final RegExp _verifyCheckUrlPattern = RegExp(
    r'''["']([^"']*verify_check[^"']*)["']''',
    caseSensitive: false,
  );
  static final RegExp _verifyCheckKeyPattern = RegExp(
    r'new\s+Uint8Array\s*\(\s*\[([^\]]+)\]\s*\)',
    caseSensitive: false,
  );
  static final RegExp _ecPlayerConfigPattern = RegExp(
    r'''(?:let|var)\s+ConFig\s*=\s*(\{[\s\S]*?\})\s*,\s*box\s*=''',
    caseSensitive: false,
  );
  static final RegExp _nonHexPattern = RegExp(r'[^0-9a-fA-F]');
  static final RegExp _httpSchemePattern = RegExp(
    r'^https?://',
    caseSensitive: false,
  );
  static final RegExp _trailingSlashesPattern = RegExp(r'/+$');

  /// Bound dynamically rendered patterns without flushing unrelated entries.
  static const _regexCacheLimit = 64;
  static final Map<(String, bool, bool), RegExp> _regexCache = {};

  static RegExp _cachedRegExp(
    String pattern, {
    bool ignoreCase = false,
    bool dotAll = false,
  }) {
    final key = (pattern, ignoreCase, dotAll);
    final hit = _regexCache[key];
    if (hit != null) return hit;
    final regex = RegExp(pattern, caseSensitive: !ignoreCase, dotAll: dotAll);
    if (_regexCache.length >= _regexCacheLimit) {
      _regexCache.remove(_regexCache.keys.first);
    }
    return _regexCache[key] = regex;
  }

  Future<List<Series>> runSearch(
    SourceRule rule,
    PipelineHost host,
    String keyword,
  ) async {
    final ctx = _PipelineRun(host, rule.baseUrl, 'keyword', keyword);
    await _runSteps(rule.search, ctx);
    return ctx.seriesById.values.toList(growable: false);
  }

  Future<List<Source>> runDetail(
    SourceRule rule,
    PipelineHost host,
    String seriesId,
  ) async {
    final ctx = _PipelineRun(host, rule.baseUrl, 'seriesId', seriesId);
    await _runSteps(rule.detail, ctx);
    return ctx.sources;
  }

  Future<PipelinePlayResult> runPlayMedia(
    SourceRule rule,
    PipelineHost host,
    String episodeId,
  ) async {
    final ctx = _PipelineRun(host, rule.baseUrl, 'episodeId', episodeId);
    await _runSteps(rule.play, ctx);
    final url = ctx.currentString;
    final playlist = ctx.value is HlsPlaylist ? ctx.value as HlsPlaylist : null;
    if (url.isEmpty && playlist == null) {
      return (
        url: '',
        playlist: null,
        mediaHeaders: const <String, String>{},
        cookieNames: const <String>[],
        cookiePrefixes: const <String>[],
      );
    }
    return (
      url: VideoUrlExtractor.normalizeResolvedUrl(url, ctx.baseFor(url)),
      playlist: playlist,
      mediaHeaders: ctx.media.headers,
      cookieNames: ctx.media.cookieNames,
      cookiePrefixes: ctx.media.cookiePrefixes,
    );
  }

  Future<void> _runSteps(List<PipelineStep> steps, _PipelineRun ctx) async {
    final stack = ctx.branches;
    var nextStep = 0;
    var stepCount = steps.length;
    // 有收集步骤时看是否命中，重复 ID 也算命中。其余分支看当前值。
    bool? matched;
    while (true) {
      SourceOperation.check();
      if (steps.length != stepCount) throw ConcurrentModificationError(steps);
      if (nextStep == stepCount) {
        if (stack.isEmpty) return;
        final frame = stack.last;
        if (matched ?? _isNonEmpty(ctx.value)) {
          matched ??= frame.matched;
        } else {
          final undo = ctx.undo;
          while (undo.length > frame.mark) {
            final (name, old) = undo.removeLast();
            if (old == null) {
              ctx.vars.remove(name);
            } else {
              ctx.vars[name] = old;
            }
          }
          ctx.loadedUrl = frame.page;
          ctx.media = frame.media;
          if (frame.alternatives.moveNext()) {
            ctx.value = frame.value;
            matched = null;
            steps = frame.alternatives.current;
            nextStep = 0;
            stepCount = steps.length;
            continue;
          }
          ctx.value = '';
          matched = frame.matched;
        }
        steps = frame.resume;
        nextStep = frame.nextStep;
        stepCount = frame.stepCount;
        stack.removeLast();
        // 内层已提交的变量仍可能被外层回滚。
        if (stack.isEmpty) ctx.undo.clear();
        continue;
      }
      final step = steps[nextStep++];
      bool? produced;
      switch (step.op) {
        case 'first':
          final alternatives = step.branches.iterator;
          if (alternatives.moveNext()) {
            stack.add((
              resume: steps,
              nextStep: nextStep,
              stepCount: stepCount,
              alternatives: alternatives,
              mark: ctx.undo.length,
              matched: matched,
              value: ctx.value,
              page: ctx.loadedUrl,
              media: ctx.media,
            ));
            steps = alternatives.current;
            nextStep = 0;
            stepCount = steps.length;
            matched = null;
          } else {
            ctx.value = '';
          }
        case 'template':
          ctx.value = ctx.render(step.str('value') ?? '');
        case 'setVar':
          ctx.setVar(
            step.str('name') ?? '_',
            ctx.render(step.str('value') ?? ''),
          );
        case 'query':
          _opQuery(step, ctx);
        case 'fetch':
        case 'follow':
          await _opFetch(step, ctx);
        case 'delay':
          final ms = step.intValue('ms') ?? step.intValue('delay') ?? 0;
          if (ms > 0) {
            await SourceOperation.delay(Duration(milliseconds: ms));
          }
        case 'select':
          await _opSelect(step, ctx);
        case 'urlDecode':
          final input = ctx.render(step.str('input'));
          ctx.value = _decodeComponent(input, form: step.flag('form')) ?? '';
        case 'regex':
          _opRegex(step, ctx);
        case 'replace':
          _opReplace(step, ctx);
        case 'json':
          ctx.value = jsonPath(ctx.json, step.str('path') ?? '');
        case 'pick':
          _opPick(step, ctx);
        case 'crypto':
          _opCrypto(step, ctx);
        case 'baseN':
          _opBaseN(step, ctx);
        case 'ecPlayer':
          _opEcPlayer(step, ctx);
        case 'maccmsVerify':
          await _opMacCmsVerify(step, ctx);
        case 'searchList':
        case 'episodes':
        case 'torrentRecords':
          produced = _collectHtml(step, ctx);
        case 'jsonSeries':
          produced = _appendJsonSeries(ctx.json, step, ctx);
        case 'jsonEpisodes':
          produced = ctx.addSources(_jsonEpisodes(step, ctx));
        case 'maccmsApiEpisodes':
          produced = ctx.addSources(_maccmsApiEpisodes(step, ctx));
        case 'videoUrl':
          ctx.value = VideoUrlExtractor.extractBest(
            ctx.currentString.trim(),
            ctx.resolutionBase,
          );
        case 'hlsManifest':
          ctx.value = HlsPlaylist.tryParseVod(
            ctx.currentString,
            ctx.resolutionBase,
          );
        case 'setMediaHeaders':
          _opSetMediaHeaders(step, ctx);
        case 'playerAaaa':
          _opPlayerAaaa(step, ctx);
        case 'playerDecrypt':
          _opPlayerDecrypt(step, ctx);
        case 'sniff':
          await _opSniff(step, ctx);
        case 'hhPlayer':
          await _opHhPlayer(step, ctx);
        case 'maccmsSuggest':
          produced = await _opMaccmsSuggest(step, ctx);
        default:
          Log.w('Pipeline', '未知 op: ${step.op}');
          ctx.value = '';
      }
      if (produced != null) matched = produced || matched == true;
    }
  }

  /// `fetch` / `follow`：发起 HTTP 请求，当前值变为响应体。
  /// `follow` 默认使用当前值作为 URL。
  Future<void> _opFetch(PipelineStep step, _PipelineRun ctx) async {
    final template = step.str('url');
    final rawUrl = ctx.render(template == '' ? null : template).trim();
    if (rawUrl.isEmpty) {
      ctx.value = '';
      return;
    }

    final delayMs = step.intValue('delayMs') ?? step.intValue('delay') ?? 0;
    if (delayMs > 0) {
      await SourceOperation.delay(Duration(milliseconds: delayMs));
    }
    final url = VideoUrlExtractor.toAbsolute(rawUrl, ctx.baseFor(rawUrl));
    final method = (step.str('method') ?? 'GET').toUpperCase();
    final headers = _renderMap(step.params['headers'], ctx);
    Object? body;
    final bodyParam = step.params['body'];
    if (bodyParam is Map) {
      body = _renderMap(bodyParam, ctx);
    } else if (bodyParam is String) {
      body = ctx.render(bodyParam);
    }

    ctx.value = await ctx.host.fetch(
      url,
      method: method,
      headers: headers.isEmpty ? null : headers,
      body: body,
      referer: ctx.pageUrl.isEmpty ? null : ctx.pageUrl,
      contentType: step.str('contentType'),
      priority: ctx.priority,
    );
    ctx.loadedUrl = url;
  }

  /// `select`：CSS 选择器取值；all=true 时可跟随 nextSelector 分页收集。
  Future<void> _opSelect(PipelineStep step, _PipelineRun ctx) async {
    final selector = step.str('css') ?? '';
    final attr = step.str('attr') ?? 'text';
    if (selector.isEmpty) {
      ctx.value = '';
      return;
    }
    String read(Element element) => switch (attr) {
      'text' => element.text.trim(),
      'html' => element.innerHtml,
      _ => element.attributes[attr] ?? '',
    };
    if (step.flag('all')) {
      final values = <String>[];
      final nextSelector = step.str('nextSelector')?.trim() ?? '';
      final maxPages = (step.intValue('maxPages') ?? 32).clamp(1, 256);
      final unique = step.flag('unique') ? <String>{} : null;
      final void Function(String) add = unique?.add ?? values.add;
      final visited = nextSelector.isEmpty || maxPages == 1
          ? null
          : <String>{Uri.parse(ctx.resolutionBase).removeFragment().toString()};
      late final headers = _renderMap(step.params['headers'], ctx);
      var html = ctx.currentString;
      for (var page = 0; page < maxPages && html.trim().isNotEmpty; page++) {
        SourceOperation.check();
        final pageUrl = ctx.resolutionBase;
        final document = ctx.htmlParser.documentFor(html);
        for (final element in document.querySelectorAll(selector)) {
          final value = read(element);
          if (value.isNotEmpty) add(value);
        }
        if (visited == null || page + 1 >= maxPages) break;
        final href = document
            .querySelector(nextSelector)
            ?.attributes['href']
            ?.trim();
        if (href == null || href.isEmpty) break;
        final link = Uri.tryParse(href);
        final next = link == null
            ? null
            : Uri.tryParse(pageUrl)?.resolveUri(link).removeFragment();
        if (next == null ||
            (next.scheme != 'http' && next.scheme != 'https') ||
            !visited.add(next.toString())) {
          break;
        }
        html = await ctx.host.fetch(
          next.toString(),
          headers: headers.isEmpty ? null : headers,
          referer: pageUrl,
          priority: ctx.priority,
        );
        SourceOperation.check();
        ctx.loadedUrl = next.toString();
      }
      ctx.value = unique?.toList(growable: false) ?? values;
    } else {
      final element = ctx.htmlParser
          .documentFor(ctx.currentString)
          .querySelector(selector);
      ctx.value = element == null ? '' : read(element);
    }
  }

  void _opQuery(PipelineStep step, _PipelineRun ctx) {
    final name = step.str('name') ?? step.str('key') ?? '';
    if (name.isEmpty) {
      ctx.value = '';
      return;
    }

    final template = step.str('input');
    final input = template == null && ctx.pageUrl.isNotEmpty
        ? ctx.pageUrl
        : ctx.render(template);
    var value = '';
    try {
      value = Uri.parse(input).queryParameters[name] ?? '';
    } catch (_) {}
    if (value.isEmpty) {
      value = step.str('default') ?? '';
    }

    final varName = step.str('var');
    if (varName != null && varName.isNotEmpty) {
      ctx.setVar(varName, value);
    }
    ctx.value = value;
  }

  /// `regex`：正则提取。group 默认 1；all=true 返回所有匹配的该组。
  void _opRegex(PipelineStep step, _PipelineRun ctx) {
    final source = ctx.currentString;
    final pattern = ctx.render(step.str('pattern') ?? '');
    if (pattern.isEmpty) {
      ctx.value = '';
      return;
    }
    final group = step.intValue('group') ?? 1;
    try {
      final regex = _cachedRegExp(pattern, ignoreCase: step.flag('ignoreCase'));
      if (step.flag('all')) {
        final values = <String>[];
        for (final match in regex.allMatches(source)) {
          final value = group <= match.groupCount
              ? match.group(group) ?? ''
              : '';
          if (value.isNotEmpty) values.add(value);
        }
        ctx.value = values;
      } else {
        final match = regex.firstMatch(source);
        ctx.value = (match != null && group <= match.groupCount)
            ? (match.group(group) ?? '')
            : '';
      }
    } catch (e) {
      Log.w('Pipeline', 'regex 错误: $e');
      ctx.value = '';
    }
  }

  /// `replace`：字符串或正则替换。
  ///
  /// - `pattern`：待替换文本；`regex=true` 时按正则解释。
  /// - `replacement`：替换文本，默认空串。
  /// - `input`：可选模板；默认使用当前字符串值。
  /// - `first`：仅替换首个命中；默认替换全部。
  void _opReplace(PipelineStep step, _PipelineRun ctx) {
    final pattern = ctx.render(step.str('pattern') ?? '');
    if (pattern.isEmpty) {
      ctx.value = '';
      return;
    }
    final replacement = ctx.render(step.str('replacement') ?? '');
    final source = ctx.render(step.str('input'));

    try {
      final Pattern matcher = step.flag('regex')
          ? _cachedRegExp(
              pattern,
              ignoreCase: step.flag('ignoreCase'),
              dotAll: step.flag('dotAll'),
            )
          : pattern;
      ctx.value = step.flag('first')
          ? source.replaceFirst(matcher, replacement)
          : source.replaceAll(matcher, replacement);
    } catch (e) {
      Log.w('Pipeline', 'replace 错误: $e');
      ctx.value = '';
    }
  }

  void _opPick(PipelineStep step, _PipelineRun ctx) {
    final index = int.tryParse(ctx.render(step.str('index') ?? '0').trim());
    final value = ctx.value;
    if (index == null || index < 0 || value is! List || index >= value.length) {
      ctx.value = '';
      return;
    }
    final item = value[index];
    ctx.value = item is List || item is Map ? item : item?.toString() ?? '';
  }

  /// `crypto`：加解密 / 摘要变换。
  ///
  /// - `algo`：`base64` / `md5` / `sha1` / `sha256` / `aes-cbc` / `aes-gcm`。
  /// - `mode`：`encrypt` / `decrypt`（默认 decrypt；摘要类忽略）。
  /// - `input`：模板，默认取当前值。
  /// - `key` / `iv`：模板；配 `keyEncoding` / `ivEncoding`（`utf8`/`base64`/`hex`）
  ///   决定如何转成字节。派生密钥场景（如站点把 AES key 拆散在页面里、
  ///   前端拼接后 base64）用 `template` 先拼好、`keyEncoding: base64` 即可。
  /// - `ivRandom`：整数，忽略 `iv` 改用 N 字节安全随机 IV（GCM 加密必需）。
  /// - `ivVar`：把本次使用的 IV（base64）写入该变量，供后续构造请求体引用。
  /// - `ivPrefix`：AES-CBC 解密时，从输入字节的前 16 字节读取 IV。
  /// - `inputEncoding`：AES 解密时输入密文的编码（`base64` 默认 / `hex`）。
  /// - `outputEncoding`：AES 加密输出编码（`base64` 默认 / `hex`）；
  ///   AES 解密输出按明文文本处理。
  void _opCrypto(PipelineStep step, _PipelineRun ctx) {
    final algo = (step.str('algo') ?? '').toLowerCase();
    final mode = (step.str('mode') ?? 'decrypt').toLowerCase();
    final input = ctx.render(step.str('input'));

    try {
      switch (algo) {
        case 'base64':
          // 解码失败时保留原值：playerAaaa 已按 encrypt 字段自动解码，
          // 此时输入可能已是明文 URL，不应视为管线失败。
          ctx.value = mode == 'encrypt'
              ? base64.encode(utf8.encode(input))
              : _tryBase64Decode(input);
          break;
        case 'md5':
          ctx.value = md5.convert(utf8.encode(input)).toString();
          break;
        case 'sha1':
          ctx.value = sha1.convert(utf8.encode(input)).toString();
          break;
        case 'sha256':
          ctx.value = sha256.convert(utf8.encode(input)).toString();
          break;
        case 'aes-cbc':
          ctx.value = _aes(step, ctx, input, enc.AESMode.cbc, mode);
          break;
        case 'aes-gcm':
          ctx.value = _aes(step, ctx, input, enc.AESMode.gcm, mode);
          break;
        default:
          Log.w('Pipeline', '未知 crypto algo: $algo');
      }
    } catch (e) {
      Log.w('Pipeline', 'crypto 错误: $e');
      ctx.value = '';
    }
  }

  static String _tryBase64Decode(String input) {
    try {
      return utf8.decode(base64.decode(base64.normalize(input.trim())));
    } catch (_) {
      return input;
    }
  }

  /// 按编码把字符串转成字节。
  static Uint8List _decodeBytes(String value, String encoding) {
    switch (encoding) {
      case 'base64':
        return base64.decode(base64.normalize(value.trim()));
      case 'hex':
        final hex = value.trim().replaceAll(_nonHexPattern, '');
        final bytes = Uint8List(hex.length ~/ 2);
        for (var i = 0; i < bytes.length; i++) {
          bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
        }
        return bytes;
      default:
        return utf8.encode(value);
    }
  }

  String _aes(
    PipelineStep step,
    _PipelineRun ctx,
    String input,
    enc.AESMode aesMode,
    String mode,
  ) {
    final keyBytes = _decodeBytes(
      ctx.render(step.str('key') ?? ''),
      (step.str('keyEncoding') ?? 'utf8').toLowerCase(),
    );

    Uint8List? cipherBytes = mode == 'encrypt'
        ? null
        : _decodeBytes(
            input,
            (step.str('inputEncoding') ?? 'base64').toLowerCase(),
          );
    final ivRandom = step.intValue('ivRandom');
    final enc.IV ivObj;
    if (step.flag('ivPrefix')) {
      const blockSize = 16;
      if (aesMode != enc.AESMode.cbc ||
          cipherBytes == null ||
          cipherBytes.length < 2 * blockSize ||
          cipherBytes.length % blockSize != 0) {
        throw const FormatException('无效的 AES-CBC IV 前缀或密文长度');
      }
      ivObj = enc.IV(Uint8List.sublistView(cipherBytes, 0, blockSize));
      cipherBytes = Uint8List.sublistView(cipherBytes, blockSize);
    } else if (ivRandom != null && ivRandom > 0) {
      ivObj = enc.IV.fromSecureRandom(ivRandom);
    } else {
      ivObj = enc.IV(
        _decodeBytes(
          ctx.render(step.str('iv') ?? ''),
          (step.str('ivEncoding') ?? 'utf8').toLowerCase(),
        ),
      );
    }
    final ivVar = step.str('ivVar');
    if (ivVar != null && ivVar.isNotEmpty) {
      ctx.setVar(ivVar, base64.encode(ivObj.bytes));
    }

    // GCM 不使用块填充；CBC 用 PKCS7。
    final encrypter = enc.Encrypter(
      enc.AES(
        enc.Key(keyBytes),
        mode: aesMode,
        padding: aesMode == enc.AESMode.gcm ? null : 'PKCS7',
      ),
    );

    if (mode == 'encrypt') {
      final encrypted = encrypter.encrypt(input, iv: ivObj);
      return (step.str('outputEncoding') ?? 'base64').toLowerCase() == 'hex'
          ? encrypted.base16
          : encrypted.base64;
    }
    return encrypter.decrypt(enc.Encrypted(cipherBytes!), iv: ivObj).trim();
  }

  /// `baseN`：整数 ↔ 自定义字母表进制串（小端），可加固定前后缀。
  ///
  /// 用于把数值 id 编成站点短码路由。
  /// - `mode`：`encode`（默认，数字→短码） / `decode`（短码→数字）。
  /// - `alphabet`：进制字母表，长度即基数。
  /// - `prefix` / `suffix`：编码结果的固定前后缀（decode 时会先剥离）。
  /// - `input`：模板，默认取当前值。
  void _opBaseN(PipelineStep step, _PipelineRun ctx) {
    final alphabet = step.str('alphabet') ?? '';
    final mode = (step.str('mode') ?? 'encode').toLowerCase();
    final prefix = step.str('prefix') ?? '';
    final suffix = step.str('suffix') ?? '';
    final input = ctx.render(step.str('input')).trim();
    if (alphabet.length < 2 || input.isEmpty) {
      ctx.value = input;
      return;
    }
    final base = alphabet.length;

    if (mode == 'decode') {
      var code = input;
      if (prefix.isNotEmpty && code.startsWith(prefix)) {
        code = code.substring(prefix.length);
      }
      if (suffix.isNotEmpty && code.endsWith(suffix)) {
        code = code.substring(0, code.length - suffix.length);
      }
      var value = 0;
      var place = 1;
      for (var i = 0; i < code.length; i++) {
        final digit = alphabet.indexOf(code[i]);
        if (digit < 0) {
          ctx.value = input;
          return;
        }
        value += digit * place;
        place *= base;
      }
      ctx.value = value.toString();
      return;
    }

    final number = int.tryParse(input);
    if (number == null || number < 0) {
      ctx.value = input;
      return;
    }
    ctx.value = '$prefix${_encodeLittleEndianBaseN(number, alphabet)}$suffix';
  }

  /// `maccmsSuggest`：封装 maccms 系列 suggest 搜索接口。
  /// 内部构造请求 URL，不暴露 ajax 路径。
  ///
  /// 可选参数：
  /// - `mid`：分类 ID，默认 `1`
  /// - `limit`：返回条数，默认 `20`
  /// - `headers`：额外请求头（默认附带 `X-Requested-With: XMLHttpRequest`）
  /// - `detailUrlTemplate`：详情页 URL 模板，如 `/bangumi/{id}.html`
  /// - `idTransform` / `idAlphabet` / `idPrefix` / `idSuffix`：ID 变换
  /// - `idKey` / `nameKey` / `imageKey` / `urlKey` / `descKey` / `listPath`
  /// - `verify`：是否在收到验证页时自动尝试 maccms smart_verify
  Future<bool> _opMaccmsSuggest(PipelineStep step, _PipelineRun ctx) async {
    final base = ctx.baseUrl;
    final mid = step.str('mid') ?? '1';
    final limit = step.str('limit') ?? '20';
    final keyword = ctx.vars['keyword'] ?? '';

    final headers = <String, String>{
      'X-Requested-With': 'XMLHttpRequest',
      ..._renderMap(step.params['headers'], ctx),
    };

    const paths = ['/index.php/ajax/suggest', '/ajax/suggest'];

    for (final path in paths) {
      SourceOperation.check();
      final url = VideoUrlExtractor.toAbsolute(
        '$path?mid=$mid&wd=${Uri.encodeComponent(keyword)}&limit=$limit',
        base,
      );
      final text = await ctx.host.fetch(
        url,
        headers: headers,
        priority: ctx.priority,
      );
      ctx.loadedUrl = url;

      var candidate = text;
      if (step.flag('verify') && _needsMacCmsVerification(text)) {
        if (_supportsMacCmsSmartVerify(text)) {
          final verified = await _macCmsSmartVerify(url, ctx);
          if (verified != null) candidate = verified;
        }
      }

      if (_appendJsonSeries(_asJson(candidate), step, ctx)) return true;
    }
    return false;
  }

  void _opEcPlayer(PipelineStep step, _PipelineRun ctx) {
    final config = _tryJsonObject(
      _ecPlayerConfigPattern.firstMatch(ctx.currentString)?.group(1),
    );
    if (config == null) {
      ctx.value = '';
      return;
    }

    final encryptedUrl = config['url']?.toString().replaceAll(r'\/', '/') ?? '';
    final uid = jsonPath(config, 'config.uid')?.toString().trim() ?? '';
    if (encryptedUrl.isEmpty || uid.isEmpty) {
      ctx.value = '';
      return;
    }

    try {
      final key = renderTemplate(
        step.str('key') ?? '2890{uid}tB959C',
        (name) => name == 'uid' ? uid : ctx.resolve(name),
      );
      final iv = ctx.render(step.str('iv') ?? '2F131BE91247866E');
      final decrypted = enc.Encrypter(
        enc.AES(enc.Key.fromUtf8(key), mode: enc.AESMode.cbc, padding: 'PKCS7'),
      ).decrypt64(encryptedUrl, iv: enc.IV.fromUtf8(iv)).trim();
      ctx.value = VideoUrlExtractor.normalizeResolvedUrl(
        decrypted.replaceAll(r'\/', '/'),
        ctx.resolutionBase,
      );
    } catch (e) {
      Log.w('Pipeline', 'ecPlayer 解密失败: $e');
      ctx.value = '';
    }
  }

  Future<void> _opMacCmsVerify(PipelineStep step, _PipelineRun ctx) async {
    final html = ctx.currentString;
    if (!_needsMacCmsVerification(html)) return;

    final verified = _supportsMacCmsVerifyCheck(html)
        ? await _macCmsVerifyCheck(html, ctx.pageUrl, ctx)
        : _supportsMacCmsSmartVerify(html)
        ? await _macCmsSmartVerify(ctx.pageUrl, ctx)
        : null;
    if (verified == null) {
      ctx.value = '';
      return;
    }
    ctx.value = verified;
  }

  /// 执行 maccms smart_verify 流程，成功后重新请求 [pageUrl] 并返回响应体。
  /// 失败时返回 `null`。
  Future<String?> _macCmsSmartVerify(String pageUrl, _PipelineRun ctx) async {
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final token = md5
        .convert(utf8.encode('${ts}Lmm2026@VipS3cr3t!Kx9PqZ'))
        .toString();
    return _submitMacCmsVerify(
      '/index.php/ajax/smart_verify',
      {'smart_token': token, 'ts': ts.toString()},
      pageUrl,
      ctx,
    );
  }

  /// 以表单 POST 提交 MacCMS 验证请求；成功后重新请求 [pageUrl] 并返回
  /// 响应体，失败或 [pageUrl] 为空时返回 `null`。
  Future<String?> _submitMacCmsVerify(
    String verifyUrl,
    Map<String, String> body,
    String pageUrl,
    _PipelineRun ctx,
  ) async {
    final base = ctx.baseUrl.replaceFirst(_trailingSlashesPattern, '');
    final response = await ctx.host.fetch(
      VideoUrlExtractor.toAbsolute(verifyUrl, base),
      method: 'POST',
      body: body,
      headers: const {'X-Requested-With': 'XMLHttpRequest'},
      referer: pageUrl.isEmpty ? '$base/' : pageUrl,
      contentType: 'form',
      priority: ctx.priority,
    );
    SourceOperation.check();
    if (!_isMacCmsVerifySuccess(response) || pageUrl.isEmpty) return null;
    return ctx.host.fetch(pageUrl, referer: pageUrl, priority: ctx.priority);
  }

  /// 执行部分 MacCMS 站点使用的时间戳异或验证流程。
  ///
  /// 页面会内嵌 `Uint8Array` 密钥，并把当前毫秒时间戳逐字节异或、
  /// Base64 编码后提交到 `verify_check`。Cookie 由宿主请求会话持久化。
  Future<String?> _macCmsVerifyCheck(
    String html,
    String pageUrl,
    _PipelineRun ctx,
  ) async {
    final urlMatch = _verifyCheckUrlPattern.firstMatch(html);
    final keyMatch = _verifyCheckKeyPattern.firstMatch(html);
    if (urlMatch == null || keyMatch == null) return null;

    final key = <int>[];
    for (final part in keyMatch.group(1)!.split(',')) {
      final value = part.trim();
      final parsed = value.toLowerCase().startsWith('0x')
          ? int.tryParse(value.substring(2), radix: 16)
          : int.tryParse(value);
      if (parsed == null || parsed < 0 || parsed > 255) return null;
      key.add(parsed);
    }
    if (key.isEmpty) return null;

    final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
    final bytes = utf8.encode(timestamp);
    final token = base64.encode(
      List<int>.generate(
        bytes.length,
        (index) => bytes[index] ^ key[index % key.length],
      ),
    );

    final rawVerifyUrl = urlMatch
        .group(1)!
        .replaceAll(r'\/', '/')
        .replaceAll('&amp;', '&');
    return _submitMacCmsVerify(rawVerifyUrl, {'i': token}, pageUrl, ctx);
  }

  bool _collectHtml(PipelineStep step, _PipelineRun ctx) {
    final html = ctx.currentString;
    if (html.isEmpty || step.op == 'torrentRecords' && html.trim().isEmpty) {
      return false;
    }
    final document = ctx.htmlParser.documentFor(html);
    final verificationSelector = step.str('verificationSelector');
    if (step.op == 'searchList' &&
        verificationSelector != null &&
        verificationSelector.isNotEmpty &&
        document.querySelector(verificationSelector) != null) {
      final page = Uri.tryParse(ctx.pageUrl);
      final source = Uri.tryParse(ctx.baseUrl);
      if (page != null &&
          (page.scheme == 'https' || page.scheme == 'http') &&
          page.host.isNotEmpty &&
          page.scheme == source?.scheme &&
          page.authority == source?.authority) {
        throw SourceSearchVerificationRequired(page);
      }
    }
    if (step.op == 'episodes') {
      final episodeNumberPattern = step.str('episodeNumberPattern');
      final sources = HtmlParser.parseSources(
        document,
        baseUrl: ctx.resolutionBase,
        listSelectors: step.strList('listSelectors'),
        tabSelectors: step.strList('tabSelectors'),
        tabAttr: step.str('tabAttr') ?? 'text',
        roadsXPath: step.str('roadsXPath'),
        itemsXPath: step.str('itemsXPath') ?? '',
        reverseEpisodes: step.flag('reverseEpisodes'),
        episodeNumberPattern: episodeNumberPattern == null
            ? null
            : _cachedRegExp(episodeNumberPattern),
      );

      return ctx.addSources(step.flag('reverse') ? sources.reversed : sources);
    }

    final Iterable<Series> rows;
    if (step.op == 'torrentRecords') {
      final parser = TorrentRecordParser(
        document: document,
        params: step.params,
        baseUrl: ctx.baseUrl,
        pageUrl: ctx.resolutionBase,
      );

      if ((step.str('mode') ?? 'series').toLowerCase() == 'episodes') {
        return ctx.addSources(parser.parseSources());
      }
      rows = parser.parseSeries();
    } else {
      RegExp? namePattern;
      final nameFilter = step.str('nameFilter') ?? '';
      if (nameFilter.isNotEmpty) {
        try {
          namePattern = _cachedRegExp(nameFilter);
        } on FormatException catch (e) {
          Log.w('Pipeline', 'nameFilter 错误: $e');
        }
      }
      rows = HtmlParser.parseSearchResults(
        document,
        baseUrl: ctx.resolutionBase,
        selectors: step.strList('selectors'),
        detailPattern: step.str('detailPattern'),
        listXPath: step.str('listXPath'),
        nameXPath: step.str('nameXPath') ?? '',
        linkXPath: step.str('linkXPath') ?? '',
        linkSelector: step.str('linkSelector'),
        titleSelector: step.str('titleSelector'),
        titleAttr: step.str('titleAttr') ?? 'text',
        imageSelector: step.str('imageSelector'),
        imageAttr: step.str('imageAttr') ?? 'src',
        nameFilter: namePattern,
        keyword: step.flag('keywordMatch') ? ctx.vars['keyword'] ?? '' : '',
      );
    }
    var matched = false;
    for (final series in rows) {
      ctx.seriesById.putIfAbsent(series.seriesId, () => series);
      matched = true;
    }
    return matched;
  }

  /// `jsonSeries`：从 JSON 列表构建 Series（JSON API 搜索）。
  bool _appendJsonSeries(Object? data, PipelineStep step, _PipelineRun ctx) {
    final suggest = step.op == 'maccmsSuggest';
    final list = jsonPath(
      data,
      step.str('listPath') ?? (suggest ? 'list' : ''),
    );
    if (list is! List || list.isEmpty) return false;
    final readId = _compilePath(step.str('idKey') ?? 'id');
    final readName = _compilePath(step.str('nameKey') ?? 'name');
    final readImage = _compilePath(step.str('imageKey') ?? 'pic');
    final urlKey = step.str('urlKey');
    final readUrl = urlKey == null ? null : _compilePath(urlKey);
    final template = step.str('detailUrlTemplate');
    final renderDetail = template == null ? null : _compileTemplate(template);
    final descKey = step.str('descKey');
    final readDescription = descKey == null ? null : _compilePath(descKey);
    final pageUrl = ctx.resolutionBase;
    late final pageBase = Uri.tryParse(pageUrl);
    late final ruleBase = Uri.tryParse(ctx.baseUrl);
    final alphabet = step.str('idAlphabet') ?? step.str('alphabet') ?? '';
    final encodeId =
        (step.str('idTransform') ?? '').toLowerCase() == 'basen' &&
        alphabet.length >= 2;
    final prefix = step.str('idPrefix') ?? '';
    final suffix = step.str('idSuffix') ?? '';

    final keywordMatch = step.flag('keywordMatch');
    final caseSensitive = keywordMatch && step.flag('caseSensitive');
    final rawKeyword = keywordMatch || suggest
        ? (ctx.vars['keyword'] ?? '').trim()
        : '';
    final keyword = caseSensitive ? rawKeyword : rawKeyword.toLowerCase();
    late final fingerprint = TitleFingerprint(keyword);

    var id = '', rawId = '';
    String? resolveField(String name) => switch (name) {
      'id' => id,
      'rawId' => rawId,
      _ => ctx.resolve(name),
    };
    var matched = false;
    for (final item in list) {
      if (item is! Map && item is! List) continue;
      final name = readName(item)?.toString().trim() ?? '';
      if (name.isEmpty) continue;
      if (keyword.isNotEmpty) {
        final matchName = caseSensitive ? name : name.toLowerCase();
        if (!matchName.contains(keyword) &&
            !keyword.contains(matchName) &&
            (!suggest ||
                keywordMatch ||
                TitleFingerprint(name).similarityTo(fingerprint) <= 0.10)) {
          continue;
        }
      }
      final rawUrl = readUrl?.call(item)?.toString().trim() ?? '';
      final String seriesUrl;
      if (rawUrl.isNotEmpty) {
        seriesUrl = VideoUrlExtractor.toAbsolute(
          rawUrl,
          pageUrl,
          parsedBase: pageBase,
        );
      } else {
        rawId = readId(item)?.toString().trim() ?? '';
        if (rawId.isEmpty) continue;
        id = rawId;
        if (encodeId) {
          final numeric = int.tryParse(rawId);
          if (numeric != null) id = _encodeLittleEndianBaseN(numeric, alphabet);
          id = '$prefix$id$suffix';
        }
        seriesUrl = renderDetail == null
            ? id
            : VideoUrlExtractor.toAbsolute(
                renderDetail(resolveField),
                ctx.baseUrl,
                parsedBase: ruleBase,
              );
      }
      if (seriesUrl.isEmpty) continue;
      matched = true;
      if (ctx.seriesById.containsKey(seriesUrl)) continue;
      final pic = readImage(item)?.toString().trim() ?? '';
      ctx.seriesById[seriesUrl] = Series(
        seriesUrl,
        name,
        image: pic.isEmpty
            ? null
            : VideoUrlExtractor.toAbsolute(pic, pageUrl, parsedBase: pageBase),
        description: readDescription?.call(item)?.toString(),
      );
    }
    return matched;
  }

  Iterable<Source> _jsonEpisodes(PipelineStep step, _PipelineRun ctx) sync* {
    final flat = step.params.containsKey('episodesPath');
    final rows = jsonPath(
      ctx.json,
      step.str(flat ? 'episodesPath' : 'sourcesPath') ?? '',
    );
    if (rows is! List || rows.isEmpty) return;
    final episodesKey = step.str('episodesKey') ?? 'episodes';
    final episodeWhere = step.params['episodeWhere'];
    final lineNameKey = step.str('sourceNameKey') ?? 'name';
    final nameKey = step.str('episodeNameKey') ?? step.str('nameKey') ?? 'name';
    final renderId = _compileTemplate(
      step.str('episodeIdTemplate') ?? step.str('detailUrlTemplate') ?? '{id}',
    );
    final nameTemplate = step.str('episodeNameTemplate');
    final renderName = nameTemplate == null
        ? null
        : _compileTemplate(nameTemplate);
    final reverse = step.flag('reverse');

    for (var line = 0; line < (flat ? 1 : rows.length); line++) {
      final group = !flat && rows[line] is Map ? rows[line] as Map : null;
      final items = flat ? rows : group?[episodesKey];
      if (items is! List) continue;
      final lineId = group?['id']?.toString();
      final lineIndex = line.toString();
      final episodes = <Episode>[];
      for (var i = 0; i < items.length; i++) {
        final item = items[reverse ? items.length - 1 - i : i];
        if (item is! Map && item is! String && item is! num) continue;
        final fields = item is Map ? item : null;
        if (episodeWhere is Map &&
            !episodeWhere.entries.every(
              (field) =>
                  fields != null &&
                  fields.containsKey(field.key) &&
                  fields[field.key].toString() == field.value.toString(),
            )) {
          continue;
        }
        final rowId = fields == null ? item : fields['id'];
        final id = renderId(
          (key) => switch (key) {
            'source_id' => lineId,
            'source_index' => lineIndex,
            'index' => '${i + 1}',
            'id' when fields == null => rowId.toString(),
            _ when fields != null && fields.containsKey(key) =>
              fields[key]?.toString(),
            _ => ctx.resolve(key),
          },
        );
        final trimmed = id.trim();
        if (trimmed.isEmpty ||
            trimmed.startsWith('%') &&
                _decodeComponent(trimmed)?.trim().isEmpty == true) {
          continue;
        }
        var name =
            (nameKey == 'id' ? rowId : fields?[nameKey])?.toString().trim() ??
            '';
        if (name.isEmpty) {
          name =
              renderName?.call(
                (key) => switch (key) {
                  'index' => '${i + 1}',
                  'index0' => '$i',
                  'id' => rowId?.toString(),
                  _ => ctx.resolve(key),
                },
              ) ??
              'Episode ${i + 1}';
        }
        episodes.add(Episode(id, i, name));
      }
      if (episodes.isNotEmpty) {
        final name =
            (flat
                    ? ctx.render(step.str('sourceName') ?? '')
                    : group?[lineNameKey]?.toString() ?? '')
                .trim();
        yield Source(episodes, name.isEmpty ? null : name);
      }
    }
  }

  /// `maccmsApiEpisodes`：解析 MacCMS provide API 的播放线路。
  /// `vod_play_url` 以 `$$$` 分线路、`#` 分剧集、`$` 分标题与地址。
  Iterable<Source> _maccmsApiEpisodes(
    PipelineStep step,
    _PipelineRun ctx,
  ) sync* {
    var item = jsonPath(ctx.json, step.str('listPath') ?? 'list');
    if (item is List) {
      final index = step.intValue('index') ?? 0;
      if (index < 0 || index >= item.length) return;
      item = item[index];
    }
    if (item is! Map) return;

    final urls = item[step.str('urlKey') ?? 'vod_play_url']?.toString() ?? '';
    if (urls.isEmpty) return;
    final names =
        item[step.str('fromKey') ?? 'vod_play_from']?.toString() ?? '';
    final sourceNames = _fields(names, r'$$$').iterator;

    final directOnly = step.flag('directOnly');
    final preferHls = step.flag('preferHls');
    final others = preferHls ? <Source>[] : null;
    final pageUrl = ctx.resolutionBase;
    for (final (sourceIndex, group) in _fields(urls, r'$$$').indexed) {
      final name = sourceNames.moveNext() ? sourceNames.current.trim() : '';
      final episodes = <Episode>[];
      var isHls = false;
      for (final rawEntry in _fields(group, '#')) {
        final separator = rawEntry.indexOf(r'$');
        if (separator < 0) continue;
        final rawId = rawEntry
            .substring(separator + 1)
            .trim()
            .replaceAll(r'\/', '/');
        if (rawId.isEmpty) continue;
        final isDirect = _httpSchemePattern.hasMatch(rawId);
        if (directOnly && !isDirect) continue;
        final episodeId = isDirect
            ? VideoUrlExtractor.normalizeResolvedUrl(rawId, pageUrl)
            : rawId;
        if (preferHls && !isHls) {
          isHls = VideoUrlExtractor.isHlsUrl(episodeId);
        }
        final title = rawEntry.substring(0, separator).trim();
        episodes.add(
          Episode(
            episodeId,
            episodes.length,
            title.isEmpty ? 'Episode ${episodes.length + 1}' : title,
          ),
        );
      }
      if (episodes.isEmpty) continue;
      final source = Source(
        episodes,
        name.isEmpty ? '线路${sourceIndex + 1}' : name,
      );
      if (others != null && !isHls) {
        others.add(source);
      } else {
        yield source;
      }
    }
    if (others != null) yield* others;
  }

  static Iterable<String> _fields(String text, String separator) sync* {
    var start = 0;
    for (
      var end = text.indexOf(separator);
      end >= 0;
      end = text.indexOf(separator, start)
    ) {
      yield text.substring(start, end);
      start = end + separator.length;
    }
    yield text.substring(start);
  }

  static String? _decodeComponent(String text, {bool form = false}) {
    try {
      return form ? Uri.decodeQueryComponent(text) : Uri.decodeComponent(text);
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  /// `setMediaHeaders`：从当前 JSON 值中提取播放器请求头并设置到 ctx。
  /// `jsonPath`：headers 对象在 JSON 中的点路径（如 `data.headers`）。
  /// `headers`：可选的静态头，会与动态头合并（动态头优先）。
  /// `remove`：要从媒体请求头里去掉的字段（如第三方 CDN 不接受站点 Referer）；
  /// 记为空白值，由适配器合并规则头后统一剔除。
  void _opSetMediaHeaders(PipelineStep step, _PipelineRun ctx) {
    final staticHeaders = _renderMap(step.params['headers'], ctx);
    Map<String, String>? updated = staticHeaders.isEmpty ? null : staticHeaders;
    final path = step.str('jsonPath') ?? '';
    if (path.isNotEmpty) {
      final headers = jsonPath(ctx.json, path);
      if (headers is Map) {
        updated ??= Map<String, String>.of(ctx.media.headers);
        for (final entry in headers.entries) {
          updated[entry.key.toString()] = entry.value?.toString() ?? '';
        }
      }
    }
    final removed = step.strList('remove');
    if (removed.isNotEmpty) {
      updated ??= Map<String, String>.of(ctx.media.headers);
      for (final name in removed) {
        final key = name.trim();
        if (key.isNotEmpty) updated[key] = '';
      }
    }
    ctx.media = (
      headers: updated ?? ctx.media.headers,
      cookieNames: step.params.containsKey('cookieNames')
          ? step.strList('cookieNames')
          : ctx.media.cookieNames,
      cookiePrefixes: step.params.containsKey('cookiePrefixes')
          ? step.strList('cookiePrefixes')
          : ctx.media.cookiePrefixes,
    );
  }

  /// `playerAaaa`：提取 MacCMS `player_aaaa` 变量 JSON 中的 url 键。
  /// 按 MacCMS 约定处理 `encrypt` 字段：0=原样，1=URL 编码，2=Base64+URL 编码。
  void _opPlayerAaaa(PipelineStep step, _PipelineRun ctx) {
    final html = ctx.currentString;
    final variable = RegExp.escape(step.str('var') ?? 'player_aaaa');
    final key = step.str('key') ?? 'url';
    final match = _cachedRegExp(
      variable + r'\s*=\s*(\{.*?\})\s*[;<]',
      dotAll: true,
    ).firstMatch(html);
    final obj = match == null ? null : _tryJsonObject(match.group(1));
    final url = obj?[key]?.toString() ?? '';
    ctx.value = _decodeMacCmsUrl(url, obj?['encrypt']).replaceAll(r'\/', '/');
  }

  /// `playerDecrypt`：解密一类 MacCMS 播放器页面的动态 meta-id AES URL。
  ///
  /// 页面把随机字符写入 viewport meta id，并用 charset meta id 的字符顺序
  /// 描述重排方式。重排后的 secret 与规则提供的 `salt` 拼接取 MD5；前 16
  /// 字符作为 IV、后 16 字符作为 key，以 AES-CBC/PKCS7 解密 `config.url`。
  /// Mgnacg 使用这一协议，站点差异由规则提供的 salt 表达。
  void _opPlayerDecrypt(PipelineStep step, _PipelineRun ctx) {
    final html = ctx.currentString;
    final salt = ctx.render(step.str('salt') ?? '');
    if (html.isEmpty || salt.isEmpty) {
      ctx.value = '';
      return;
    }

    try {
      final idPrefix = step.str('idPrefix') ?? 'now_';
      final viewportSelector = step.str('viewportSelector');
      final charsetSelector = step.str('charsetSelector');
      var viewportId = '';
      var charsetId = '';
      if (viewportSelector == null && charsetSelector == null) {
        viewportId = _viewportMetaPattern.firstMatch(html)?.group(1) ?? '';
        charsetId = _charsetMetaPattern.firstMatch(html)?.group(1) ?? '';
      }
      if (viewportSelector != null ||
          charsetSelector != null ||
          viewportId.isEmpty ||
          charsetId.isEmpty) {
        final document = ctx.htmlParser.documentFor(html);
        viewportId =
            document
                .querySelector(viewportSelector ?? 'meta[name="viewport"]')
                ?.attributes['id'] ??
            '';
        charsetId =
            document
                .querySelector(charsetSelector ?? 'meta[charset]')
                ?.attributes['id'] ??
            '';
      }
      if (idPrefix.isNotEmpty) {
        if (viewportId.startsWith(idPrefix)) {
          viewportId = viewportId.substring(idPrefix.length);
        }
        if (charsetId.startsWith(idPrefix)) {
          charsetId = charsetId.substring(idPrefix.length);
        }
      }

      final configVar = RegExp.escape(step.str('configVar') ?? 'config');
      final urlKey = RegExp.escape(step.str('urlKey') ?? 'url');
      final encryptedPattern =
          '''(?:var|let|const)?\\s*$configVar\\s*=\\s*\\{[\\s\\S]*?["']$urlKey["']\\s*:\\s*["']([^"']+)["']''';
      final encrypted =
          _cachedRegExp(
            encryptedPattern,
            ignoreCase: true,
          ).firstMatch(html)?.group(1)?.replaceAll(r'\/', '/').trim() ??
          '';

      final length = viewportId.length < charsetId.length
          ? viewportId.length
          : charsetId.length;
      if (length == 0 || encrypted.isEmpty) {
        ctx.value = '';
        return;
      }

      final order = List<int>.generate(length, (index) => index);
      order.sort(
        (a, b) => charsetId.codeUnitAt(a).compareTo(charsetId.codeUnitAt(b)),
      );
      final secret = StringBuffer();
      for (final index in order) {
        secret.write(viewportId[index]);
      }
      final hash = md5.convert(utf8.encode('$secret$salt')).toString();

      var cipherText = encrypted;
      if (cipherText.contains('%')) {
        try {
          cipherText = Uri.decodeComponent(cipherText);
        } catch (_) {}
      }
      final encrypter = enc.Encrypter(
        enc.AES(
          enc.Key.fromUtf8(hash.substring(16)),
          mode: enc.AESMode.cbc,
          padding: 'PKCS7',
        ),
      );
      ctx.value = encrypter
          .decrypt64(cipherText, iv: enc.IV.fromUtf8(hash.substring(0, 16)))
          .replaceAll(r'\/', '/')
          .trim();
    } catch (e) {
      Log.w('Pipeline', 'playerDecrypt 错误: $e');
      ctx.value = '';
    }
  }

  static String _decodeMacCmsUrl(String url, dynamic encrypt) {
    if (url.isEmpty) return url;
    try {
      if (encrypt == 1 || encrypt == '1') {
        return Uri.decodeComponent(url);
      }
      if (encrypt == 2 || encrypt == '2') {
        final decoded = utf8.decode(base64.decode(base64.normalize(url)));
        return decoded.contains('%') ? Uri.decodeComponent(decoded) : decoded;
      }
    } catch (_) {}
    return url;
  }

  /// `sniff`：WebView 渲染或嗅探直链。
  Future<void> _opSniff(PipelineStep step, _PipelineRun ctx) async {
    if (!ctx.host.allowWebview) {
      ctx.value = '';
      return;
    }
    final link = ctx.render(step.str('url'));
    final url = VideoUrlExtractor.toAbsolute(link, ctx.baseFor(link));
    if (url.isEmpty) {
      ctx.value = '';
      return;
    }
    final htmlGoal = step.str('goal') == 'html';
    final timeout = Duration(
      milliseconds: (step.intValue('timeoutMs') ?? (htmlGoal ? 30000 : 60000))
          .clamp(1000, 120000),
    );
    if (htmlGoal) {
      final readyPatternText = ctx.render(step.str('readyRegex') ?? '');
      RegExp? readyPattern;
      if (readyPatternText.isNotEmpty) {
        try {
          readyPattern = _cachedRegExp(
            readyPatternText,
            ignoreCase: step.flag('readyIgnoreCase'),
            dotAll: true,
          );
        } catch (e) {
          Log.w('Pipeline', 'sniff readyRegex 错误: $e');
        }
      }
      final readyContains = step
          .strList('readyContains')
          .map((value) => ctx.render(value).toLowerCase())
          .where((value) => value.isNotEmpty)
          .toList(growable: false);
      final rejectContains = step
          .strList('rejectContains')
          .map((value) => ctx.render(value).toLowerCase())
          .where((value) => value.isNotEmpty)
          .toList(growable: false);
      final hasReadyCondition =
          readyPattern != null || readyContains.isNotEmpty;
      final hasReadiness = hasReadyCondition || rejectContains.isNotEmpty;
      bool isReady(String html) {
        final lower = readyContains.isEmpty && rejectContains.isEmpty
            ? null
            : html.toLowerCase();
        if (lower != null && rejectContains.any(lower.contains)) return false;
        if (!hasReadyCondition) return true;
        return (readyPattern?.hasMatch(html) ?? false) ||
            (lower != null && readyContains.any(lower.contains));
      }

      final settleMs = (step.intValue('settleMs') ?? 0).clamp(0, 30000);
      ctx.value = await ctx.host.renderWithWebview(
        url,
        isReady: hasReadiness ? isReady : null,
        timeout: timeout,
        settleDelay: Duration(milliseconds: settleMs),
      );
      ctx.loadedUrl = url;
    } else {
      ctx.value = await ctx.host.sniffWithWebview(
        url,
        timeout: timeout,
        stopWhenVisible: step.str('stopWhenVisible'),
      );
    }
  }

  /// `hhPlayer`：iframe URL 带加密地址，页面带时间戳与映射过的 base64 key，
  /// 三者以表单提交到 API 换取直链。
  Future<void> _opHhPlayer(PipelineStep step, _PipelineRun ctx) async {
    final iframeUrl = ctx.currentString;
    if (iframeUrl.isEmpty) {
      ctx.value = '';
      return;
    }

    final iframeHtml = await ctx.host.fetch(
      VideoUrlExtractor.toAbsolute(iframeUrl, ctx.baseFor(iframeUrl)),
      priority: ctx.priority,
    );
    SourceOperation.check();

    String capture(String name) {
      final pattern = step.str('${name}Pattern') ?? '';
      if (pattern.isEmpty || iframeHtml.isEmpty) return '';
      try {
        final match = _cachedRegExp(
          pattern,
          ignoreCase: !step.flag('caseSensitive'),
          dotAll: step.flag('dotAll'),
        ).firstMatch(iframeHtml);
        final group = step.intValue('${name}Group') ?? 1;
        return match == null || group > match.groupCount
            ? ''
            : match.group(group)?.trim() ?? '';
      } on FormatException catch (e) {
        Log.w('Pipeline', 'hhPlayer pattern 错误: $e');
        return '';
      }
    }

    final encryptedUrl = _rawQueryParameter(
      iframeUrl,
      step.str('urlQueryParam') ?? 'url',
    );
    final timestamp = capture('timestamp');
    final encodedKey = capture('encodedKey');
    final key = encodedKey.isEmpty
        ? ''
        : decodeMappedBase64(encodedKey, {
            if (step.params['charMap'] case final Map map)
              for (final entry in map.entries)
                entry.key.toString(): entry.value.toString(),
          });
    if (encryptedUrl.isEmpty || timestamp.isEmpty || key.isEmpty) {
      ctx.value = '';
      return;
    }

    final headers = _renderMap(step.params['headers'], ctx);
    final response = _asJson(
      await ctx.host.fetch(
        VideoUrlExtractor.toAbsolute(step.str('apiUrl') ?? '', ctx.baseUrl),
        method: 'POST',
        contentType: step.str('contentType') ?? 'form',
        body: <String, String>{
          step.str('urlField') ?? 'url': encryptedUrl,
          step.str('timestampField') ?? 't': timestamp,
          step.str('keyField') ?? 'key': key,
          if (step.params['fixedBody'] case final Map fixed)
            for (final entry in fixed.entries)
              entry.key.toString(): entry.value.toString(),
        },
        headers: headers.isEmpty ? null : headers,
        priority: ctx.priority,
      ),
    );
    final code = jsonPath(response, step.str('codePath') ?? 'code');
    ctx.value =
        response != null &&
            '${code ?? ''}' == (step.str('successCode') ?? '200')
        ? jsonPath(response, step.str('urlPath') ?? 'url')?.toString().trim() ??
              ''
        : '';
  }

  String _encodeLittleEndianBaseN(int value, String alphabet) {
    if (alphabet.length < 2 || value < 0) return value.toString();
    if (value == 0) return alphabet[0];
    final base = alphabet.length;
    final buffer = StringBuffer();
    var remaining = value;
    while (remaining > 0) {
      buffer.write(alphabet[remaining % base]);
      remaining ~/= base;
    }
    return buffer.toString();
  }

  bool _needsMacCmsVerification(String html) {
    return html.isNotEmpty && _macCmsChallengePattern.hasMatch(html);
  }

  bool _supportsMacCmsSmartVerify(String html) {
    return html.contains('/index.php/ajax/smart_verify') ||
        _smartVerifyButtonPattern.hasMatch(html);
  }

  bool _supportsMacCmsVerifyCheck(String html) {
    return _verifyCheckUrlPattern.hasMatch(html) &&
        _verifyCheckKeyPattern.hasMatch(html);
  }

  bool _isMacCmsVerifySuccess(String data) {
    try {
      final json = jsonDecode(data);
      if (json is Map) {
        final code = json['code'];
        return code == 1 || code == 1000 || code == 200;
      }
    } catch (_) {}
    return false;
  }

  Map<String, String> _renderMap(Object? raw, _PipelineRun ctx) {
    if (raw is! Map) return const <String, String>{};
    return <String, String>{
      for (final entry in raw.entries)
        entry.key.toString(): ctx.render(entry.value.toString()),
    };
  }

  /// 渲染字符串模板：把 `{name}` 替换为 [resolve] 的返回值（`null` 视为空串），
  /// 并做 URL 编码（除非用 `{name:raw}`）。
  static String renderTemplate(
    String template,
    String? Function(String) resolve,
  ) => template.contains('{') ? _compileTemplate(template)(resolve) : template;

  // Resolve only the fields per row. Literal spans are shared by the whole list.
  static String Function(_Lookup) _compileTemplate(String template) {
    var end = 0;
    final fields = <(String, String, bool)>[];
    for (final m in _templatePattern.allMatches(template)) {
      fields.add((template.substring(end, m.start), m[1]!, m[2] != null));
      end = m.end;
    }
    if (fields.isEmpty) return (_) => template;
    final tail = template.substring(end);
    if (fields.length == 1) {
      final (prefix, key, raw) = fields.single;
      return (lookup) {
        final value = lookup(key) ?? '';
        final field = raw ? value : Uri.encodeComponent(value);
        return prefix.isEmpty && tail.isEmpty ? field : '$prefix$field$tail';
      };
    }
    return (lookup) {
      final text = StringBuffer();
      for (final (prefix, key, raw) in fields) {
        final value = lookup(key) ?? '';
        text
          ..write(prefix)
          ..write(raw ? value : Uri.encodeComponent(value));
      }
      return (text..write(tail)).toString();
    };
  }

  bool _isNonEmpty(Object? value) {
    if (value == null) return false;
    if (value is String) return value.trim().isNotEmpty;
    if (value is List) return value.isNotEmpty;
    if (value is Map) return value.isNotEmpty;
    return true;
  }

  static final RegExp _indexedSegment = RegExp(r'^(.*?)\[(\d+)\]$');

  /// Walks a dot path (with optional `[n]` list indexes) through decoded JSON.
  /// `|` separates alternative paths, tried in order.
  static Object? jsonPath(Object? value, String path) =>
      _compilePath(path)(value);

  static Object? Function(Object?) _compilePath(String path) {
    if (path.isEmpty) return (value) => value;
    if (path.contains('|')) {
      final readers = [
        for (final part in path.split('|')) _compilePath(part.trim()),
      ];
      return (value) {
        for (final read in readers) {
          final result = read(value);
          if (result != null && result != '') return result;
        }
        return null;
      };
    }
    if (!path.contains('.') && !path.endsWith(']')) {
      return (value) => value is Map ? value[path] : null;
    }
    final keys = <Object>[];
    for (final segment in path.split('.')) {
      if (segment.isEmpty) continue;
      final indexed = segment.endsWith(']')
          ? _indexedSegment.firstMatch(segment)
          : null;
      final key = indexed == null ? segment : indexed.group(1)!;
      if (key.isNotEmpty) keys.add(key);
      if (indexed != null) keys.add(int.tryParse(indexed.group(2)!) ?? -1);
    }
    return (value) {
      for (final key in keys) {
        value = switch (key) {
          String() when value is Map => value[key],
          int() when value is List && key >= 0 && key < value.length =>
            value[key],
          _ => null,
        };
        if (value == null) break;
      }
      return value;
    };
  }

  /// Decodes base64, then replaces tokens by the longest match in [charMap].
  static String decodeMappedBase64(
    String encoded,
    Map<String, String> charMap,
  ) {
    final input = encoded.trim();
    if (input.isEmpty || charMap.isEmpty) return '';
    final String decoded;
    try {
      decoded = utf8.decode(base64.decode(base64.normalize(input)));
    } on FormatException {
      return '';
    }

    final root = _TokenNode();
    for (final entry in charMap.entries) {
      if (entry.key.isEmpty) continue;
      var node = root;
      for (final unit in entry.key.codeUnits) {
        node = (node.children ??= {}).putIfAbsent(unit, _TokenNode.new);
      }
      node.value = entry.value;
    }
    final output = StringBuffer();
    var offset = 0;
    while (offset < decoded.length) {
      var node = root;
      String? replacement;
      var end = offset + 1;
      for (var cursor = offset; cursor < decoded.length; cursor++) {
        final child = node.children?[decoded.codeUnitAt(cursor)];
        if (child == null) break;
        node = child;
        if (node.value != null) {
          replacement = node.value;
          end = cursor + 1;
        }
      }
      if (replacement == null) {
        output.writeCharCode(decoded.codeUnitAt(offset));
      } else {
        output.write(replacement);
      }
      offset = end;
    }
    return output.toString();
  }

  /// A query value exactly as it appears in [url], without percent-decoding.
  static String _rawQueryParameter(String url, String name) {
    final normalized = url.replaceAll('&amp;', '&');
    final start = normalized.indexOf('?');
    if (start < 0 || name.isEmpty) return '';
    final fragment = normalized.indexOf('#', start);
    final query = normalized.substring(
      start + 1,
      fragment < 0 ? null : fragment,
    );
    for (final pair in _fields(query, '&')) {
      final eq = pair.indexOf('=');
      final rawName = eq < 0 ? pair : pair.substring(0, eq);
      String decodedName;
      try {
        decodedName = Uri.decodeQueryComponent(rawName);
      } catch (_) {
        decodedName = rawName;
      }
      if (decodedName == name) return eq < 0 ? '' : pair.substring(eq + 1);
    }
    return '';
  }

  static dynamic _asJson(Object? value) {
    if (value is String) {
      try {
        return jsonDecode(value);
      } on FormatException {
        return null;
      }
    }
    return value;
  }

  Map<String, dynamic>? _tryJsonObject(String? text) {
    final decoded = _asJson(text);
    return decoded is Map<String, dynamic> ? decoded : null;
  }
}
