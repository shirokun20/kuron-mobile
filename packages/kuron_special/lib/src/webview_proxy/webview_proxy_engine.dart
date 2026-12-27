import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:logger/logger.dart';

import '../comix/comix_cipher.dart';
import '../comix/comix_site_key.dart';

part 'webview_proxy_scripts_browse.dart';
part 'webview_proxy_scripts_reader.dart';

// Dart side of the per-request WebView proxy (keiyoushi Comix.kt
// `runInWebView` exact behavior).
//
// One engine instance per origin (comix.to, mangafire) keeps cipher caches
// isolated. The WebView itself is per-request and destroyed by the native
// side when the call completes.

const int webviewTimeoutSeconds = 120;
const int scriptRetryIntervalMs = 100;
const int maxChapterPages = 200;

/// Default DOM selectors for the comix WebView collectors. Mirrors
/// `webviewSelectors` in comix-config.json; used when the config omits
/// them (e.g. older cached configs), so overrides stay optional.
const Map<String, String> defaultChapterSelectors = {
  'item': '.mchap-list .mchap-item',
  'link': 'a.mchap-row__primary',
  'number': '.mchap-row__ch',
  'title': '.mchap-row__title',
  'group': '.mchap-row__group',
  'date': '.mchap-row__time',
  'votes': '.mchap-row__likes',
  'pagerButton': 'nav.npager .npager__num',
  'pagerActive': 'nav.npager .npager__num.is-active',
};

/// Default DOM selectors for the comix reader WebView collector.
const Map<String, String> defaultReaderSelectors = {
  'pageContainer': '.rpage-page',
  'pageImage': 'img.rpage-page__img',
  'pageAttr': 'data-page',
};

/// Safely injects one selector into generated JS: config override when
/// present, otherwise the default. `jsonEncode` keeps injection safe.
String _selectorJson(
  Map<String, String>? selectors,
  String key,
  String fallback,
) => jsonEncode(selectors?[key] ?? fallback);

/// Thrown by [WebViewProxyEngine.runInWebView] when the site answers with a
/// WAF/bot challenge (`CAPTCHA_REQUIRED:<challengePath>` from the capture
/// script) instead of content. Callers surface a user-visible verification
/// action; never attempt to bypass the challenge automatically.
class WebViewChallengeException implements Exception {
  const WebViewChallengeException(
    this.challengePath, {
    this.pageUrl,
    this.userAgent,
  });

  /// Challenge path as reported by the site (`/@waf/challenge`, relative
  /// or absolute). Resolve against the site origin before opening.
  final String challengePath;

  /// Page that triggered the challenge, if known.
  final String? pageUrl;

  /// Request User-Agent that triggered the challenge. WAF cookies can be
  /// User-Agent bound, so interactive verification must reuse it.
  final String? userAgent;

  @override
  String toString() =>
      'WebViewChallengeException($challengePath, pageUrl: $pageUrl)';
}

const List<String> comixAllowedHosts = [
  'comix.to',
  '.comix.to',
  'comix.li',
  '.comix.li',
  'comix.st',
  '.comix.st',
  'comix.ws',
  '.comix.ws',
  'challenges.cloudflare.com',
];

const List<String> mangafireAllowedHosts = [
  'mangafire.to',
  '.mangafire.to',
  // React SPA shell + route chunks are served from the mfcdn static host.
  // Without these the SPA never boots and no API traffic is captured.
  's.mfcdn.nl',
  '.s.mfcdn.nl',
  'challenges.cloudflare.com',
];

final _random = Random.secure();
const _bridgeAlphabet = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';

String _randomBridgeName() {
  final len = 10 + _random.nextInt(11);
  return List.generate(
    len,
    (_) => _bridgeAlphabet[_random.nextInt(_bridgeAlphabet.length)],
  ).join();
}

const mangaFireRenderedDetailJs = r'''
(() => {
    const hero = document.querySelector('main .hero, .hero');
    const title = hero?.querySelector('h1.hero__title')?.textContent?.trim();
    const id = location.pathname.split('/')[2]?.split('-')[0];
    if (title && id) {
        window.__mfDetailTicks = (window.__mfDetailTicks || 0) + 1;
        const hasChaptersDom = Boolean(document.querySelector('.chapters__list, .section-tabs__item'));
        if (!hasChaptersDom && window.__mfDetailTicks < 16) return;

        const langBtn = document.querySelector('button[aria-label^="Language:"]');
        const existingOpts = document.querySelectorAll('[role="listbox"] [role="option"]');
        if (langBtn && !existingOpts.length && !window.__mfDetailLangOpened && window.__mfDetailTicks < 18) {
            window.__mfDetailLangOpened = true;
            langBtn.click();
            return;
        }

        const cover = hero.querySelector('img.hero__img')?.getAttribute('src');
        const synopsis = document.querySelector('.synopsis__text')?.innerHTML;
        const authors = Array.from(hero.querySelectorAll('a[href*="authors_in"]'),
            link => link.textContent.trim()).filter(Boolean);
        const seenGenres = new Set();
        const genres = Array.from(document.querySelectorAll('a[href*="genres_in"]'), link => {
            const name = link.textContent.trim();
            const href = link.getAttribute('href') || '';
            const match = href.match(/genres_in(?:\[\]|%5B%5D)?=([0-9]+)/);
            const gid = match ? Number(match[1]) : 0;
            const key = gid + ':' + name.toLowerCase();
            if (!name || seenGenres.has(key)) return null;
            seenGenres.add(key);
            return {id: gid, name};
        }).filter(Boolean);
        const hasVolumes = Array.from(document.querySelectorAll('.section-tabs__item'))
            .some(el => el.textContent.trim().toLowerCase() === 'volumes');
        const langMap = {gb: 'en', us: 'en', jp: 'ja', kr: 'ko',
            cn: 'zh', mx: 'es-la', br: 'pt-br', vn: 'vi', ua: 'uk'};
        const textToLang = {
            english: 'en', japanese: 'ja', korean: 'ko', chinese: 'zh',
            spanish: 'es', 'spanish (la)': 'es-la', 'spanish (latam)': 'es-la',
            french: 'fr',
            indonesian: 'id', 'portuguese (br)': 'pt-br', portuguese: 'pt',
            german: 'de', it: 'italian', italian: 'it', russian: 'ru', vietnamese: 'vi',
            ukrainian: 'uk', arabic: 'ar', thai: 'th', polish: 'pl', turkish: 'tr'
        };
        const langSet = new Set();
        for (const opt of document.querySelectorAll('[role="listbox"] [role="option"]')) {
            const flag = opt.querySelector('img.flag')?.getAttribute('src')?.match(/\/([a-z]{2})\.png/)?.[1];
            if (flag) {
                langSet.add(langMap[flag] || flag);
                continue;
            }
            const txt = opt.textContent.trim().toLowerCase();
            if (textToLang[txt]) langSet.add(textToLang[txt]);
        }
        for (const img of document.querySelectorAll('.chapters__list img.flag[src], [aria-label^="Language:"] img.flag[src]')) {
            const flag = img.getAttribute('src')?.match(/\/([a-z]{2})\.png/)?.[1];
            if (flag) langSet.add(langMap[flag] || flag);
        }
        const languages = Array.from(langSet);
        capture({data: {id, title, synopsis_html: synopsis, authors, genres,
            languages, has_volumes: hasVolumes,
            poster: cover ? {large: cover} : null}});
    }
})();
''';

const mangaFireRenderedChaptersJs = r'''
(() => {
    const langBtn = document.querySelector('button[aria-label^="Language:"]');
    if (typeof targetLanguage === 'string' && targetLanguage && targetLanguage !== 'all') {
        if (!langBtn) return;
        const langNames = {
            en: 'english', ja: 'japanese', ko: 'korean', zh: 'chinese',
            es: 'spanish', 'es-la': 'spanish (la)', fr: 'french',
            id: 'indonesian', 'pt-br': 'portuguese (br)', pt: 'portuguese',
            de: 'german', it: 'italian', ru: 'russian', vi: 'vietnamese',
            uk: 'ukrainian', ar: 'arabic', th: 'thai', pl: 'polish', tr: 'turkish'
        };
        const wanted = langNames[targetLanguage] || targetLanguage;
        const normLabel = (langBtn.getAttribute('aria-label') || '')
            .toLowerCase()
            .replace(/^language:\s*/, '')
            .trim();
        const matchesLang = targetLanguage === 'es-la'
            ? normLabel === 'spanish (la)' || normLabel === 'spanish (latam)'
            : normLabel === wanted;
        if (!matchesLang) return;
    }
    const list = document.querySelector('.chapters__list');
    const selected = document.querySelector('.chapters .pagination__page.control--primary');
    if (list && (selected ? Number(selected.textContent) === targetPage : targetPage === 1)) {
        const data = Array.from(list.querySelectorAll('a.chapter__num[href]')).flatMap(link => {
            const url = new URL(link.href, location.origin);
            const parts = url.pathname.split('/');
            const number = Number(link.querySelector('.chapter__label')?.textContent?.match(/[0-9]+(?:\.[0-9]+)?/)?.[0]);
            if (url.origin !== location.origin || parts[3] !== 'chapter' ||
                !parts[4] || !Number.isFinite(number)) return [];
            const flag = link.querySelector('img.flag')?.getAttribute('src')?.match(/\/([a-z]{2})\.png/)?.[1];
            const languages = {gb: 'en', us: 'en', jp: 'ja', kr: 'ko',
                cn: 'zh', mx: 'es-la', br: 'pt-br', vn: 'vi', ua: 'uk'};
            const language = flag ? (languages[flag] || flag) : null;
            const name = link.querySelector('.chapter__name')?.textContent?.trim() || '';
            return [{id: parts[4], number, language, name}];
        });
        const preIds = (typeof payloadKey === 'string' && typeof window !== 'undefined')
            ? window['__mfPreSwitchIds_' + payloadKey]
            : null;
        const preIdSet = Array.isArray(preIds) && preIds.length ? new Set(preIds) : null;
        const isStaleSnapshot = Boolean(preIdSet && data.some(item => preIdSet.has(item.id)));
        const hasMismatchedLang =
            typeof targetLanguage === 'string' &&
            targetLanguage &&
            targetLanguage !== 'all' &&
            data.some(item => item.language && item.language !== targetLanguage);
        if (data.length && !hasMismatchedLang && !isStaleSnapshot) capture({data});
    }
})();
''';

const mangaFireRenderedVolumesJs = r'''
(() => {
    const volTab = Array.from(document.querySelectorAll('.section-tabs__item'))
        .find(el => el.textContent.trim().toLowerCase() === 'volumes');
    const isVolActive = !volTab || volTab.classList.contains('section-tabs__item--active') || volTab.getAttribute('aria-selected') === 'true';
    if (!isVolActive) return;
    const langBtn = document.querySelector('button[aria-label^="Language:"]');
    if (typeof targetLanguage === 'string' && targetLanguage && targetLanguage !== 'all') {
        if (!langBtn) return;
        const langNames = {
            en: 'english', ja: 'japanese', ko: 'korean', zh: 'chinese',
            es: 'spanish', 'es-la': 'spanish (la)', fr: 'french',
            id: 'indonesian', 'pt-br': 'portuguese (br)', pt: 'portuguese',
            de: 'german', it: 'italian', ru: 'russian', vi: 'vietnamese',
            uk: 'ukrainian', ar: 'arabic', th: 'thai', pl: 'polish', tr: 'turkish'
        };
        const wanted = langNames[targetLanguage] || targetLanguage;
        const normLabel = (langBtn.getAttribute('aria-label') || '')
            .toLowerCase()
            .replace(/^language:\s*/, '')
            .trim();
        const matchesLang = targetLanguage === 'es-la'
            ? normLabel === 'spanish (la)' || normLabel === 'spanish (latam)'
            : normLabel === wanted;
        if (!matchesLang) return;
    }
    const cards = Array.from(document.querySelectorAll('.chapters__panel a[href*="/volume/"], a.volume-card[href*="/volume/"]'));
    const selected = document.querySelector('.chapters .pagination__page.control--primary, .volumes .pagination__page.control--primary, .pagination__page.control--primary');
    if (cards.length && (selected ? Number(selected.textContent) === targetPage : targetPage === 1)) {
        const languages = {gb: 'en', us: 'en', jp: 'ja', kr: 'ko',
            cn: 'zh', mx: 'es-la', br: 'pt-br', vn: 'vi', ua: 'uk'};
        const data = cards.flatMap(link => {
            const url = new URL(link.href, location.origin);
            const parts = url.pathname.split('/');
            const number = Number(link.textContent?.match(/[0-9]+(?:\.[0-9]+)?/)?.[0]);
            if (url.origin !== location.origin || parts[3] !== 'volume' ||
                !parts[4] || !Number.isFinite(number)) return [];
            const flag = link.querySelector('img.flag')?.getAttribute('src')?.match(/\/([a-z]{2})\.png/)?.[1];
            const language = flag ? (languages[flag] || flag) : null;
            return [{id: parts[4], number, language, name: ''}];
        });
        const preIds = (typeof payloadKey === 'string' && typeof window !== 'undefined')
            ? window['__mfPreSwitchIds_' + payloadKey]
            : null;
        const preIdSet = Array.isArray(preIds) && preIds.length ? new Set(preIds) : null;
        const isStaleSnapshot = Boolean(preIdSet && data.some(item => preIdSet.has(item.id)));
        const hasMismatchedLang =
            typeof targetLanguage === 'string' &&
            targetLanguage &&
            targetLanguage !== 'all' &&
            data.some(item => item.language && item.language !== targetLanguage);
        if (data.length && !hasMismatchedLang && !isStaleSnapshot) capture({data});
    }
})();
''';

const mangaFireRenderedReaderJs = r'''
    const strip = document.querySelector('.reader-strip');
    const pages = Array.from(strip?.querySelectorAll('.reader-page[data-index]') || []);
    if (pages.length) {
        const reader = window.__mfRenderedReader ??= {images: {}, cursor: 0, nextScroll: 0};
        for (const page of pages) {
            const url = page.querySelector('img.reader-page__image')?.getAttribute('src');
            if (url && /^https?:/.test(url)) reader.images[page.dataset.index] = url;
        }
        const missing = pages.filter(page => !reader.images[page.dataset.index]);
        if (!missing.length) {
            const items = pages.map(page => ({url: reader.images[page.dataset.index]}));
            capture({data: {pages: {items}}});
        } else if (Date.now() >= reader.nextScroll) {
            // The site can unmount an image when it leaves the viewport.
            // Keep URLs already seen and circle back to pending pages.
            const next = missing.find(page => Number(page.dataset.index) >= reader.cursor)
                || missing[0];
            next.scrollIntoView({block: 'center'});
            reader.cursor = Number(next.dataset.index) + 1;
            reader.nextScroll = Date.now() + 350;
        }
    }
    // MangaFire v2 paged reader (live mf24 bundle): `.reader--paged` holds a
    // `.reader-swiper` whose `.swiper-slide` elements each carry up to two
    // numbered `img.reader-page__image` (alt="Page N"). Slides outside the
    // overscan window start empty and render on normal navigation; the
    // trailing `.reader-swiper__end` slide is chapter end UI, never a page.
    const pagedRoot = document.querySelector('.reader--paged');
    if (pagedRoot) {
        const now = Date.now();
        const state = window.__mfPagedReader ??= {
            byUrl: {}, byPage: {}, order: [], slideHad: {},
            lastNew: now, lastNav: 0, clicks: 0, gaveUp: false, total: 0,
        };
        const slides = Array.from(pagedRoot.querySelectorAll('.swiper-slide')).filter(
            slide => !(slide.classList && slide.classList.contains('reader-swiper__end')));
        if (!slides.length) state.lastNew = now;
        const slideImages = slide => slide.querySelectorAll
            ? Array.from(slide.querySelectorAll('img.reader-page__image')) : [];
        const httpSrc = img => {
            const src = img.getAttribute ? img.getAttribute('src') : null;
            return src && /^https?:/.test(src) ? src : null;
        };
        const pageNum = img => Number(
            /page\s+(\d+)/i.exec((img.getAttribute && img.getAttribute('alt')) || '')?.[1] || 0);
        for (let i = 0; i < slides.length; i++) {
            let contributed = state.slideHad[i] === true;
            for (const img of slideImages(slides[i])) {
                const url = httpSrc(img);
                if (!url) continue;
                contributed = true;
                // Index by page number first: distinct numbered pages may
                // share one URL (blank/credit art), so a repeated URL must
                // not drop its page. Unnumbered images dedupe by URL.
                const num = pageNum(img);
                if (num > 0) {
                    if (state.byPage[num]) continue;
                    state.byPage[num] = url;
                } else {
                    if (state.byUrl[url]) continue;
                    state.byUrl[url] = true;
                }
                state.order.push({num, url});
                state.lastNew = now;
            }
            // Overscan unmounts images outside the active window, so record
            // per-slide contribution instead of requiring all slides to
            // hold images simultaneously.
            if (contributed) state.slideHad[i] = true;
        }
        // Progress segments tile the chapter in order; prefer the reader's
        // own controls and fall back to document-wide lookup.
        let segs = [];
        for (const scope of [pagedRoot, document]) {
            if (!scope || !scope.querySelectorAll) continue;
            segs = Array.from(scope.querySelectorAll('.reader-progress__segment'));
            if (segs.length) break;
        }
        let total = 0;
        for (const seg of segs) {
            const label = seg.getAttribute ? (seg.getAttribute('aria-label') || '') : '';
            const match = /of\s+(\d+)\s*$/.exec(label);
            if (match) total = Math.max(total, Number(match[1]));
        }
        if (total) state.total = total;
        const expected = state.total || 0;
        const missing = [];
        if (expected) {
            for (let n = 1; n <= expected; n++) {
                if (!state.byPage[n]) missing.push(n);
            }
        }
        const collected = state.order.map(entry => ({url: entry.url}));
        if (expected && !missing.length) {
            const items = [];
            for (let n = 1; n <= expected; n++) items.push({url: state.byPage[n]});
            capture({data: {pages: {items}}});
        } else if (!expected && slides.length && state.clicks >= slides.length &&
            slides.every((_, i) => state.slideHad[i])) {
            // No page-count label: every slide contributed at least one
            // image after a full navigation pass. Per-slide memory survives
            // overscan unmounts, unlike simultaneous-DOM checks.
            capture({data: {pages: {items: collected}}});
        } else if (!state.gaveUp && now - state.lastNew > 25000) {
            // Stalled with pages missing: settle an actionable diagnostic so
            // Dart reports what was observed instead of a bare timeout.
            state.gaveUp = true;
            capture({data: {pages: {items: collected}},
                _mfPagedPartial: {expected, have: state.order.length,
                    unnumbered: state.order.filter(entry => !entry.num).length,
                    missing, slides: slides.length, clicks: state.clicks}});
        } else if (now - state.lastNav >= 350) {
            state.lastNav = now;
            // Normal paged navigation: the progress segments tile the chapter
            // in order (data-label "1–2" / aria-label "Pages 1–2 of N"), so
            // jump to the segment holding the next missing page. A generic
            // Next-page button is NOT used: it belongs to other pagers on
            // the page (chapter list, comments), not the reader. When the
            // target is the already-active segment (aria-current), clicking
            // would not move Swiper, so step one view forward instead.
            // RTL readers step with ArrowLeft.
            const rtl = !!(pagedRoot.querySelector &&
                pagedRoot.querySelector('.reader-swiper[dir="rtl"]'));
            const arrowKey = rtl ? 'ArrowLeft' : 'ArrowRight';
            const stepOnce = () => {
                try {
                    document.dispatchEvent(new KeyboardEvent('keydown',
                        {key: arrowKey, bubbles: true}));
                    state.clicks++;
                } catch (e) {
                    const pending = slides.find(slide => !slideImages(slide).some(httpSrc));
                    if (pending && pending.scrollIntoView) {
                        state.clicks++;
                        pending.scrollIntoView({block: 'center'});
                    }
                }
            };
            let need = 1;
            while (state.byPage[need]) need++;
            let jumpSeg = null;
            let jumpStart = 0;
            let firstSeg = null;
            let firstStart = 0;
            let activeSeg = null;
            for (const seg of segs) {
                if (!seg.getAttribute) continue;
                const text = (seg.getAttribute('data-label') || '') + ' ' +
                    (seg.getAttribute('aria-label') || '');
                const range = /(\d+)\s*(?:[–-]\s*(\d+))?/.exec(text);
                if (!range) continue;
                const start = Number(range[1]);
                const end = range[2] ? Number(range[2]) : start;
                if (seg.getAttribute('aria-current') === 'page') activeSeg = seg;
                if (!firstSeg || start < firstStart) { firstSeg = seg; firstStart = start; }
                if (start <= need && need <= end) { jumpSeg = seg; break; }
                if (start > need && (!jumpSeg || start < jumpStart)) {
                    jumpSeg = seg; jumpStart = start;
                }
            }
            const target = jumpSeg || (firstSeg && firstStart >= need ? firstSeg : null);
            if (target && target !== activeSeg && target.click) {
                state.clicks++;
                target.click();
            } else {
                stepOnce();
            }
        }
    }
''';

/// Per-request WebView proxy engine. One instance per origin.
class WebViewProxyEngine {
  WebViewProxyEngine({
    required this.sourceHost,
    required this.allowedHosts,
    KuronNative? native,
    Logger? logger,
  }) : _native = native ?? KuronNative.instance,
       _logger = logger ?? Logger();

  final String sourceHost;
  final List<String> allowedHosts;
  final KuronNative _native;
  final Logger _logger;

  ComixCipher? _cipher;
  ComixSiteKey? _siteKey;

  ComixCipher? get cipher => _cipher;
  bool get hasCipher => _cipher != null;

  ComixSiteKey? get siteKey => _siteKey;
  bool get hasSiteKey => _siteKey != null;

  void resetCipher() => _cipher = null;
  void resetSiteKey() => _siteKey = null;

  void setSiteKey(ComixSiteKeyMaterial material) {
    _siteKey = ComixSiteKey(material);
  }

  /// Extracts a 1088-byte `SiteKey` from a `secure-*.js` module source in a
  /// short-lived WebView matching Keiyoushi `SecureKey.read()` (pure property
  /// observer; zero Turnstile/CAPTCHA interaction). Returns null on timeout
  /// or when no key is found.
  Future<ComixSiteKeyMaterial?> readSiteKey({
    required String baseUrl,
    required String scriptSource,
    String? buildId,
    required String userAgent,
    CancelToken? cancelToken,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: baseUrl),
        reason: cancelToken?.cancelError,
      );
    }
    final bridgeName = _randomBridgeName();
    final errorBridgeName = _randomBridgeName();
    final passPayloadName = _randomBridgeName();
    final rejectName = _randomBridgeName();
    final captureScript =
        '''
(() => {
    const holders = window.__comixKeyHolders;
    if (!holders) return;
    for (const holder of holders) {
        let names = [];
        try { names = Object.getOwnPropertyNames(holder); } catch (e) { continue; }
        for (const name of names) {
            try {
                const value = holder[name];
                if (!value || typeof value !== 'object' || typeof value.kid !== 'string' || typeof value.material !== 'function') continue;
                const material = value.material();
                if (material && material.length === 1088) {
                    window.$passPayloadName(JSON.stringify({ kid: value.kid, material: Array.from(material) }));
                    return;
                }
            } catch (e) { continue; }
        }
    }
})();
''';
    final bootstrap = buildBootstrapScript(
      bridgeName: bridgeName,
      errorBridgeName: errorBridgeName,
      passPayloadName: passPayloadName,
      rejectName: rejectName,
      initializationScript: captureScript,
    );
    try {
      final raw = await _native
          .runProxyWebView(
            pageUrl: baseUrl,
            html: '<script type="module">$scriptSource</script>',
            userAgent: userAgent,
            allowedHosts: allowedHosts,
            bridgeName: bridgeName,
            errorBridgeName: errorBridgeName,
            bootstrapScript: bootstrap,
            captureScript: captureScript,
            pollIntervalMs: scriptRetryIntervalMs,
            extendDeadlineOnApiTraffic: false,
          )
          .timeout(timeout);
      final envelope = jsonDecode(raw) as Map<String, dynamic>;
      final rawKey =
          envelope['siteKey'] ??
          envelope['site_key'] ??
          (envelope['payload'] is String
              ? jsonDecode(envelope['payload'] as String)
              : null);
      if (rawKey is! Map<String, dynamic>) return null;
      final material = ComixSiteKeyMaterial.fromJson({
        ...rawKey,
        'buildId': ?buildId,
      });
      if (!material.isValid) return null;
      setSiteKey(material);
      return material;
    } on TimeoutException {
      _logger.w('comix: siteKey extraction timed out');
      return null;
    } on PlatformException {
      return null;
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
      _logger.w('comix: siteKey extraction failed (${e.runtimeType})');
      return null;
    }
  }

  /// Reads the native WebView cookie jar for [url] (same store the
  /// proxied pages run in). Lets direct Dio calls ride the captured
  /// session instead of hitting `missing_token` 403s. Returns '' when
  /// unavailable (desktop, no WebView ran yet) — callers must fall back.
  Future<String> readCookies(String url) async {
    try {
      final cookies = await _native.getCookies(url: url);
      return cookies ?? '';
    } catch (_) {
      return '';
    }
  }

  /// Runs [buildScript] in a per-request WebView loading [pageUrl]+[html].
  /// Returns the captured payload; caches cipher material when valid.
  Future<String> runInWebView({
    required String pageUrl,
    required String html,
    required String userAgent,
    String? initializationScript,
    List<String>? extraAllowedHosts,
    required String Function(String passPayloadName, String rejectName)
    buildScript,
    bool extendDeadlineOnApiTraffic = false,
    CancelToken? cancelToken,
  }) async {
    final bridgeName = _randomBridgeName();
    final errorBridgeName = _randomBridgeName();
    final passPayloadName = _randomBridgeName();
    final rejectName = _randomBridgeName();

    final captureScript = buildScript(passPayloadName, rejectName);
    final effectiveInit = [
      if (initializationScript != null &&
          initializationScript.trim().isNotEmpty)
        initializationScript,
      captureScript,
    ].join('\n');
    final bootstrap = buildBootstrapScript(
      bridgeName: bridgeName,
      errorBridgeName: errorBridgeName,
      passPayloadName: passPayloadName,
      rejectName: rejectName,
      initializationScript: effectiveInit,
    );

    final mergedAllowedHosts =
        extraAllowedHosts != null && extraAllowedHosts.isNotEmpty
        ? {...allowedHosts, ...extraAllowedHosts}.toList()
        : allowedHosts;

    if (cancelToken?.isCancelled == true) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: pageUrl),
        reason: cancelToken?.cancelError,
      );
    }

    late final String raw;
    try {
      final pending = _native
          .runProxyWebView(
            pageUrl: pageUrl,
            html: html,
            userAgent: userAgent,
            allowedHosts: mergedAllowedHosts,
            bridgeName: bridgeName,
            errorBridgeName: errorBridgeName,
            bootstrapScript: bootstrap,
            captureScript: captureScript,
            pollIntervalMs: scriptRetryIntervalMs,
            extendDeadlineOnApiTraffic: extendDeadlineOnApiTraffic,
          )
          .timeout(
            Duration(seconds: webviewTimeoutSeconds + 30),
            onTimeout: () =>
                throw TimeoutException('Timed out waiting for WebView'),
          );
      if (cancelToken == null) {
        raw = await pending;
      } else {
        // Fire-and-forget: abort + destroy the native WebView immediately
        // on cancel. Unknown/already-settled bridge names are ignored.
        unawaited(
          cancelToken.whenCancel
              .then<void>((_) {
                return _native.cancelProxyWebView(bridgeName: bridgeName);
              })
              .catchError((_) {}),
        );
        raw = await Future.any([
          pending,
          cancelToken.whenCancel.then<String>((_) {
            throw DioException.requestCancelled(
              requestOptions: RequestOptions(path: pageUrl),
              reason: cancelToken.cancelError,
            );
          }),
        ]);
      }
    } on TimeoutException {
      _logger.w('comix: WebView proxy timed out for $pageUrl');
      rethrow;
    } on PlatformException catch (e) {
      if (e.code == 'WEBVIEW_PROXY' &&
          (e.message ?? '').startsWith('CAPTCHA_REQUIRED:')) {
        throw WebViewChallengeException(
          (e.message ?? '').substring('CAPTCHA_REQUIRED:'.length),
          pageUrl: pageUrl,
          userAgent: userAgent,
        );
      }
      rethrow;
    }

    final decodedCapture = jsonDecode(raw) as Map<String, dynamic>;
    final rawSiteKey = decodedCapture['siteKey'] ?? decodedCapture['site_key'];
    if (rawSiteKey is Map<String, dynamic>) {
      final siteKeyMaterial = ComixSiteKeyMaterial.fromJson(rawSiteKey);
      if (siteKeyMaterial.isValid) {
        setSiteKey(siteKeyMaterial);
        _logger.i('comix: siteKey material captured, Tier-1 unlocked');
      }
    }
    final capture = WebViewCapture.fromJson(decodedCapture);
    final material = capture.material;
    if (material != null && material.isValid) {
      _cipher = ComixCipher(material);
      _logger.i('comix: cipher material captured, Tier-1 unlocked');
    }
    return capture.payload;
  }
}
