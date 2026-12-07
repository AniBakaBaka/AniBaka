import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_windows/webview_windows.dart' as win;

import 'package:baka/instance.dart';
import 'package:baka/source/runtime/request_scheduler.dart';
import 'package:baka/source/runtime/source_operation.dart';

/// Evaluates [script] in the task's page and returns its result as a string.
typedef _Js = Future<String> Function(String script);

/// Serialized background browser for rule rendering and media discovery.
abstract final class WebViewAdapter {
  /// Desktop User-Agent shared by Dio and opt-in WebView rendering.
  static const String desktopUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36';

  // Only wakeups cross the platform channel. Read results from the active page.
  static const _notifyScript = '''
window.__bakaNotify = window.__bakaNotify || (() => {
  const bridge = window.BakaPage || window.chrome?.webview;
  if (bridge) bridge.postMessage('baka-change');
});
''';

  static const String _snifferScript =
      _notifyScript +
      r'''
(() => {
  if (window.__bakaSniffer) return;
  const state = window.__bakaSniffer = {best: '', rank: Infinity, frame: ''};
  const bad = /advertis|\/ads?\/|ad\.m(?:p4|3u8)|poster|thumbnail|loading\.|(?:pre|mid|post)roll|commercial|promo\.|mime=image|image\/|\.(?:jpe?g|png|webp|gif|bmp|svg)(?:[?#]|$)/i;
  function consider(raw, base, media = false) {
    if (!raw || typeof raw !== 'string' || state.rank === 0) return;
    let u;
    try { u = new URL(raw, base); } catch (_) { return; }
    if (!/^https?:$/.test(u.protocol)) return;
    const path = u.pathname;
    let rank;
    if (/\/index\/listres\//i.test(path)) rank = 0;
    else if (bad.test(u.href)) return;
    else if (/\.m3u8$|\/hls\/[^.]*$/i.test(path) ||
        /[?&](?:type=m3u8|mode=playlist)(?:&|$)/i.test(u.search)) rank = 0;
    else if (/\/video\/tos\/|mime_?type=video|mime=video|sign\.byte(?:tos|img)|bytefcdn/i.test(u.href)) rank = 1;
    else if (media || /\.(?:mp4|flv|mkv|avi|mknvideo)$/i.test(path)) rank = 2;
    else if (/\.ts$/i.test(path)) rank = 3;
    else if (/\.aliyuncs\.com|\.myqcloud\.com|cloudflarestorage|objstorage|bilivideo\.com/i.test(u.host)) rank = 4;
    else return;
    if (rank >= state.rank) return;
    state.rank = rank;
    state.best = u.href;
    if (window === top) window.__bakaNotify();
    else top.postMessage({__bakaMedia: state.best}, '*');
  }
  // MacCMS exposes the current episode before its player and remote scripts load.
  // Match playerAaaa's encoding contract; do not scan url_next or other episodes.
  function scanPlayerConfig(w) {
    try {
      var p = w.player_aaaa;
      if (!p || typeof p.url !== 'string') return;
      var u = p.url, mode = String(p.encrypt || 0);
      if (mode === '2') {
        var bytes = w.atob(u.replace(/-/g, '+').replace(/_/g, '/'));
        u = new TextDecoder('utf-8', { fatal: true }).decode(
          Uint8Array.from(bytes, function (c) { return c.charCodeAt(0); }));
      }
      if (mode === '1' || (mode === '2' && u.indexOf('%') !== -1)) {
        u = decodeURIComponent(u);
      } else if (mode !== '0' && mode !== '2') {
        return;
      }
      consider(u, w.document.baseURI);
    } catch (e) {}
  }
  const selector = 'video,video source,iframe,embed,object';
  function watch(w) {
    let doc;
    try { doc = w.document; } catch (_) { return; }
    if (!doc || doc.__bakaMediaObserved) return;
    doc.__bakaMediaObserved = true;
    function node(el) {
      if (el.localName === 'iframe') {
        const src = el.getAttribute('src');
        if (w === window && !state.frame && src && !bad.test(src) &&
            /player|play|parser|jiexi|url=/i.test(el.id + ' ' + el.className + ' ' + src) &&
            /^https?:/.test(el.src) && el.src !== location.href) {
          state.frame = el.src;
          window.__bakaNotify();
        }
        if (el.contentWindow) watch(el.contentWindow);
      } else {
        consider(el.currentSrc || el.src || el.data, doc.baseURI,
          el.localName === 'video' || el.parentElement?.localName === 'video');
      }
    }
    function added(el) {
      if (el.nodeType !== 1) return;
      if (el.matches(selector)) node(el);
      for (const child of el.querySelectorAll(selector)) node(child);
    }
    new w.MutationObserver(records => {
      for (const r of records) {
        if (r.type === 'attributes') { if (r.target.matches(selector)) node(r.target); }
        else for (const el of r.addedNodes) added(el);
      }
    }).observe(doc, {subtree: true, childList: true, attributes: true, attributeFilter: ['src','data']});
    doc.addEventListener('loadstart', e => { if (e.target.localName === 'video') node(e.target); }, true);
    doc.addEventListener('load', e => {
      if (e.target.localName === 'iframe') node(e.target);
      if (e.target.localName === 'script') scanPlayerConfig(w);
    }, true);
    doc.addEventListener('DOMContentLoaded', () => { scanPlayerConfig(w); window.__bakaNotify(); });
    if (w.PerformanceObserver) {
      new w.PerformanceObserver(list => {
        for (const entry of list.getEntries()) consider(entry.name, doc.baseURI);
      }).observe({type: 'resource', buffered: true});
    }
    scanPlayerConfig(w);
    for (const el of doc.querySelectorAll(selector)) node(el);
  }
  if (window === top) window.addEventListener('message', e => {
    if (typeof e.data?.__bakaMedia === 'string') consider(e.data.__bakaMedia, document.baseURI);
  });
  watch(window);
})();
''';

  /// 强制静音后台 WebView 中的媒体元素，防止漏出声音。
  static const String _muteScript = r'''
(function () {
  if (window.__bakaMuted) return;
  window.__bakaMuted = true;
  function silence(m) { m.muted = true; m.volume = 0; }
  try {
    var play = HTMLMediaElement.prototype.play;
    HTMLMediaElement.prototype.play = function () {
      silence(this);
      return play.apply(this, arguments);
    };
  } catch (e) {}
  // Media events do not bubble, but capture listeners see every element.
  ['loadstart', 'play', 'volumechange'].forEach(function (type) {
    document.addEventListener(type, function (e) {
      if (e.target instanceof HTMLMediaElement) silence(e.target);
    }, true);
  });
})();
''';

  static const String _sniffScripts = '$_muteScript\n$_snifferScript';

  /// 导航尚未提交时旧文档仍可执行 JS；复位与 Cookie 播种页都会打上此标记，
  /// 读取结果时跳过这些文档。
  static const String _staleScript = 'window.__bakaWebviewStale=true';
  static const String _notTarget =
      'window.__bakaWebviewStale||location.href==="about:blank"';

  static const _watchHtml =
      '''
$_notifyScript
if (!window.__bakaHtmlObserver) {
  window.__bakaHtmlObserver = new MutationObserver(() => {
    if (window.__bakaHtmlArmed) {
      window.__bakaHtmlArmed = false;
      window.__bakaNotify();
    }
  });
  window.__bakaHtmlObserver.observe(document, {
    childList: true, subtree: true, attributes: true, characterData: true
  });
}
window.__bakaHtmlArmed = true;
''';

  /// MacCMS 智能验证页：点击验证按钮后页面会自行 POST 并 reload。
  static const String _clickVerifyScript =
      '(function(){var b=document.getElementById("smart-verify-btn");'
      'if(b&&!b.disabled&&!b.__bakaClicked){b.__bakaClicked=true;b.click();}'
      'return "";})()';

  static const String _blankPage =
      '<!DOCTYPE html><html><head><meta charset="utf-8" />'
      '<script>window.__bakaWebviewStale=true</script></head>'
      '<body style="margin:0;background:#000;"></body></html>';

  /// JS/CDN challenge 页面只是中间态，会自动 POST / reload。
  static final RegExp _challengePattern = RegExp(
    r'X-GE-UA-Step|DokiDoki CDN|dooki\.cloud|'
    r'<title>\s*(?:安全检查中|Just a moment|身份验证|安全验证)|'
    r'please enable javascript and (?:cookies|refresh)|'
    r'checking your browser before accessing|window\._cf_chl_opt|'
    r'__cf_chl_|cf-browser-verification|ddos-guard|'
    r'smart-verify-btn|smart_verify|altcha-widget|aegis_altcha',
    caseSensitive: false,
  );

  static win.WebviewController? _desktopController;
  static bool _desktopUsesNativeUserAgent = true;
  static WebViewController? _mobileController;
  static bool _mobileSniffing = false;
  static Completer<void>? _changed;

  static void _pageChanged() {
    _changed?.complete();
    _changed = null;
  }

  static final _tasks = WebViewTaskQueue();

  /// 加载播放器页面并嗅探视频直链，未嗅到返回空串。
  static Future<String> sniff(
    String url, {
    required String? userAgent,
    required Duration timeout,
    String? cookieHeader,
    bool followEmbeddedPlayer = false,
    String? stopWhenVisible,
  }) async =>
      await _run(
        url,
        userAgent: userAgent,
        timeout: timeout,
        sniff: true,
        cookieHeader: cookieHeader,
        read: (js) => _readMedia(js, followEmbeddedPlayer, stopWhenVisible),
      ) ??
      '';

  /// 加载页面并返回 (HTML, JS 可见 cookie)；截止前未就绪返回空。
  static Future<(String html, String cookies)> render(
    String url, {
    String? userAgent = desktopUserAgent,
    bool Function(String html)? isReady,
    Duration timeout = const Duration(seconds: 30),
    Duration settleDelay = Duration.zero,
  }) async =>
      await _run(
        url,
        userAgent: userAgent,
        timeout: timeout,
        read: (js) => _readPage(js, isReady, settleDelay),
      ) ??
      ('', '');

  /// `name=value` pairs of a Cookie header or `document.cookie`.
  static Iterable<(String, String)> cookiePairs(String header) sync* {
    for (final part in header.split(';')) {
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final name = part.substring(0, eq).trim();
      if (name.isNotEmpty) yield (name, part.substring(eq + 1).trim());
    }
  }

  /// Loads one page under exclusive ownership until the result or deadline.
  static Future<T?> _run<T>(
    String url, {
    required String? userAgent,
    required Duration timeout,
    required Future<T> Function(_Js js) read,
    bool sniff = false,
    String? cookieHeader,
  }) {
    Future<void> Function()? reset;
    void Function()? discard;
    return _tasks.run(
      timeout: timeout,
      cleanup: () => reset?.call() ?? Future.value(),
      discard: () => discard?.call(),
      action: () async {
        final _Js js;
        if (Platform.isWindows) {
          final controller = await _desktop(nativeUserAgent: userAgent == null);
          SourceOperation.check();
          discard = () {
            if (identical(_desktopController, controller)) {
              _desktopController = null;
            }
            unawaited(controller.dispose());
          };
          Future<String?>? sniffer;
          reset = () async {
            await controller.executeScript(_staleScript);
            if (await sniffer case final id?) {
              await controller.removeScriptToExecuteOnDocumentCreated(id);
            }
            await controller.stop();
            await controller.loadStringContent(_blankPage);
          };
          js = _evaluator(controller.executeScript);
          if (userAgent != null) await controller.setUserAgent(userAgent);
          // Each raw controller call is preceded by a check: work resuming
          // after the deadline must not navigate the reset browser.
          SourceOperation.check();
          if (cookieHeader != null && cookieHeader.isNotEmpty) {
            await _seedDesktop(controller, js, Uri.parse(url), cookieHeader);
            SourceOperation.check();
          }
          if (sniff) {
            await (sniffer = controller.addScriptToExecuteOnDocumentCreated(
              _snifferScript,
            ));
            SourceOperation.check();
          }
          await controller.loadUrl(url);
        } else {
          final controller = _mobileController ??= await _createMobile();
          SourceOperation.check();
          discard = () {
            if (identical(_mobileController, controller)) {
              _mobileController = null;
            }
          };
          reset = () async {
            _mobileSniffing = false;
            await controller.runJavaScript(_staleScript);
            await controller.loadRequest(Uri.parse('about:blank'));
          };
          js = _evaluator(controller.runJavaScriptReturningResult);
          await controller.setUserAgent(
            Instances.isTV && userAgent != null ? desktopUserAgent : userAgent,
          );
          if (cookieHeader != null && cookieHeader.isNotEmpty) {
            final manager = WebViewCookieManager();
            final host = Uri.parse(url).host;
            for (final (name, value) in cookiePairs(cookieHeader)) {
              SourceOperation.check();
              await manager.setCookie(
                WebViewCookie(name: name, value: value, domain: host),
              );
            }
          }
          SourceOperation.check();
          _mobileSniffing = sniff;
          await controller.loadRequest(Uri.parse(url));
        }
        SourceOperation.check();
        return read(js);
      },
    );
  }

  static Future<win.WebviewController> _desktop({
    required bool nativeUserAgent,
  }) async {
    if (_desktopController case final existing?) {
      if (!nativeUserAgent || _desktopUsesNativeUserAgent) {
        _desktopUsesNativeUserAgent = nativeUserAgent;
        return existing;
      }
      // WebView2 retains an overridden UA even when given an empty string.
      _desktopController = null;
      await existing.dispose();
      SourceOperation.check();
    }
    final controller = win.WebviewController();
    try {
      await controller.initialize();
      controller.loadingState.listen((_) => _pageChanged());
      controller.webMessage.listen((message) {
        if (message == 'baka-change') _pageChanged();
      });
      // Every document is muted from creation; the sniffer is added per task.
      await controller.addScriptToExecuteOnDocumentCreated(_muteScript);
      SourceOperation.check();
    } catch (_) {
      unawaited(controller.dispose());
      rethrow;
    }
    _desktopUsesNativeUserAgent = nativeUserAgent;
    return _desktopController = controller;
  }

  /// webview_flutter can only inject after navigation starts, so the sniffer
  /// is re-injected on each page of a sniff task.
  static Future<WebViewController> _createMobile() async {
    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.addJavaScriptChannel(
      'BakaPage',
      onMessageReceived: (message) {
        if (message.message == 'baka-change' &&
            identical(_mobileController, controller)) {
          _pageChanged();
        }
      },
    );
    void inject(String _) {
      _pageChanged();
      if (!_mobileSniffing || !identical(_mobileController, controller)) return;
      unawaited(controller.runJavaScript(_sniffScripts).catchError((_) {}));
    }

    await controller.setNavigationDelegate(
      NavigationDelegate(onPageStarted: inject, onPageFinished: inject),
    );
    SourceOperation.check();
    return controller;
  }

  /// Windows and iOS return the script's value; Android returns the JSON
  /// encoding of strings.
  static _Js _evaluator(Future<Object?> Function(String) evaluate) =>
      (script) async {
        // A timed-out read may resume after the next task starts.
        SourceOperation.check();
        try {
          final value = await evaluate(script);
          return Platform.isAndroid && value is String
              ? '${jsonDecode(value) ?? ''}'
              : '${value ?? ''}';
        } catch (_) {
          return ''; // Scripts fail while the document is being replaced.
        }
      };

  /// Cookies are written from a document on the target host, so the target's
  /// own request carries them. Redirects may land on another host.
  static Future<void> _seedDesktop(
    win.WebviewController controller,
    _Js js,
    Uri target,
    String cookieHeader,
  ) async {
    final cookies = [
      for (final (name, value) in cookiePairs(cookieHeader))
        '$name=$value; path=/',
    ];
    if (cookies.isEmpty) return;
    final seed =
        '(function(){if($_notTarget)return "";'
        'if(location.hostname===${jsonEncode(target.host)})'
        '${jsonEncode(cookies)}.forEach(function(c){document.cookie=c});'
        '$_staleScript;return "1";})()';
    final events = StreamIterator(controller.loadingState);
    try {
      var next = events.moveNext(); // Subscribe before navigating.
      await controller.loadUrl('${target.origin}/');
      while (await SourceOperation.current!.wait(next)) {
        if (events.current == win.LoadingState.navigationCompleted &&
            await js(seed) == '1') {
          return;
        }
        next = events.moveNext();
      }
    } finally {
      await events.cancel();
    }
  }

  static Future<String> _readMedia(
    _Js js,
    bool follow,
    String? stopWhenVisible,
  ) async {
    final selector = stopWhenVisible?.trim() ?? '';
    final checkStop = selector.isEmpty
        ? ''
        : '''
  $_watchHtml
  try {
    for (const el of document.querySelectorAll(${jsonEncode(selector)})) {
      if (el.getClientRects().length && getComputedStyle(el).visibility === 'visible') {
        return '__baka_stopped__';
      }
    }
  } catch (_) {} // Ignore invalid selectors and continue media discovery.
''';
    while (true) {
      final changed = (_changed ??= Completer<void>()).future;
      final url = await js('''
(() => {
  if ($_notTarget) return '';
  if (!window.__bakaSniffer) { $_sniffScripts }
  $checkStop
  const s = window.__bakaSniffer;
  if (s.best) return s.best;
  if ($follow && s.frame && document.readyState !== 'loading') {
    location.assign(s.frame);
    return '__baka_followed__';
  }
  return '';
})()
''');
      if (url == '__baka_stopped__') return '';
      if (url == '__baka_followed__') {
        follow = false;
      } else if (url.isNotEmpty) {
        return url;
      }
      await SourceOperation.current!.wait(changed);
    }
  }

  static Future<(String, String)> _readPage(
    _Js js,
    bool Function(String html)? isReady,
    Duration settleDelay,
  ) async {
    final ready = isReady == null
        ? "document.readyState==='complete'"
        : 'document.documentElement';
    while (true) {
      final changed = (_changed ??= Completer<void>()).future;
      final result = settleDelay > Duration.zero
          ? "'ready'"
          : 'document.documentElement.outerHTML';
      final html = await js('''
(() => {
  if ($_notTarget) return '';
  $_watchHtml
  return ($ready) ? $result : '';
})()
''');
      if (html.isNotEmpty) {
        if (settleDelay > Duration.zero) {
          await SourceOperation.delay(settleDelay);
          settleDelay = Duration.zero;
          continue;
        }
        if (_challengePattern.hasMatch(html)) {
          if (html.contains('smart-verify-btn')) await js(_clickVerifyScript);
        } else if (isReady?.call(html) ?? true) {
          return (html, await js('document.cookie'));
        }
      }
      await SourceOperation.current!.wait(changed);
    }
  }
}

/// Serial ownership of the shared browser. The deadline includes queue time.
/// Finished and cancelled tasks reset the browser within [run]'s
/// `cleanupTimeout`; a failed task or a stuck reset discards it.
/// Returns null when the deadline or the caller cancels the task.
@visibleForTesting
class WebViewTaskQueue {
  Future<void> _tail = Future.value();

  Future<T?> run<T>({
    required Duration timeout,
    required Future<T> Function() action,
    required Future<void> Function() cleanup,
    required void Function() discard,
    Duration cleanupTimeout = const Duration(seconds: 2),
  }) async {
    final deadline = SourceOperation(
      parent: SourceOperation.current,
      timeout: timeout,
    );
    final result = _tail.then<T?>((_) async {
      if (deadline.isCancelled) return null;
      final execution = SourceOperation(parent: deadline);
      var failed = false;
      try {
        return await execution.run(action);
      } on RequestCancelledException {
        return null;
      } catch (_) {
        failed = true;
        rethrow;
      } finally {
        execution
          ..cancel() // Late platform completions cannot start more work.
          ..close();
        if (failed) {
          discard();
        } else {
          final reset = SourceOperation(timeout: cleanupTimeout);
          try {
            await reset.run(cleanup);
          } catch (_) {
            discard();
          } finally {
            reset
              ..cancel()
              ..close();
          }
        }
      }
    });
    _tail = result.then((_) {}, onError: (Object _) {});
    try {
      return await deadline.wait(result);
    } on RequestCancelledException {
      return null;
    } finally {
      deadline.close();
    }
  }
}
