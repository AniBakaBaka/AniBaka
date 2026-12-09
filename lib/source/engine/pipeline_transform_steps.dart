import 'dart:convert';
import 'dart:typed_data';

import 'package:baka/core/app_logger.dart';
import 'package:baka/source/engine/pipeline_run.dart';
import 'package:baka/source/engine/pipeline_values.dart';
import 'package:baka/source/models/source_rule.dart';
import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;

final RegExp _nonHexPattern = RegExp(r'[^0-9a-fA-F]');

void readQuery(PipelineStep step, PipelineRun ctx) {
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
    ctx.vars[varName] = value;
  }
  ctx.value = value;
}

/// These three operations treat malformed rule input as an empty result.
Object? transform(PipelineStep step, PipelineRun ctx) {
  try {
    if (step.op == 'crypto') return _crypto(step, ctx);
    final pattern = ctx.render(step.str('pattern') ?? '');
    if (pattern.isEmpty) return '';
    if (step.op == 'regex') {
      final regex = pipelineRegExp(
        pattern,
        ignoreCase: step.flag('ignoreCase'),
      );
      final group = step.intValue('group') ?? 1;
      String capture(Match match) =>
          group <= match.groupCount ? match[group] ?? '' : '';
      final matches = regex.allMatches(ctx.currentString).map(capture);
      return step.flag('all')
          ? matches.where((value) => value.isNotEmpty).toList()
          : matches.firstOrNull ?? '';
    }
    final Pattern matcher = step.flag('regex')
        ? pipelineRegExp(
            pattern,
            ignoreCase: step.flag('ignoreCase'),
            dotAll: step.flag('dotAll'),
          )
        : pattern;
    final replacement = ctx.render(step.str('replacement') ?? '');
    final input = ctx.render(step.str('input'));
    return step.flag('first')
        ? input.replaceFirst(matcher, replacement)
        : input.replaceAll(matcher, replacement);
  } catch (e) {
    Log.w('Pipeline', '${step.op} 错误: $e');
    return '';
  }
}

void pick(PipelineStep step, PipelineRun ctx) {
  final index = int.tryParse(ctx.render(step.str('index') ?? '0').trim());
  final value = ctx.value;
  if (index == null || index < 0 || value is! List || index >= value.length) {
    ctx.value = '';
    return;
  }
  final item = value[index];
  ctx.value = item is List || item is Map ? item : item?.toString() ?? '';
}

const _digests = {'md5': md5, 'sha1': sha1, 'sha256': sha256};

Object? _crypto(PipelineStep step, PipelineRun ctx) {
  final algorithm = step.str('algo')?.toLowerCase();
  final encrypt = step.str('mode')?.toLowerCase() == 'encrypt';
  final input = ctx.render(step.str('input'));
  final digest = _digests[algorithm];
  if (digest != null) return digest.convert(utf8.encode(input)).toString();
  switch (algorithm) {
    case 'base64':
      // Rules may pass a URL which a previous step already decoded.
      return encrypt
          ? base64.encode(utf8.encode(input))
          : _decodeBase64Text(input) ?? input;
    case 'aes-cbc':
    case 'aes-gcm':
      return _aes(
        step,
        ctx,
        input,
        algorithm == 'aes-gcm' ? enc.AESMode.gcm : enc.AESMode.cbc,
        encrypt,
      );
    default:
      Log.w('Pipeline', '未知 crypto algo: ${algorithm ?? ''}');
      return ctx.value;
  }
}

String? _decodeBase64Text(String input) {
  try {
    return utf8.decode(base64.decode(base64.normalize(input.trim())));
  } on FormatException {
    return null;
  }
}

/// 按编码把字符串转成字节。
Uint8List _decodeBytes(String value, String encoding) {
  switch (encoding) {
    case 'base64':
      return base64.decode(base64.normalize(value.trim()));
    case 'hex':
      final hex = value.trim().replaceAll(_nonHexPattern, '');
      // Legacy rules ignore a trailing half-byte.
      return enc.Encrypted.fromBase16(
        hex.length.isOdd ? hex.substring(0, hex.length - 1) : hex,
      ).bytes;
    default:
      return utf8.encode(value);
  }
}

String _aes(
  PipelineStep step,
  PipelineRun ctx,
  String input,
  enc.AESMode aesMode,
  bool encrypt,
) {
  Uint8List bytesFor(String field) => _decodeBytes(
    ctx.render(step.str(field) ?? ''),
    (step.str('${field}Encoding') ?? 'utf8').toLowerCase(),
  );
  final key = enc.Key(bytesFor('key'));

  Uint8List? cipherBytes = encrypt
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
    ivObj = enc.IV(bytesFor('iv'));
  }
  final ivVar = step.str('ivVar');
  if (ivVar != null && ivVar.isNotEmpty) {
    ctx.vars[ivVar] = ivObj.base64;
  }

  // GCM 不使用块填充；CBC 用 PKCS7。
  final encrypter = enc.Encrypter(
    enc.AES(
      key,
      mode: aesMode,
      padding: aesMode == enc.AESMode.gcm ? null : 'PKCS7',
    ),
  );

  if (encrypt) {
    final encrypted = encrypter.encrypt(input, iv: ivObj);
    return (step.str('outputEncoding') ?? 'base64').toLowerCase() == 'hex'
        ? encrypted.base16
        : encrypted.base64;
  }
  return encrypter.decrypt(enc.Encrypted(cipherBytes!), iv: ivObj).trim();
}

/// Little-endian integer encoding with a rule-defined alphabet and affixes.
String baseN(PipelineStep step, PipelineRun ctx) {
  final alphabet = step.str('alphabet') ?? '';
  final prefix = step.str('prefix') ?? '';
  final suffix = step.str('suffix') ?? '';
  final input = ctx.render(step.str('input')).trim();
  if (alphabet.length < 2 || input.isEmpty) return input;
  if (step.str('mode')?.toLowerCase() != 'decode') {
    final number = int.tryParse(input);
    if (number == null || number < 0) return input;
    return '$prefix${encodeLittleEndianBaseN(number, alphabet)}$suffix';
  }
  var code = input.startsWith(prefix) ? input.substring(prefix.length) : input;
  if (code.endsWith(suffix)) {
    code = code.substring(0, code.length - suffix.length);
  }
  var value = 0, place = 1;
  for (var i = 0; i < code.length; i++) {
    final digit = alphabet.indexOf(code[i]);
    if (digit < 0) return input;
    value += digit * place;
    place *= alphabet.length;
  }
  return value.toString();
}

/// Decodes base64, then replaces tokens by the longest match in [charMap].
String decodeMappedBase64(String encoded, Map<String, String> charMap) {
  if (charMap.isEmpty) return '';
  final text = _decodeBase64Text(encoded);
  if (text == null || text.isEmpty) return '';
  final tokens =
      charMap.keys.where((key) => key.isNotEmpty && text.contains(key)).toList()
        ..sort((a, b) => b.length.compareTo(a.length));
  if (tokens.isEmpty) return text;
  final pattern = RegExp(tokens.map(RegExp.escape).join('|'));
  return text.replaceAllMapped(pattern, (match) => charMap[match[0]]!);
}
