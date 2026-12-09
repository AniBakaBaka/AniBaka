import 'dart:collection';

import 'package:baka/core/app_logger.dart';
import 'package:baka/core/app_storage.dart';
import 'package:baka/models/custom_source_config.dart';
import 'package:baka/services/source/source_codec.dart';
import 'package:baka/source/source_registry.dart';
import 'package:baka/source/store/bundled_rule_store.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Shared catalog of builtin enable/order state and custom sources.
///
/// Derived views are rebuilt only on mutation, not on every read.
class SourceCatalog extends ChangeNotifier {
  static const String _ruleVersionKeyPrefix = 'rule_hub_version:';
  static const String _disabledKeysKey = 'disabled_builtin_sources';
  static const String _orderKeysKey = 'ordered_builtin_sources';
  static const String _customSourcesKey = 'custom_sources';
  static const String _builtinOverridesKey = 'builtin_source_overrides';

  SourceCatalog(this.preferences) {
    _disabledKeys = preferences.getStringList(_disabledKeysKey)?.toSet() ?? {};
    final usedKeys = <String>{};
    final ordered = <AdapterDescriptor>[];
    for (final key
        in preferences.getStringList(_orderKeysKey) ?? const <String>[]) {
      final source = AdapterRegistry.descriptorFor(key);
      if (source != null && usedKeys.add(key)) ordered.add(source);
    }
    for (final source in AdapterRegistry.builtinSources) {
      if (usedKeys.add(source.key)) ordered.add(source);
    }
    _allSources = List<AdapterDescriptor>.unmodifiable(ordered);
    _customSourcesView = UnmodifiableListView<CustomSourceConfig>(
      _customSources,
    );
    _rebuildBuiltinViews();
  }

  final SharedPreferences preferences;

  static String installedVersionKey(String sourceId) =>
      '$_ruleVersionKeyPrefix$sourceId';

  /// The revision of the rule actually used by the adapter.
  int installedVersionFor(String sourceId) {
    if (AdapterRegistry.isBuiltinSource(sourceId)) {
      return builtinOverrideById(sourceId) == null
          ? BundledRuleStore.versionFor(sourceId)
          : preferences.getInt(installedVersionKey(sourceId)) ?? 0;
    }
    return customSourceById(sourceId) == null
        ? 0
        : preferences.getInt(installedVersionKey(sourceId)) ?? 0;
  }

  late Set<String> _disabledKeys;
  late List<AdapterDescriptor> _allSources;
  late List<AdapterDescriptor> _enabledBuiltin;

  final List<CustomSourceConfig> _customSources = <CustomSourceConfig>[];
  final Map<String, CustomSourceConfig> _builtinOverrides =
      <String, CustomSourceConfig>{};
  final Map<String, CustomSourceConfig> _bundledConfigCache =
      <String, CustomSourceConfig>{};
  late final List<CustomSourceConfig> _customSourcesView;
  final Map<String, int> _customIndexById = <String, int>{};
  List<CustomSourceConfig> _enabledCustom = const [];
  Future<void>? _initialization;

  List<AdapterDescriptor> get builtinSources => _allSources;
  List<AdapterDescriptor> get enabledBuiltinSources => _enabledBuiltin;
  Iterable<({String key, String label})> get searchSources sync* {
    for (final source in enabledBuiltinSources) {
      yield (key: source.key, label: source.displayName);
    }
    for (final source in enabledCustomSources) {
      yield (
        key: AdapterRegistry.customSourceKey(source.id),
        label: source.name,
      );
    }
  }

  bool isBuiltinEnabled(String key) => !_disabledKeys.contains(key);

  Future<void> setSourceEnabled(String id, bool enabled) async {
    if (AdapterRegistry.isBuiltinSource(id)) {
      if (enabled == isBuiltinEnabled(id)) return;
      await _writeBuiltinEnabled(id, enabled);
      notifyListeners();
    } else {
      final index = _customIndexById[id];
      if (index == null || _customSources[index].enabled == enabled) return;
      _customSources[index] = _customSources[index].copyWith(enabled: enabled);
      await _commit();
    }
  }

  Future<bool> _writeBuiltinEnabled(String id, bool enabled) {
    if (enabled) {
      _disabledKeys.remove(id);
    } else {
      _disabledKeys.add(id);
    }
    _rebuildBuiltinViews();
    return preferences.setStringList(_disabledKeysKey, _disabledKeys.toList());
  }

  Future<void> reorderBuiltinSource(int oldIndex, int newIndex) async {
    final next = _allSources.toList();
    if (!_move(next, oldIndex, newIndex)) return;
    _allSources = List<AdapterDescriptor>.unmodifiable(next);
    _rebuildBuiltinViews();
    await preferences.setStringList(
      _orderKeysKey,
      next.map((item) => item.key).toList(growable: false),
    );
    notifyListeners();
  }

  void _rebuildBuiltinViews() {
    _enabledBuiltin = _disabledKeys.isEmpty
        ? _allSources
        : List.unmodifiable(_allSources.where((s) => isBuiltinEnabled(s.key)));
  }

  Future<void> init() => _initialization ??= _loadSources().catchError((
    Object error,
    StackTrace stack,
  ) {
    _initialization = null;
    Error.throwWithStackTrace(error, stack);
  });

  Future<void> _loadSources() async {
    await BundledRuleStore.load();
    await AppStorage.open(AppStorage.customSourcesBoxName);
    var storageChanged = false;
    final staleVersionKeys = <String>[];

    void loadBuiltinOverride(CustomSourceConfig source) {
      if (_bundledRuleReplacesOverride(source)) {
        storageChanged = true;
        staleVersionKeys.add(installedVersionKey(source.id));
        return;
      }
      final current = _builtinOverrides[source.id];
      if (current == null || source.updatedAt.isAfter(current.updatedAt)) {
        _builtinOverrides[source.id] = source;
      }
    }

    final storedOverrides = AppStorage.customSourcesBox.get(
      _builtinOverridesKey,
    );
    if (storedOverrides is List) {
      for (final json in storedOverrides.whereType<Map>()) {
        final source = CustomSourceConfig.fromJson(
          Map<String, dynamic>.from(json),
        );
        if (AdapterRegistry.isBuiltinSource(source.id)) {
          loadBuiltinOverride(source);
        }
      }
    }

    final storedSources = AppStorage.customSourcesBox.get(_customSourcesKey);
    if (storedSources is List) {
      for (final json in storedSources.whereType<Map>()) {
        final source = CustomSourceConfig.fromJson(
          Map<String, dynamic>.from(json),
        );
        if (AdapterRegistry.isBuiltinSource(source.id)) {
          loadBuiltinOverride(source);
          storageChanged = true;
        } else {
          _customSources.add(source);
        }
      }
    }

    if (staleVersionKeys.isNotEmpty) {
      await Future.wait(staleVersionKeys.toSet().map(preferences.remove));
    }
    if (storageChanged) {
      await _commit(overrides: true);
      return;
    }
    _rebuildCustomIndex();
  }

  bool _bundledRuleReplacesOverride(CustomSourceConfig source) {
    final revision = preferences.getInt(installedVersionKey(source.id));
    // Keep unversioned local edits and rules newer than the bundled snapshot.
    return revision != null &&
        BundledRuleStore.versionFor(source.id) > revision;
  }

  Future<void> _commit({
    bool custom = true,
    bool overrides = false,
    Iterable<Future<void>> writes = const [],
  }) async {
    if (custom) _rebuildCustomIndex();
    await Future.wait<void>([
      ...writes,
      if (custom || overrides)
        AppStorage.customSourcesBox.putAll({
          if (custom)
            _customSourcesKey: [for (final s in _customSources) s.toJson()],
          if (overrides)
            _builtinOverridesKey: [
              for (final s in _builtinOverrides.values) s.toJson(),
            ],
        }),
    ]);
    notifyListeners();
  }

  void _rebuildCustomIndex() {
    _customIndexById.clear();
    final enabled = <CustomSourceConfig>[];
    for (var i = 0; i < _customSources.length; i++) {
      final source = _customSources[i];
      _customIndexById[source.id] = i;
      if (source.enabled) enabled.add(source);
    }
    _enabledCustom = UnmodifiableListView(enabled);
  }

  List<CustomSourceConfig> get customSources => _customSourcesView;

  List<CustomSourceConfig> get enabledCustomSources => _enabledCustom;

  CustomSourceConfig? customSourceById(String id) {
    final index = _customIndexById[id];
    return index == null ? null : _customSources[index];
  }

  CustomSourceConfig? sourceForKey(String key) =>
      AdapterRegistry.isCustomSource(key)
      ? customSourceById(
          key.substring(AdapterRegistry.customSourcePrefix.length),
        )
      : builtinSourceById(key);

  CustomSourceConfig? builtinOverrideById(String key) {
    final override = _builtinOverrides[key];
    if (override == null || _bundledRuleReplacesOverride(override)) {
      return null;
    }
    return override;
  }

  /// 内置源的只读配置视图。
  /// （override 命中优先于查表，更新/重置只写 _builtinOverrides）。
  CustomSourceConfig? builtinSourceById(String key) {
    final override = builtinOverrideById(key);
    if (override != null) return override;

    final cached = _bundledConfigCache[key];
    if (cached != null) return cached;

    final rule = BundledRuleStore.ruleFor(key);
    if (rule == null) return null;
    return _bundledConfigCache[key] = CustomSourceConfig.fromRule(rule);
  }

  Future<bool> saveSource(
    CustomSourceConfig source, {
    required bool replace,
    int? revision,
  }) async {
    final id = source.id;
    final builtin = AdapterRegistry.isBuiltinSource(id);
    final index = _customIndexById[id];
    if (replace != (builtin || index != null)) return false;
    source.validate();
    final existing = builtin ? builtinSourceById(id) : customSourceById(id);
    final enabled = builtin ? isBuiltinEnabled(id) : existing?.enabled;
    final next = source.copyWith(
      enabled: revision == null ? source.enabled : enabled,
      createdAt: existing?.createdAt,
      updatedAt: DateTime.now(),
    );
    if (builtin) {
      _builtinOverrides[id] = next;
    } else if (index == null) {
      _customSources.add(next);
    } else {
      _customSources[index] = next;
    }
    final key = installedVersionKey(id);
    await _commit(
      custom: !builtin,
      overrides: builtin,
      writes: [
        if (builtin && next.enabled != enabled)
          _writeBuiltinEnabled(id, next.enabled),
        if (revision != preferences.getInt(key))
          revision == null
              ? preferences.remove(key)
              : preferences.setInt(key, revision),
      ],
    );
    return true;
  }

  Future<bool> resetBuiltinSource(String key) async {
    if (_builtinOverrides.remove(key) == null) return false;
    await _commit(
      custom: false,
      overrides: true,
      writes: [preferences.remove(installedVersionKey(key))],
    );
    return true;
  }

  Future<bool> deleteCustomSource(String id) async {
    final index = _customIndexById[id];
    if (index == null) return false;
    _customSources.removeAt(index);
    await _commit(writes: [preferences.remove(installedVersionKey(id))]);
    return true;
  }

  Future<bool> reorderCustomSource(int oldIndex, int newIndex) async {
    if (!_move(_customSources, oldIndex, newIndex)) return false;
    await _commit();
    return true;
  }

  Future<void> enableAllSources() async {
    final builtin = _disabledKeys.isNotEmpty;
    if (builtin) {
      _disabledKeys.clear();
      _rebuildBuiltinViews();
    }
    var custom = false;
    for (var i = 0; i < _customSources.length; i++) {
      final source = _customSources[i];
      if (source.enabled) continue;
      _customSources[i] = source.copyWith(enabled: true);
      custom = true;
    }
    if (builtin || custom) {
      await _commit(
        custom: custom,
        writes: [
          if (builtin) preferences.setStringList(_disabledKeysKey, const []),
        ],
      );
    }
  }

  Future<int> importCustomSource(String input) async {
    try {
      final decoded = SourceCodec.decode(input.trim());
      final items = switch (decoded) {
        Map() => <Map>[decoded],
        List() => decoded.whereType<Map>(),
        _ => const <Map>[],
      };
      final now = DateTime.now();
      final revisions = <String>{};
      var custom = false;
      var overrides = false;
      var count = 0;
      for (final item in items) {
        try {
          final source = CustomSourceConfig.fromJson(
            item.cast<String, dynamic>(),
          );
          source.validate();
          if (AdapterRegistry.isBuiltinSource(source.id)) {
            _builtinOverrides[source.id] = source.copyWith(updatedAt: now);
            overrides = true;
          } else {
            final index = _customIndexById[source.id];
            if (index == null) {
              _customIndexById[source.id] = _customSources.length;
              _customSources.add(source);
            } else {
              _customSources[index] = source.copyWith(updatedAt: now);
            }
            custom = true;
          }
          final key = installedVersionKey(source.id);
          if (preferences.containsKey(key)) revisions.add(key);
          count++;
        } catch (e) {
          Log.w('SourceCatalog', '跳过无效规则: $e');
        }
      }
      if (count > 0) {
        await _commit(
          custom: custom,
          overrides: overrides,
          writes: revisions.map(preferences.remove),
        );
      }
      return count;
    } catch (e) {
      Log.w('SourceCatalog', '导入失败: $e');
      return 0;
    }
  }

  Future<void> clearCustomSources() async {
    if (_customSources.isEmpty) return;
    final writes = [
      for (final source in _customSources)
        preferences.remove(installedVersionKey(source.id)),
    ];
    _customSources.clear();
    await _commit(writes: writes);
  }

  static bool _move<T>(List<T> items, int from, int to) {
    if (from == to ||
        from < 0 ||
        from >= items.length ||
        to < 0 ||
        to >= items.length) {
      return false;
    }
    items.insert(to, items.removeAt(from));
    return true;
  }
}
