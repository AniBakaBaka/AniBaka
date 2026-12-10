import 'dart:convert';

import 'package:baka/core/app_logger.dart';
import 'package:baka/source/engine/pipeline_run.dart';
import 'package:baka/source/engine/pipeline_values.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:baka/source/runtime/source_operation.dart';
import 'package:baka/source/video_url_extractor.dart';
import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:http_parser/http_parser.dart' show CaseInsensitiveMap;

import 'pipeline_catalog_steps.dart' as catalog;
import 'pipeline_transform_steps.dart' as transforms;

final RegExp _macCmsChallengePattern = RegExp(
  r'身份验证|安全验证|点击访问|smart_verify|请输入验证码|verify_check|/verify/index\.html|雷池 WAF|altcha-widget|aegis_altcha',
  caseSensitive: false,
);
final RegExp _smartVerifyButtonPattern = RegExp(
  r'''\bid\s*=\s*["']smart-verify-btn["']''',
  caseSensitive: false,
);
final RegExp _verifyCheckUrlPattern = RegExp(
  r'''["']([^"']*verify_check[^"']*)["']''',
  caseSensitive: false,
);
final RegExp _verifyCheckKeyPattern = RegExp(
  r'new\s+Uint8Array\s*\(\s*\[([^\]]+)\]\s*\)',
  caseSensitive: false,
);
final RegExp _ecPlayerConfigPattern = RegExp(
  r'''(?:let|var)\s+ConFig\s*=\s*(\{[\s\S]*?\})\s*,\s*box\s*=''',
  caseSensitive: false,
);

final RegExp _trailingSlashesPattern = RegExp(r'/+$');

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
Future<bool> macCmsSuggest(PipelineStep step, PipelineRun ctx) async {
  final base = ctx.baseUrl;
  final mid = step.str('mid') ?? '1';
  final limit = step.str('limit') ?? '20';
  final keyword = ctx.resolve('keyword') ?? '';

  final headers = <String, String>{
    'X-Requested-With': 'XMLHttpRequest',
    ...ctx.renderMap(step.params['headers']),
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

    if (ctx.addSeries(
      catalog.jsonSeries(
        decodePipelineJson(candidate),
        step,
        ctx,
        suggest: true,
      ),
    )) {
      return true;
    }
  }
  return false;
}

void ecPlayer(PipelineStep step, PipelineRun ctx) {
  final config = _tryJsonObject(
    _ecPlayerConfigPattern.firstMatch(ctx.currentString)?.group(1),
  );
  if (config == null) {
    ctx.value = '';
    return;
  }

  final encryptedUrl = config['url']?.toString().replaceAll(r'\/', '/') ?? '';
  final uid = readJsonPath(config, 'config.uid')?.toString().trim() ?? '';
  if (encryptedUrl.isEmpty || uid.isEmpty) {
    ctx.value = '';
    return;
  }

  try {
    final key = renderRuleTemplate(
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

Future<void> macCmsVerify(PipelineStep step, PipelineRun ctx) async {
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
Future<String?> _macCmsSmartVerify(String pageUrl, PipelineRun ctx) async {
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
  PipelineRun ctx,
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
  PipelineRun ctx,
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

/// `setMediaHeaders`：从当前 JSON 值中提取播放器请求头并设置到 ctx。
/// `jsonPath`：headers 对象在 JSON 中的点路径（如 `data.headers`）。
/// `headers`：可选的静态头，会与动态头合并（动态头优先）。
/// `remove`：要从媒体请求头里去掉的字段（如第三方 CDN 不接受站点 Referer）；
/// 空值标记会在适配器生成媒体请求头时剔除。
void setMediaHeaders(PipelineStep step, PipelineRun ctx) {
  final staticHeaders = ctx.renderMap(step.params['headers']);
  final headers = CaseInsensitiveMap<String>.from(
    staticHeaders.isEmpty ? ctx.media.headers : staticHeaders,
  );
  final path = step.str('jsonPath');
  final dynamicHeaders = path == null ? null : readJsonPath(ctx.json, path);
  if (dynamicHeaders is Map) {
    for (final entry in dynamicHeaders.entries) {
      headers[entry.key.toString()] = entry.value?.toString() ?? '';
    }
  }
  for (final name in step.strList('remove').map((name) => name.trim())) {
    if (name.isNotEmpty) headers[name] = '';
  }
  ctx.media = (
    headers: headers,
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
void playerAaaa(PipelineStep step, PipelineRun ctx) {
  final html = ctx.currentString;
  final variable = RegExp.escape(step.str('var') ?? 'player_aaaa');
  final key = step.str('key') ?? 'url';
  final match = pipelineRegExp(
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
void playerDecrypt(PipelineStep step, PipelineRun ctx) {
  final html = ctx.currentString;
  final salt = ctx.render(step.str('salt') ?? '');
  if (html.isEmpty || salt.isEmpty) {
    ctx.value = '';
    return;
  }

  try {
    final idPrefix = step.str('idPrefix') ?? 'now_';
    final document = ctx.document;
    String stripPrefix(String id) =>
        id.startsWith(idPrefix) ? id.substring(idPrefix.length) : id;
    final viewportSelector = step.str('viewportSelector');
    final charsetSelector = step.str('charsetSelector');
    final useDefaults = viewportSelector == null && charsetSelector == null;
    final viewport = useDefaults
        ? document
              .querySelectorAll('meta[name][id]')
              .where(
                (meta) =>
                    meta.attributes['name']?.toLowerCase() == 'viewport' &&
                    meta.id.isNotEmpty,
              )
              .firstOrNull
        : document.querySelector(viewportSelector ?? 'meta[name="viewport"]');
    final charset = useDefaults
        ? document
              .querySelectorAll('meta[charset][id]')
              .where((meta) => meta.id.isNotEmpty)
              .firstOrNull
        : document.querySelector(charsetSelector ?? 'meta[charset]');
    final viewportId = stripPrefix(viewport?.id ?? '');
    final charsetId = stripPrefix(charset?.id ?? '');

    final configVar = RegExp.escape(step.str('configVar') ?? 'config');
    final urlKey = RegExp.escape(step.str('urlKey') ?? 'url');
    final encryptedPattern =
        '''(?:var|let|const)?\\s*$configVar\\s*=\\s*\\{[\\s\\S]*?["']$urlKey["']\\s*:\\s*["']([^"']+)["']''';
    final encrypted =
        pipelineRegExp(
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
    final secret = order.map((index) => viewportId[index]).join();
    final hash = md5.convert(utf8.encode('$secret$salt')).toString();
    final cipherText = encrypted.contains('%')
        ? decodeUrlComponent(encrypted) ?? encrypted
        : encrypted;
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

String _decodeMacCmsUrl(String url, dynamic encrypt) {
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
Future<void> sniff(PipelineStep step, PipelineRun ctx) async {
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
        readyPattern = pipelineRegExp(
          readyPatternText,
          ignoreCase: step.flag('readyIgnoreCase'),
          dotAll: true,
        );
      } catch (e) {
        Log.w('Pipeline', 'sniff readyRegex 错误: $e');
      }
    }
    List<String> markers(String key) => step
        .strList(key)
        .map((value) => ctx.render(value).toLowerCase())
        .where((value) => value.isNotEmpty)
        .toList();
    final ready = markers('readyContains');
    final reject = markers('rejectContains');
    final hasReadiness =
        readyPattern != null || ready.isNotEmpty || reject.isNotEmpty;
    bool isReady(String html) {
      if (ready.isEmpty && reject.isEmpty) return readyPattern!.hasMatch(html);
      final lower = html.toLowerCase();
      if (reject.any(lower.contains)) return false;
      if (readyPattern == null && ready.isEmpty) return true;
      return (readyPattern?.hasMatch(html) ?? false) ||
          ready.any(lower.contains);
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
Future<void> hhPlayer(PipelineStep step, PipelineRun ctx) async {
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
      final match = pipelineRegExp(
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
      : transforms.decodeMappedBase64(encodedKey, {
          if (step.params['charMap'] case final Map map)
            for (final entry in map.entries)
              entry.key.toString(): entry.value.toString(),
        });
  if (encryptedUrl.isEmpty || timestamp.isEmpty || key.isEmpty) {
    ctx.value = '';
    return;
  }

  final headers = ctx.renderMap(step.params['headers']);
  final response = decodePipelineJson(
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
  final code = readJsonPath(response, step.str('codePath') ?? 'code');
  ctx.value =
      response != null && '${code ?? ''}' == (step.str('successCode') ?? '200')
      ? readJsonPath(
              response,
              step.str('urlPath') ?? 'url',
            )?.toString().trim() ??
            ''
      : '';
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

/// A query value exactly as it appears in [url], without percent-decoding.
String _rawQueryParameter(String url, String name) {
  final normalized = url.replaceAll('&amp;', '&');
  final start = normalized.indexOf('?');
  if (start < 0 || name.isEmpty) return '';
  final fragment = normalized.indexOf('#', start);
  final query = normalized.substring(start + 1, fragment < 0 ? null : fragment);
  for (final pair in query.split('&')) {
    final eq = pair.indexOf('=');
    final rawName = eq < 0 ? pair : pair.substring(0, eq);
    final decodedName = decodeUrlComponent(rawName, form: true) ?? rawName;
    if (decodedName == name) return eq < 0 ? '' : pair.substring(eq + 1);
  }
  return '';
}

Map<String, dynamic>? _tryJsonObject(String? text) {
  final decoded = decodePipelineJson(text);
  return decoded is Map<String, dynamic> ? decoded : null;
}
