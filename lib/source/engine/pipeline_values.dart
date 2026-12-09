import 'dart:convert';

import 'package:baka/source/engine/rule_language_spec.dart';

typedef PipelineLookup = String? Function(String);

/// Bound dynamically rendered patterns without flushing unrelated entries.
const _regexCacheLimit = 64;
final Map<(String, bool, bool), RegExp> _regexCache = {};

RegExp pipelineRegExp(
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

String? decodeUrlComponent(String text, {bool form = false}) {
  try {
    return form ? Uri.decodeQueryComponent(text) : Uri.decodeComponent(text);
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}

String encodeLittleEndianBaseN(int value, String alphabet) {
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

String renderRuleTemplate(
  String template,
  PipelineLookup lookup, {
  String Function(String) encode = Uri.encodeComponent,
}) {
  if (!template.contains('{')) return template;
  return template.replaceAllMapped(RuleLanguageSpec.templatePlaceholder, (
    match,
  ) {
    final value = lookup(match[1]!) ?? '';
    return match[2] == null ? encode(value) : value;
  });
}

final RegExp _indexedSegment = RegExp(r'^(.*?)\[(\d+)\]$');

/// Walks a dot path (with optional `[n]` list indexes) through decoded JSON.
/// `|` separates alternative paths, tried in order.
Object? readJsonPath(Object? value, String path) =>
    compileJsonPath(path)(value);

Object? Function(Object?) compileJsonPath(String path) {
  if (path.isEmpty) return (value) => value;
  if (path.contains('|')) {
    final readers = [
      for (final part in path.split('|')) compileJsonPath(part.trim()),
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

Object? decodePipelineJson(Object? value) {
  if (value is String) {
    try {
      return jsonDecode(value);
    } on FormatException {
      return null;
    }
  }
  return value;
}
