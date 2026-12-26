import 'dart:convert';

import 'package:baka/source/engine/rule_language_spec.dart';
import 'package:quiver/collection.dart' show LruMap;

/// Bound dynamically rendered patterns without flushing unrelated entries.
final _regexCache = LruMap<(String, bool, bool), RegExp>(maximumSize: 64);

RegExp pipelineRegExp(
  String pattern, {
  bool ignoreCase = false,
  bool dotAll = false,
}) {
  final key = (pattern, ignoreCase, dotAll);
  return _regexCache.putIfAbsent(
    key,
    () => RegExp(pattern, caseSensitive: !ignoreCase, dotAll: dotAll),
  );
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
  String? Function(String) lookup, {
  String Function(String) encode = Uri.encodeComponent,
}) {
  if (!template.contains('{')) return template;
  final placeholder = RuleLanguageSpec.templatePlaceholder;
  String render(Match match) {
    final value = lookup(match[1]!) ?? '';
    return match[2] == null ? encode(value) : value;
  }

  // A raw page variable can reuse the exact string and its parsed DOM/JSON.
  final match = placeholder.matchAsPrefix(template);
  if (match != null && match.end == template.length) return render(match);
  return template.replaceAllMapped(placeholder, render);
}

final _decimalIndex = RegExp(r'^\d+$');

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
  // Read trailing [n] indices from the right, preserving literal field names.
  final reversedKeys = <Object>[];
  for (final segment in path.split('.').reversed) {
    var end = segment.length;
    while (end > 0 && segment[end - 1] == ']') {
      final open = segment.lastIndexOf('[', end - 1);
      if (open < 0) break;
      final digits = segment.substring(open + 1, end - 1);
      if (!_decimalIndex.hasMatch(digits)) break;
      reversedKeys.add(int.tryParse(digits) ?? -1);
      end = open;
    }
    if (end > 0) reversedKeys.add(segment.substring(0, end));
  }
  final keys = reversedKeys.reversed;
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
