import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show loadFontFromList;

import 'package:baka/app/page_routes.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:path_provider/path_provider.dart';

class ThemeColors {
  static const primary = Color.fromRGBO(0, 119, 182, 1);
  static const error = Color(0xFFF03738);
}

class AppFonts {
  static const String systemFont = 'system';
  static const String defaultFont = 'Noto Serif SC';
  static const String spKey = 'app_font_family';

  // Direct references let the compiler omit the rest of the font catalog.
  static const _fonts =
      <String, (String, TextStyle Function({TextStyle? textStyle}))>{
        'Noto Sans SC': ('思源黑体', GoogleFonts.notoSansSc),
        'M PLUS Rounded 1c': ('M PLUS 圆体', GoogleFonts.mPlusRounded1c),
        'Zen Maru Gothic': ('禅丸圆体', GoogleFonts.zenMaruGothic),
        'Sawarabi Gothic': ('早蕨黑体', GoogleFonts.sawarabiGothic),
        'Noto Serif SC': ('思源宋体', GoogleFonts.notoSerifSc),
        'Sawarabi Mincho': ('早蕨明朝体', GoogleFonts.sawarabiMincho),
        'ZCOOL KuaiLe': ('站酷快乐体', GoogleFonts.zcoolKuaiLe),
        'ZCOOL XiaoWei': ('站酷小薇体', GoogleFonts.zcoolXiaoWei),
        'ZCOOL QingKe HuangYou': ('站酷庆科黄油体', GoogleFonts.zcoolQingKeHuangYou),
      };

  static String? _importedFont;

  static Map<String, String> get fontOptions => {
    systemFont: '系统默认',
    for (final entry in _fonts.entries) entry.key: entry.value.$1,
    ?_importedFont: '自定义字体',
  };

  static const String fontScaleKey = 'app_font_scale';
  static const String fontWeightKey = 'app_font_weight';
  static const List<String> weightLabels = [
    '极细 W100',
    '特细 W200',
    '细体 W300',
    '常规 W400',
    '中等 W500',
    '半粗 W600',
    '粗体 W700',
    '特粗 W800',
    '极粗 W900',
  ];

  static TextStyle apply(String family, TextStyle style) => family == systemFont
      ? style
      : _fonts[family]?.$2(textStyle: style) ??
            style.copyWith(fontFamily: family);

  static String normalizeFont(String? fontName) =>
      fontName != null &&
          (fontName == systemFont ||
              _fonts.containsKey(fontName) ||
              fontName == _importedFont)
      ? fontName
      : defaultFont;

  static Future<File> _importedFontFile() async {
    final directory = await getApplicationSupportDirectory();
    return File.fromUri(directory.uri.resolve('app-font'));
  }

  static Future<void> restoreImportedFont() async {
    final file = await _importedFontFile();
    if (await file.exists()) await _loadFont(file);
  }

  static Future<String> importFont(File source) async =>
      _loadFont(source, destination: await _importedFontFile());

  static Future<String> _loadFont(File source, {File? destination}) async {
    if (await source.length() > 64 * 1024 * 1024) {
      throw const FormatException('字体文件不能超过 64 MB');
    }
    // An imported CJK font can be tens of megabytes. Read and hash it on
    // the same worker so the byte buffer is only transferred back once.
    final (bytes, family) = await Isolate.run(() async {
      final bytes = await source.readAsBytes();
      return (bytes, 'baka-custom-${sha256.convert(bytes)}');
    });
    final data = ByteData.sublistView(bytes);
    const signatures = {0x00010000, 0x4f54544f, 0x74727565};
    if (bytes.length < 12 ||
        !signatures.contains(data.getUint32(0)) ||
        data.getUint16(4) == 0 ||
        12 + 16 * data.getUint16(4) > bytes.length) {
      throw const FormatException('字体文件无效或已损坏');
    }
    if (family != _importedFont) {
      await loadFontFromList(bytes, fontFamily: family);
    }
    if (destination != null) {
      final staged = File('${destination.path}.tmp');
      await staged.writeAsBytes(bytes, flush: true);
      await staged.rename(destination.path);
    }
    return _importedFont = family;
  }
}

const _pageTransitionsTheme = PageTransitionsTheme(
  builders: {
    TargetPlatform.android: ContainerPageTransitionsBuilder(),
    TargetPlatform.iOS: ContainerPageTransitionsBuilder(),
    TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
    TargetPlatform.windows: ZoomPageTransitionsBuilder(),
  },
);

class AppTheme {
  static (String, FontWeight, Brightness, ColorScheme?)? _themeKey;
  static ThemeData? _cachedTheme;

  static ThemeData resolve({
    required String fontFamily,
    required FontWeight fontWeight,
    required Brightness brightness,
    ColorScheme? dynamicColorScheme,
  }) {
    final key = (fontFamily, fontWeight, brightness, dynamicColorScheme);
    if (key == _themeKey) return _cachedTheme!;
    final theme = _withFont(
      _baseTheme(brightness, dynamicColorScheme: dynamicColorScheme),
      fontFamily,
      fontWeight,
    );
    _themeKey = key;
    return _cachedTheme = theme;
  }

  static ThemeData _withFont(
    ThemeData base,
    String fontFamily,
    FontWeight fontWeight,
  ) {
    var textTheme = base.textTheme;
    if (fontWeight != FontWeight.w400 ||
        AppFonts._fonts.containsKey(fontFamily)) {
      TextStyle? apply(TextStyle? style) {
        if (style == null) return null;
        return AppFonts.apply(
          fontFamily,
          fontWeight == FontWeight.w400
              ? style
              : style.copyWith(fontWeight: fontWeight),
        );
      }

      textTheme = TextTheme(
        displayLarge: apply(textTheme.displayLarge),
        displayMedium: apply(textTheme.displayMedium),
        displaySmall: apply(textTheme.displaySmall),
        headlineLarge: apply(textTheme.headlineLarge),
        headlineMedium: apply(textTheme.headlineMedium),
        headlineSmall: apply(textTheme.headlineSmall),
        titleLarge: apply(textTheme.titleLarge),
        titleMedium: apply(textTheme.titleMedium),
        titleSmall: apply(textTheme.titleSmall),
        bodyLarge: apply(textTheme.bodyLarge),
        bodyMedium: apply(textTheme.bodyMedium),
        bodySmall: apply(textTheme.bodySmall),
        labelLarge: apply(textTheme.labelLarge),
        labelMedium: apply(textTheme.labelMedium),
        labelSmall: apply(textTheme.labelSmall),
      );
    } else if (fontFamily != AppFonts.systemFont) {
      textTheme = textTheme.apply(fontFamily: fontFamily);
    }
    return identical(textTheme, base.textTheme)
        ? base
        : base.copyWith(textTheme: textTheme);
  }

  static ThemeData _baseTheme(
    Brightness brightness, {
    ColorScheme? dynamicColorScheme,
  }) {
    final isDark = brightness == Brightness.dark;
    final colorScheme =
        dynamicColorScheme?.copyWith(brightness: brightness) ??
        ColorScheme.fromSeed(
          seedColor: ThemeColors.primary,
          brightness: brightness,
        ).copyWith(
          error: ThemeColors.error,
          surface: isDark ? const Color(0xFF1C1C1E) : Colors.white,
          surfaceContainerHighest: isDark
              ? const Color(0x1AFFFFFF)
              : const Color(0x0D000000),
          onSurface: isDark ? Colors.white : const Color(0xFF191919),
          onSurfaceVariant: isDark
              ? const Color(0xB3FFFFFF)
              : const Color(0x8A000000),
        );
    final usesDynamicColor = dynamicColorScheme != null;

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: usesDynamicColor
          ? colorScheme.surface
          : isDark
          ? Colors.black
          : const Color(0xFFF2F2F7),
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: Colors.transparent,
        systemOverlayStyle: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
          statusBarBrightness: brightness,
        ),
      ),
      iconTheme: IconThemeData(color: colorScheme.onSurface),
      inputDecorationTheme: InputDecorationTheme(
        fillColor: colorScheme.surfaceContainerHighest,
        hintStyle: TextStyle(
          color: usesDynamicColor
              ? colorScheme.onSurfaceVariant.withValues(alpha: 0.6)
              : isDark
              ? const Color(0x61FFFFFF)
              : const Color(0x61000000),
        ),
      ),
      shadowColor: usesDynamicColor
          ? colorScheme.shadow
          : isDark
          ? const Color.fromRGBO(0, 0, 0, 0.6)
          : const Color.fromRGBO(0, 0, 0, 0.3),
      pageTransitionsTheme: _pageTransitionsTheme,
    );
  }
}

extension ThemeX on BuildContext {
  ThemeData get theme => Theme.of(this);
  ColorScheme get colorScheme => theme.colorScheme;
  Color get primaryColor => colorScheme.primary;
  Color get cardColor => theme.cardColor;

  TextStyle withAppFont(TextStyle style) {
    final ambient = DefaultTextStyle.of(this).style;
    return style.copyWith(
      fontFamily: ambient.fontFamily,
      fontFamilyFallback: ambient.fontFamilyFallback,
    );
  }
}
