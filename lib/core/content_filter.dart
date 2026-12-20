import 'dart:convert';

import 'package:baka/instance.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

final contentFilter = ContentFilter();
final contentVisibility = ContentVisibility();

/// Hides NSFW items from display lists only; cached data and pagination keep
/// the full results.
class ContentFilter extends ValueNotifier<bool> {
  ContentFilter() : super(false);

  static const _key = 'hide_nsfw';

  void load([SharedPreferences? preferences]) =>
      value = (preferences ?? Instances.sp).getBool(_key) ?? false;

  Future<void> setEnabled(bool enabled) {
    value = enabled;
    return Instances.sp.setBool(_key, enabled);
  }

  static bool isNsfw(Map item) =>
      item['nsfw'] == true || (item['bgmDetailData'] as Map?)?['nsfw'] == true;

  List<T> visibleItems<T extends Map>(List<T> items) {
    if (!value) return items;
    final hidden = items.indexWhere(isNsfw);
    if (hidden < 0) return items;
    return [
      ...items.take(hidden),
      for (var i = hidden + 1; i < items.length; i++)
        if (!isNsfw(items[i])) items[i],
    ];
  }
}

/// Keeps the display list indexable while filtering only newly appended pages.
class FilteredPages<T> extends ChangeNotifier
    implements ValueListenable<List<T>> {
  FilteredPages(this.isHidden) {
    contentFilter.addListener(_onFilterChanged);
  }

  final bool Function(T) isHidden;
  List<T> _items = [];
  List<T>? _visible;

  int get length => _items.length;

  @override
  List<T> get value => contentFilter.value
      ? _visible ??= _items.where((item) => !isHidden(item)).toList()
      : _items;

  void addPage(Iterable<T> page, {bool reset = false}) {
    if (reset) {
      _items = List.of(page);
      _visible = null;
    } else {
      final start = _items.length;
      _items.addAll(page);
      _visible?.addAll(
        _items.getRange(start, _items.length).where((item) => !isHidden(item)),
      );
    }
    notifyListeners();
  }

  void _onFilterChanged() {
    _visible = null;
    notifyListeners();
  }

  @override
  void dispose() {
    contentFilter.removeListener(_onFilterChanged);
    super.dispose();
  }
}

/// Dismissals of announcements and pinned comments. A dismissal applies to one
/// content revision, across pages and restarts.
class ContentVisibility extends ChangeNotifier {
  static String _key(String id) => 'dismissed_content_$id';

  static String _fingerprint(String content) =>
      sha256.convert(utf8.encode(content)).toString();

  bool isDismissed(String id, String content) {
    final saved = Instances.sp.getString(_key(id));
    return saved != null && saved == _fingerprint(content);
  }

  Future<void> dismiss(String id, String content) async {
    await Instances.sp.setString(_key(id), _fingerprint(content));
    notifyListeners();
  }
}
