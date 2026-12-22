import 'dart:convert';

import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:logger/logger.dart';

/// Thrown when the headless page is a protection wall (CF challenge,
/// Turnstile, login-wall) instead of chapter content.
///
/// The message intentionally contains the word "challenge" so the app's
/// error-log exclusions recognise it: a wall is not a bug and must neither
/// be logged as an error nor reported as a config anomaly.
class ReaderChallengeException implements Exception {
  ReaderChallengeException(this.pageUrl);

  final String pageUrl;

  @override
  String toString() =>
      'ReaderChallengeException: reader challenge wall detected at $pageUrl (protection active, retry after bypass)';
}

/// Result of parsing one headless collect run.
class CollectedChapter {
  const CollectedChapter({required this.images, required this.challenge});

  /// Absolute image URLs in document order, deduplicated.
  final List<String> images;

  /// True when the page is a protection wall instead of content.
  final bool challenge;
}

/// Headless evaluate callback (injectable for tests; defaults to the
/// native WebView).
typedef HeadlessEval = Future<String?> Function({
  required String url,
  required String script,
  required int timeoutMs,
});

/// Options for following links between pages of the same chapter.
typedef WebViewReaderPagination = ({
  String next,
  String? last,
  String pagePathSuffix,
  int maxPages,
});

/// Extracts chapter images from JS-rendered pages (e.g. voratoon
/// Next.js Server Action chapters) via a headless WebView.
class WebViewChapterExtractor {
  WebViewChapterExtractor({this._native, Logger? logger, this._headlessEval})
    : _logger = logger ?? Logger();

  final KuronNative? _native;
  final Logger _logger;
  final HeadlessEval? _headlessEval;

  /// Builds the polling collector script. Returns `""` while the page is
  /// still loading, otherwise a JSON string
  /// `{"images":[...],"challenge":bool}`.
  ///
  /// Set [detectChallenge] to `false` when running inside an interactive
  /// WebView so the view stays open until images render instead of closing on
  /// a Turnstile/CF challenge wall.
  static String buildCollectorScript({
    required List<String> selectors,
    required List<String> attributes,
    bool detectChallenge = true,
    WebViewReaderPagination? pagination,
  }) {
    final selJson = jsonEncode(selectors);
    final attrJson = jsonEncode(attributes);
    final challengeExpr = detectChallenge
        ? '''
  var hay = ((document.title || '') + ' ' +
    (document.body ? document.body.innerText.slice(0, 2000) : '')).toLowerCase();
  var challenge = hay.indexOf('just a moment') !== -1 ||
      hay.indexOf('verifying you are human') !== -1 ||
      hay.indexOf('attention required') !== -1 ||
      hay.indexOf('verifikasi keamanan gagal') !== -1 ||
      hay.indexOf('making sure you are not a bot') !== -1 ||
      hay.indexOf('techaro.lol-anubis') !== -1 ||
      hay.indexOf('challenges.cloudflare.com') !== -1 ||
      !!document.querySelector('.cf-turnstile,#challenge-running,#cf-challenge-running,script[src*="techaro.lol-anubis"],script[src*="challenges.cloudflare.com"]');'''
        : '  var challenge = false;';
    final paginationJson = jsonEncode({
      if (pagination != null) ...{
        'next': pagination.next,
        'last': pagination.last,
        'pagePathSuffix': pagination.pagePathSuffix,
        'maxPages': pagination.maxPages,
      },
    });
    final paginationScript = pagination == null
        ? ''
        : '''
  if (!challenge) {
    if (window.__kuronDomNavigating) return '';
    var pagination = $paginationJson;
    var key = 'kuron.reader.pages';
    var state = JSON.parse(sessionStorage.getItem(key)) || {visited: [], images: []};
    var current = new URL(location.href);
    var link = document.querySelector(pagination.next);
    var next = link ? new URL(link.href, current) : null;
    var suffix = new RegExp(pagination.pagePathSuffix);
    var currentPage = Number(suffix.exec(current.pathname)?.[1]);
    var lastLink = pagination.last && document.querySelector(pagination.last);
    var lastPage = lastLink ? Number(suffix.exec(new URL(lastLink.href, current).pathname)?.[1]) : NaN;
    var complete = currentPage + out.length - 1 >= lastPage;
    state.visited.push(current.href);
    state.images = Array.from(new Set(state.images.concat(out)));
    if (!complete && next && next.origin === current.origin &&
        suffix.test(current.pathname) && suffix.test(next.pathname) &&
        current.pathname.replace(suffix, '') === next.pathname.replace(suffix, '') &&
        state.visited.indexOf(next.href) === -1 &&
        state.visited.length < pagination.maxPages) {
      var nextPage = Number(suffix.exec(next.pathname)?.[1]);
      if (nextPage - currentPage > out.length) {
        sessionStorage.removeItem(key);
        return JSON.stringify({images: [], challenge: false});
      }
      sessionStorage.setItem(key, JSON.stringify(state));
      window.__kuronDomNavigating = true;
      location.replace(next.href);
      return '';
    }
    sessionStorage.removeItem(key);
    out = state.images;
  }
''';
    return '''
(() => {
  var sels = $selJson;
  var attrs = $attrJson;
  var out = [];
  var seen = {};
  function push(v) {
    if (!v || v.indexOf('data:') === 0) return;
    try {
      var u = new URL(v, document.baseURI).toString();
      if (!seen[u]) { seen[u] = 1; out.push(u); }
    } catch (e) {}
  }
  var firstUnloaded = null;
  for (var si = 0; si < sels.length; si++) {
    try {
      var nodes = document.querySelectorAll(sels[si]);
      for (var ni = 0; ni < nodes.length; ni++) {
        var el = nodes[ni];
        var found = false;
        for (var ai = 0; ai < attrs.length; ai++) {
          var v = (el.getAttribute(attrs[ai]) || '').trim();
          if (v && v.indexOf('data:') !== 0) { push(v); found = true; break; }
        }
        if (!found) {
          var src = (el.getAttribute('src') || '').trim();
          if (src && src.indexOf('data:') !== 0) { push(src); found = true; }
        }
        if (!found && !firstUnloaded) firstUnloaded = el;
      }
    } catch (e) {}
  }
$challengeExpr
  if (!challenge && firstUnloaded) {
    window.__kuronDomTicks = (window.__kuronDomTicks || 0) + 1;
    if (window.__kuronDomLastCount === out.length) {
      window.__kuronDomStable = (window.__kuronDomStable || 0) + 1;
    } else {
      window.__kuronDomLastCount = out.length;
      window.__kuronDomStable = 0;
    }
    try {
      firstUnloaded.scrollIntoView({block: 'center'});
    } catch (e) {}
    if (window.__kuronDomTicks < 120 && window.__kuronDomStable < 10) return '';
  }
  if (out.length === 0 && !challenge) return '';
$paginationScript
  return JSON.stringify({images: out, challenge: !!challenge});
})()
''';
  }

  /// Parses one collect run. Tolerates the extra JSON quoting that
  /// Android `evaluateJavascript` adds around string results.
  static CollectedChapter parseCollected(String? raw) {
    if (raw == null || raw.isEmpty || raw == 'null') {
      return const CollectedChapter(images: [], challenge: false);
    }
    try {
      final decoded = _looseJsonDecode(raw);
      if (decoded is Map) {
        final images = decoded['images'];
        final challenge = decoded['challenge'] == true;
        if (images is List) {
          return CollectedChapter(
            images: images
                .whereType<String>()
                .where((u) => u.startsWith('http'))
                .toList(),
            challenge: challenge,
          );
        }
      }
    } catch (_) {}
    return const CollectedChapter(images: [], challenge: false);
  }

  static Object? _looseJsonDecode(String raw) {
    try {
      final first = jsonDecode(raw);
      if (first is String) {
        return jsonDecode(first);
      }
      return first;
    } catch (_) {}
    // Android wraps string results in quotes and escapes the content.
    try {
      return jsonDecode(
        raw.replaceAll(r'\"', '"').replaceAll(RegExp(r'^"|"$'), ''),
      );
    } catch (_) {}
    return null;
  }

  /// Loads [pageUrl] headlessly and returns its chapter images.
  ///
  /// Throws [ReaderChallengeException] when the page is a protection
  /// wall (caller turns it into a retry/bypass, never an anomaly).
  /// Returns empty [ChapterData.images] on timeout/empty (drift
  /// candidate — the repository's home/reader detectors decide).
  Future<ChapterData> fetchChapterImages({
    required String pageUrl,
    required List<String> imageSelectors,
    List<String> imageAttributes = const ['src'],
    Duration timeout = const Duration(seconds: 20),
    HeadlessEval? headlessEval,
    Future<bool?> Function({required String url, required String cookies})?
    cookieSync,
    String? cookies,
    WebViewReaderPagination? pagination,
  }) async {
    final eval =
        headlessEval ??
        _headlessEval ??
        ({
          required String url,
          required String script,
          required int timeoutMs,
        }) => (_native ?? KuronNative.instance).headlessGetClearance(
          url: url,
          script: script,
          timeoutMs: timeoutMs,
        );
    if (cookies != null && cookies.isNotEmpty) {
      try {
        final sync =
            cookieSync ??
            ({required String url, required String cookies}) =>
                KuronNative.instance.setCookies(url: url, cookies: cookies);
        await sync(url: pageUrl, cookies: cookies);
      } catch (_) {
        // Best effort: the headless load may still pass with cookies the
        // native store already holds from an earlier bypass.
      }
    }
    final script = buildCollectorScript(
      selectors: imageSelectors,
      attributes: imageAttributes,
      pagination: pagination,
    );
    final raw = await eval(
      url: pageUrl,
      script: script,
      timeoutMs: timeout.inMilliseconds,
    );
    final collected = parseCollected(raw);
    if (collected.challenge) {
      throw ReaderChallengeException(pageUrl);
    }
    if (collected.images.isEmpty) {
      _logger.w('WebViewDomReader: no images collected from $pageUrl');
    }
    return ChapterData(images: collected.images);
  }
}
