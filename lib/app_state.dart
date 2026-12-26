import 'package:baka/core/content_filter.dart';
import 'package:baka/instance.dart';
import 'package:baka/theme.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 应用级共享状态：主界面壳和主题。
class AppState {
  AppState([SharedPreferences? preferences])
    : _sp = preferences ?? Instances.sp {
    contentFilter.load(_sp);
  }

  static const themeModeLabels = <String>['跟随系统', '浅色模式', '深色模式'];
  static const minFontScale = 0.8;
  static const maxFontScale = 1.4;
  static const _themeModeKey = 'theme_mode';
  static const _dynamicColorKey = 'dynamic_color';
  static const _reduceVisualEffectsKey = 'reduce_visual_effects';
  static const _hideBottomNavKey = 'hide_bottom_nav_on_scroll';
  static const _showInnerWorldButtonKey = 'show_inner_world_button';

  final SharedPreferences _sp;

  final currentPageIndex = ValueNotifier<int>(0);
  final isBottomNavVisible = ValueNotifier<bool>(true);
  late final isHideBottomNavOnScroll = ValueNotifier<bool>(
    _sp.getBool(_hideBottomNavKey) ?? true,
  );

  late final _themeMode = ValueNotifier<int>(
    (_sp.getInt(_themeModeKey) ?? ThemeMode.light.index).clamp(
      0,
      ThemeMode.values.length - 1,
    ),
  );
  late final _dynamicColor = ValueNotifier<bool>(
    _sp.getBool(_dynamicColorKey) ?? false,
  );
  late final _fontFamily = ValueNotifier<String>(
    AppFonts.normalizeFont(_sp.getString(AppFonts.spKey)),
  );
  late final _fontScale = ValueNotifier<double>(
    (_sp.getDouble(AppFonts.fontScaleKey) ?? 1.0).clamp(
      minFontScale,
      maxFontScale,
    ),
  );
  late final _fontWeightIndex = ValueNotifier<int>(
    (_sp.getInt(AppFonts.fontWeightKey) ??
            FontWeight.values.indexOf(FontWeight.normal))
        .clamp(0, FontWeight.values.length - 1),
  );
  late final _reduceVisualEffects = ValueNotifier<bool>(
    _sp.getBool(_reduceVisualEffectsKey) ?? false,
  );
  late final _showInnerWorldButton = ValueNotifier<bool>(
    _sp.getBool(_showInnerWorldButtonKey) ?? false,
  );

  late final Listenable themeListenable = Listenable.merge([
    _themeMode,
    _dynamicColor,
    _fontFamily,
    _fontWeightIndex,
  ]);
  late final Listenable displayListenable = Listenable.merge([
    _fontScale,
    _reduceVisualEffects,
  ]);
  late final Listenable appearanceListenable = Listenable.merge([
    themeListenable,
    displayListenable,
  ]);

  ValueListenable<int> get themeModeListenable => _themeMode;
  ValueListenable<bool> get dynamicColorListenable => _dynamicColor;
  ValueListenable<String> get fontFamilyListenable => _fontFamily;
  ValueListenable<double> get fontScaleListenable => _fontScale;
  ValueListenable<int> get fontWeightIndexListenable => _fontWeightIndex;
  ValueListenable<bool> get reduceVisualEffectsListenable =>
      _reduceVisualEffects;
  ValueListenable<bool> get showInnerWorldButtonListenable =>
      _showInnerWorldButton;

  String get fontFamily => _fontFamily.value;
  double get fontScale => _fontScale.value;
  int get fontWeightIndex => _fontWeightIndex.value;
  FontWeight get fontWeight => FontWeight.values[fontWeightIndex];
  int get themeMode => _themeMode.value;
  bool get dynamicColor => _dynamicColor.value;
  bool get reduceVisualEffects => _reduceVisualEffects.value;
  bool get showInnerWorldButton => _showInnerWorldButton.value;
  String get themeModeLabel => themeModeLabels[themeMode];
  ThemeMode get currentThemeMode => ThemeMode.values[themeMode];

  void changePage(int index) => currentPageIndex.value = index;

  /// Scrolling content hides the mobile navigation bar unless disabled.
  void showBottomNav(bool visible) {
    if (Instances.isDesktopPlatform) return;
    isBottomNavVisible.value = visible || !isHideBottomNavOnScroll.value;
  }

  void toggleHideBottomNavOnScroll(bool value) {
    if (isHideBottomNavOnScroll.value == value) return;
    isHideBottomNavOnScroll.value = value;
    _sp.setBool(_hideBottomNavKey, value);
    if (!value) isBottomNavVisible.value = true;
  }

  void setThemeMode(int mode) {
    if (mode < 0 ||
        mode >= ThemeMode.values.length ||
        _themeMode.value == mode) {
      return;
    }
    _themeMode.value = mode;
    _sp.setInt(_themeModeKey, mode);
  }

  void setDynamicColor(bool value) {
    if (_dynamicColor.value == value) return;
    _dynamicColor.value = value;
    _sp.setBool(_dynamicColorKey, value);
  }

  void setFontFamily(String fontFamily) {
    fontFamily = AppFonts.normalizeFont(fontFamily);
    if (_fontFamily.value == fontFamily) return;
    _fontFamily.value = fontFamily;
    _sp.setString(AppFonts.spKey, fontFamily);
  }

  void setFontScale(double scale) {
    final next = scale.clamp(minFontScale, maxFontScale);
    if (_fontScale.value == next) return;
    _fontScale.value = next;
    _sp.setDouble(AppFonts.fontScaleKey, next);
  }

  void setFontWeightIndex(int index) {
    final next = index.clamp(0, FontWeight.values.length - 1);
    if (_fontWeightIndex.value == next) return;
    _fontWeightIndex.value = next;
    _sp.setInt(AppFonts.fontWeightKey, next);
  }

  void setReduceVisualEffects(bool value) {
    if (_reduceVisualEffects.value == value) return;
    _reduceVisualEffects.value = value;
    _sp.setBool(_reduceVisualEffectsKey, value);
  }

  void setShowInnerWorldButton(bool value) {
    if (_showInnerWorldButton.value == value) return;
    _showInnerWorldButton.value = value;
    _sp.setBool(_showInnerWorldButtonKey, value);
  }

  void dispose() {
    currentPageIndex.dispose();
    isBottomNavVisible.dispose();
    isHideBottomNavOnScroll.dispose();
    _themeMode.dispose();
    _dynamicColor.dispose();
    _fontFamily.dispose();
    _fontScale.dispose();
    _fontWeightIndex.dispose();
    _reduceVisualEffects.dispose();
    _showInnerWorldButton.dispose();
  }
}
