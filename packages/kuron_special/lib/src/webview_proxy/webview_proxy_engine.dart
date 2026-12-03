import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:logger/logger.dart';

import '../comix/comix_cipher.dart';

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

/// Builds the bootstrap script injected BEFORE page load: hijacks
/// `window.atob` to capture sboxes (256B) / keys (24/32B), and defines the
/// payload + error bridges. [initializationScript] runs after the hijack
/// (e.g. browse contentFilter localStorage seed).
String buildBootstrapScript({
  required String bridgeName,
  required String errorBridgeName,
  required String passPayloadName,
  required String rejectName,
  String? initializationScript,
}) =>
    '''
(function () {
    const captures = window.__comixCipherCaptures = [];
    const originalAtob = window.atob.bind(window);
    window.atob = function (value) {
        const decoded = originalAtob(value);
        try {
            const bytes = Array.from(decoded, char => char.charCodeAt(0) & 255);
            if (bytes.length === 256 || bytes.length === 24 || bytes.length === 32) {
                captures.push(bytes);
            }
        } catch (e) {}
        return decoded;
    };
    window.$passPayloadName = function (payload) {
        const sboxes = captures.filter(item => item.length === 256).slice(0, 3);
        const keys = captures.filter(item => item.length === 24 || item.length === 32).slice(0, 3);
        const material = sboxes.length === 3 && keys.length === 3
            ? { sboxes, keys }
            : null;
        window.$bridgeName.post(JSON.stringify({ payload, material }));
    };
    window.$rejectName = function (error) {
        window.$errorBridgeName.post(String(error && error.message || error));
    };
})();
${initializationScript ?? ''}
''';

/// Browse/search capture script (fetch + XHR + JSON.parse hooks).
///
/// [apiPathMarker] selects the list API per origin (`/api/v1/manga` for
/// comix, `/api/titles` for mangafire). The keyword gate matches when no
/// keyword is expected or the raw URL contains it (covers both
/// `?keyword=` and `/search/{kw}` styles).
String buildBrowseScript({
  required String passPayloadName,
  required String expectedKeywordJson,
  String apiPathMarker = '/api/v1/manga',
  int? targetPage,
  String urlFragment = '',
}) =>
    '''
(function () {
    const payloadKey = '__comixBrowsePayload';
    const expectedKeyword = $expectedKeywordJson;
    const apiPathMarker = '$apiPathMarker';
    const targetPageNum = ${targetPage ?? 'null'};
    const urlFragment = ${jsonEncode(urlFragment)};
    // When the caller pins a page/sort lane (mangafire home & page 2),
    // blind JSON.parse capture is disabled: only URL-verified fetch/XHR
    // responses may capture, so shell/trending lanes can't win the race.
    const allowBlindCapture = targetPageNum == null && !urlFragment;
    const isMangaFireV2 = apiPathMarker === '/api/v2/titles';
    const capture = (parsed, allowEmpty = false) => {
        try {
            if (parsed && (Array.isArray(parsed.items) || Array.isArray(parsed.data))) {
                parsed = { result: parsed };
            }
            const resultItems = parsed && parsed.result
                ? (Array.isArray(parsed.result.items)
                    ? parsed.result.items
                    : (Array.isArray(parsed.result.data) ? parsed.result.data : null))
                : null;
            if (
                resultItems &&
                (allowEmpty || resultItems.length > 0)
            ) {
                window[payloadKey] = JSON.stringify(parsed);
                window.$passPayloadName(window[payloadKey]);
                return true;
            }
        } catch (e) {}
        return false;
    };

    if (window[payloadKey]) return window[payloadKey];

    try {
        const raw = document.querySelector('script#initial-data')?.textContent;
        const queries = raw && JSON.parse(raw).queries;
        if (queries) Object.values(queries).some(capture);
    } catch (e) {}

    if (window[payloadKey]) return window[payloadKey];
    // MangaFire v2 can render a listing without exposing a plain JSON
    // response to the fetch/XHR hooks. Read the visible browse list on polls.
    if (isMangaFireV2 && window.location.pathname === '/browse') {
        const page = targetPageNum ?? 1;
        const selectedPage = document.querySelector(
            'main .pagination__page[aria-current="page"], main .pagination__page.control--primary'
        );
        if (selectedPage ? Number(selectedPage.textContent) === page : page === 1) {
            const cards = document.querySelectorAll('main .manga-list a.manga-row[href]');
            const data = Array.from(cards).flatMap(card => {
                const url = new URL(card.href, window.location.origin);
                if (url.origin !== window.location.origin || !url.pathname.startsWith('/title/')) return [];
                const id = url.pathname.split('/')[2]?.split('-')[0];
                const title = card.querySelector('.manga-row__title')?.textContent?.trim();
                if (!id || !title) return [];
                const cover = card.querySelector('img.manga-row__thumb')?.getAttribute('src');
                return [{id, title, url: url.pathname, poster: cover ? {large: cover} : null}];
            });
            const next = document.querySelector('main button[aria-label="Next page"]');
            const pageNums = Array.from(document.querySelectorAll('main .pagination__page'))
                .map(el => Number(el.textContent?.trim()))
                .filter(n => Number.isFinite(n) && n > 0);
            const maxVisiblePage = pageNums.length ? Math.max(...pageNums) : page;
            const hasNext = !!next && !next.disabled;
            const lastPage = hasNext ? Math.max(maxVisiblePage, page + 1) : Math.max(maxVisiblePage, page);
            if (data.length && capture({data, meta: {page, last_page: lastPage, hasNext}})) {
                return window[payloadKey];
            }
        }
    }
    if (window.__comixBrowseCaptureInstalled) return null;
    window.__comixBrowseCaptureInstalled = true;

    const captureText = (text, url) => {
        try {
            if (text && (!url || shouldCaptureUrl(url))) capture(JSON.parse(text), true);
        } catch (e) {}
    };

    const pageMatches = rawUrl => {
        if (targetPageNum == null) return true;
        try {
            const u = new URL(rawUrl || '', window.location.origin);
            const p = u.searchParams.get('page');
            if (targetPageNum === 1) return p === null || p === '1';
            return p === String(targetPageNum);
        } catch (e) {
            return false;
        }
    };

    const shouldCaptureUrl = rawUrl => {
        try {
            const url = new URL(rawUrl || '', window.location.origin);
            if (isMangaFireV2
                ? url.origin !== window.location.origin || url.pathname !== apiPathMarker
                : !url.pathname.includes(apiPathMarker)) return false;
            if (!pageMatches(rawUrl)) return false;
            if (urlFragment && !String(rawUrl || '').includes(urlFragment)) return false;
            if (!expectedKeyword) return true;
            const raw = String(rawUrl || '');
            const decoded = decodeURIComponent(raw.replace(/\\+/g, ' '));
            const kw = expectedKeyword.toLowerCase();
            const rawLower = raw.toLowerCase();
            const decodedLower = decoded.toLowerCase();
            return decodedLower.includes(kw) ||
                   rawLower.includes(kw.replace(/ /g, '+')) ||
                   rawLower.includes(encodeURIComponent(kw).toLowerCase());
        } catch (e) {
            return false;
        }
    };
    const originalFetch = window.fetch;
    if (typeof originalFetch === 'function') {
        window.fetch = function () {
            return originalFetch.apply(this, arguments).then(response => {
                try {
                    const url = response && response.url || '';
                    if (shouldCaptureUrl(url)) {
                        response.clone().text().then(captureText).catch(() => {});
                    }
                } catch (e) {}
                return response;
            });
        };
    }

    const originalOpen = XMLHttpRequest.prototype.open;
    const originalSend = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function (method, url) {
        this.__comixBrowseUrl = String(url || '');
        return originalOpen.apply(this, arguments);
    };
    XMLHttpRequest.prototype.send = function () {
        this.addEventListener('load', function () {
            try {
                if (shouldCaptureUrl(this.__comixBrowseUrl)) {
                    const data = (this.response != null && typeof this.response === 'object') ? this.response : this.responseText;
                    if (typeof data === 'string') {
                        captureText(data);
                    } else if (data && typeof data === 'object') {
                        capture(data, true);
                    }
                }
            } catch (e) {}
        });
        return originalSend.apply(this, arguments);
    };

    const originalParse = JSON.parse;
    const proxiedParse = new Proxy(originalParse, {
        apply(target, thisArg, args) {
            const parsed = Reflect.apply(target, thisArg, args);
            if (!expectedKeyword && allowBlindCapture) {
                capture(parsed);
            }
            // When expectedKeyword is set — or the caller pinned a
            // page/sort lane — rely on fetch/XHR hooks that can
            // verify the request URL. Blindly capturing any items-shaped JSON
            // here races with unrelated SPA payloads (home/trending shell data)
            // and can return wrong results before the actual search API responds.
            return parsed;
        }
    });
    JSON.parse = proxiedParse;
    return window[payloadKey] || null;
})();
''';

/// Generic single-payload capture (fetch + XHR hooks).
///
/// Used for origins without an `initial-data` SSR blob (e.g. mangafire
/// React SPA): the page JS issues its own signed/VRF requests and this
/// posts the first JSON satisfying [captureTestJs] (a JS expression over
/// `parsed`), optionally restricted to URLs containing [apiPathMarker].
/// The SPA generates its own auth params, so Dart captures only.
String buildApiCaptureScript({
  required String payloadKey,
  required String passPayloadName,
  required String captureTestJs,
  String apiPathMarker = '',
  int? targetPage,
  String? targetLanguage,
  String renderedPayloadJs = '',
}) {
  final targetPageNum = targetPage ?? 1;
  final targetLang = (targetLanguage ?? '').trim().toLowerCase();
  final isVolumesMarker = apiPathMarker.contains('volumes');
  final needsTimer =
      targetPageNum > 1 || isVolumesMarker || targetLang.isNotEmpty;
  final paginationTriggerJs = needsTimer
      ? '''
    let pageAttempts = 0;
    let langAttempts = 0;
    const pageTimer = setInterval(() => {
        pageAttempts++;
        if (window[payloadKey] || pageAttempts > 200) {
            clearInterval(pageTimer);
            return;
        }
        try {
            if (apiPathMarker.includes('volumes')) {
                const volTab = Array.from(document.querySelectorAll('.section-tabs__item'))
                    .find(el => el.textContent.trim().toLowerCase() === 'volumes');
                const isVolActive = volTab && (volTab.classList.contains('section-tabs__item--active') || volTab.getAttribute('aria-selected') === 'true');
                if (volTab && !isVolActive) {
                    volTab.click();
                    return;
                }
            }
            if (!apiPathMarker.includes('volumes') && targetLanguage && targetLanguage !== 'all' && langAttempts < 12) {
                const langBtn = document.querySelector('button[aria-label^="Language:"]');
                if (langBtn) {
                    const langNames = {
                        en: 'english', ja: 'japanese', ko: 'korean', zh: 'chinese',
                        es: 'spanish', 'es-la': 'spanish (la)', fr: 'french',
                        id: 'indonesian', 'pt-br': 'portuguese (br)', pt: 'portuguese',
                        de: 'german', it: 'italian', ru: 'russian', vi: 'vietnamese',
                        uk: 'ukrainian', ar: 'arabic', th: 'thai', pl: 'polish', tr: 'turkish'
                    };
                    const wantedName = langNames[targetLanguage] || targetLanguage;
                    const currentLabel = (langBtn.getAttribute('aria-label') || '').toLowerCase();
                    if (!currentLabel.includes(wantedName)) {
                        langAttempts++;
                        const dropdownRoot = langBtn.closest('.dropdown');
                        const options = Array.from(document.querySelectorAll(
                            '[role="listbox"] [role="option"], [role="listbox"] button, [role="listbox"] li, .dropdown__menu button, .dropdown__menu a, .dropdown__menu li, .dropdown__item'
                        )).concat(
                            dropdownRoot
                                ? Array.from(dropdownRoot.querySelectorAll('button:not(.dropdown__toggle), a, li, [role="option"]'))
                                : []
                        );
                        if (options.length) {
                            const match = options.find(opt => {
                                const txt = opt.textContent.trim().toLowerCase();
                                const flag = opt.querySelector('img.flag')?.getAttribute('src')?.match(/\\/([a-z]{2})\\.png/)?.[1];
                                const flagMap = {gb: 'en', us: 'en', jp: 'ja', kr: 'ko', cn: 'zh', br: 'pt-br', vn: 'vi', ua: 'uk'};
                                const code = flag ? (flagMap[flag] || flag) : '';
                                return code === targetLanguage || txt === wantedName || txt.startsWith(wantedName);
                            });
                            if (match) {
                                match.click();
                                return;
                            }
                        } else if (langBtn.getAttribute('aria-expanded') !== 'true') {
                            langBtn.click();
                            return;
                        }
                        return;
                    }
                }
            }
            if (targetPage <= 1) {
                if (!apiPathMarker.includes('volumes') && (!targetLanguage || targetLanguage === 'all' || langAttempts >= 6)) {
                    clearInterval(pageTimer);
                }
                return;
            }
            const chapterButtons = document.querySelectorAll('.chapters button.pagination__page, .volumes button.pagination__page, button.pagination__page');
            if (chapterButtons.length) {
                const current = Array.from(chapterButtons).find(
                    button => button.classList.contains('control--primary'));
                const curNum = Number(current?.textContent) || 1;
                if (curNum === targetPage) {
                    clearInterval(pageTimer);
                    return;
                }
                const next = Array.from(chapterButtons).find(
                    button => Number(button.textContent) === targetPage);
                if (next && !next.disabled) {
                    clearInterval(pageTimer);
                    next.click();
                    return;
                }
                const arrowSel = curNum < targetPage
                    ? 'button[aria-label="Next page"]'
                    : 'button[aria-label="Previous page"]';
                const arrowBtn = document.querySelector('.chapters ' + arrowSel) ||
                    document.querySelector(arrowSel);
                if (arrowBtn && !arrowBtn.disabled) {
                    arrowBtn.click();
                    return;
                }
                if (curNum < targetPage && (!arrowBtn || arrowBtn.disabled)) {
                    clearInterval(pageTimer);
                    window[payloadKey] = JSON.stringify({data: []});
                    window.$passPayloadName(window[payloadKey]);
                }
                return;
            }
            const hasList = Boolean(document.querySelector('.chapters__list a.chapter__num[href], a.volume-card[href*="/volume/"], a[href*="/volume/"]'));
            if (hasList && pageAttempts >= 6) {
                clearInterval(pageTimer);
                window[payloadKey] = JSON.stringify({data: []});
                window.$passPayloadName(window[payloadKey]);
                return;
            }

            // 1. Try React Fiber onPageChange on pager container
            const pagerEl = document.querySelector('.title-detail__chapters-pager, .npager');
            if (pagerEl) {
                const fiberKey = Object.keys(pagerEl).find(k => k.startsWith('__reactFiber\$'));
                let fiber = pagerEl[fiberKey];
                let fired = false;
                while (fiber) {
                    if (fiber.memoizedProps && typeof fiber.memoizedProps.onPageChange === 'function') {
                        fiber.memoizedProps.onPageChange(targetPage);
                        fired = true;
                        break;
                    }
                    fiber = fiber.return;
                }
                if (fired) return;
            }

            // 2. Try clicking exact numeric button
            const pageButtons = Array.from(document.querySelectorAll('.npager button.npager__num, .title-detail__chapters-pager button'));
            for (const btn of pageButtons) {
                if (btn.textContent.trim() === String(targetPage)) {
                    btn.click();
                    return;
                }
            }

            // 3. Fallback: click next page button
            const nextBtn = document.querySelector('button[aria-label="Next page"]');
            if (nextBtn) {
                nextBtn.click();
            }
        } catch (e) {}
    }, 150);
'''
      : '';

  return '''
(function () {
    const payloadKey = '$payloadKey';
    const apiPathMarker = '$apiPathMarker';
    const targetPage = $targetPageNum;
    const targetLanguage = '$targetLang';

    const isPageMatch = (parsed, rawUrl) => {
        if (!targetPage || targetPage <= 1) return true;
        if (rawUrl) {
            try {
                const u = new URL(rawUrl, window.location.origin);
                const p = u.searchParams.get('page');
                if (p !== null && Number(p) !== targetPage) return false;
            } catch (e) {}
        }
        if (parsed && parsed.meta && typeof parsed.meta.page === 'number') {
            return parsed.meta.page === targetPage;
        }
        return true;
    };

    const capture = (parsed, rawUrl) => {
        try {
            if (window[payloadKey]) return true;
            let ok = false;
            try { ok = ($captureTestJs); } catch (e) { ok = false; }
            if (ok && isPageMatch(parsed, rawUrl)) {
                window[payloadKey] = JSON.stringify(parsed);
                window.$passPayloadName(window[payloadKey]);
                return true;
            }
        } catch (e) {}
        return false;
    };

    if (window[payloadKey]) return window[payloadKey];
    $renderedPayloadJs
    if (window[payloadKey]) return window[payloadKey];
    const installedKey = '__comixApiCaptureInstalled_' + payloadKey;
    if (window[installedKey]) return null;
    window[installedKey] = true;

    const shouldCaptureUrl = rawUrl => {
        if (!apiPathMarker) return true;
        try {
            const url = new URL(rawUrl || '', window.location.origin);
            return url.pathname.includes(apiPathMarker);
        } catch (e) {
            return false;
        }
    };

    $paginationTriggerJs

    const captureText = (text, rawUrl) => {
        try {
            if (text) capture(JSON.parse(text), rawUrl);
        } catch (e) {}
    };

    const originalFetch = window.fetch;
    if (typeof originalFetch === 'function') {
        window.fetch = function () {
            return originalFetch.apply(this, arguments).then(response => {
                try {
                    const url = response && response.url || '';
                    if (shouldCaptureUrl(url)) {
                        response.clone().text().then(t => captureText(t, url)).catch(() => {});
                    }
                } catch (e) {}
                return response;
            });
        };
    }

    const originalOpen = XMLHttpRequest.prototype.open;
    const originalSend = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function (method, url) {
        this.__comixApiUrl = String(url || '');
        return originalOpen.call(this, method, url);
    };
    XMLHttpRequest.prototype.send = function () {
        this.addEventListener('load', function () {
            try {
                if (shouldCaptureUrl(this.__comixApiUrl)) {
                    captureText(this.responseText, this.__comixApiUrl);
                }
            } catch (e) {}
        });
        return originalSend.apply(this, arguments);
    };
    return window[payloadKey] || null;
})();
''';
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
            cn: 'zh', br: 'pt-br', vn: 'vi', ua: 'uk'};
        const textToLang = {
            english: 'en', japanese: 'ja', korean: 'ko', chinese: 'zh',
            spanish: 'es', 'spanish (la)': 'es-la', french: 'fr',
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
    if (typeof targetLanguage === 'string' && targetLanguage && targetLanguage !== 'all' && langBtn) {
        const langNames = {
            en: 'english', ja: 'japanese', ko: 'korean', zh: 'chinese',
            es: 'spanish', 'es-la': 'spanish (la)', fr: 'french',
            id: 'indonesian', 'pt-br': 'portuguese (br)', pt: 'portuguese',
            de: 'german', it: 'italian', ru: 'russian', vi: 'vietnamese',
            uk: 'ukrainian', ar: 'arabic', th: 'thai', pl: 'polish', tr: 'turkish'
        };
        const wanted = langNames[targetLanguage] || targetLanguage;
        const label = (langBtn.getAttribute('aria-label') || '').toLowerCase();
        window.__mfChapLangTicks = (window.__mfChapLangTicks || 0) + 1;
        if (!label.includes(wanted) && window.__mfChapLangTicks < 24) return;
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
                cn: 'zh', br: 'pt-br', vn: 'vi', ua: 'uk'};
            const language = flag ? (languages[flag] || flag) : null;
            return [{id: parts[4], number, language, name: ''}];
        });
        if (data.length) capture({data});
    }
})();
''';

const mangaFireRenderedVolumesJs = r'''
(() => {
    const volTab = Array.from(document.querySelectorAll('.section-tabs__item'))
        .find(el => el.textContent.trim().toLowerCase() === 'volumes');
    const isVolActive = !volTab || volTab.classList.contains('section-tabs__item--active') || volTab.getAttribute('aria-selected') === 'true';
    if (!isVolActive) return;
    const cards = Array.from(document.querySelectorAll('.chapters__panel a[href*="/volume/"], a.volume-card[href*="/volume/"]'));
    const selected = document.querySelector('.chapters .pagination__page.control--primary, .volumes .pagination__page.control--primary, .pagination__page.control--primary');
    if (cards.length && (selected ? Number(selected.textContent) === targetPage : targetPage === 1)) {
        const languages = {gb: 'en', us: 'en', jp: 'ja', kr: 'ko',
            cn: 'zh', br: 'pt-br', vn: 'vi', ua: 'uk'};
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
        if (data.length) capture({data});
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

/// Chapter-list capture script — rotation-proof hybrid.
///
/// The SPA boots normally (callers keep `<script src="/dist/main-*.js">`
/// in the HTML) and this captures its own signed chapters requests:
/// fetch/XHR hooks accumulate every JSON response whose request URL pairs
/// `/manga/` (or `/api/`) with `chapters`. Signed responses are often
/// encrypted (`{"e":"..."}`) and only become chapters-shaped after apicore
/// decrypts them, so an encrypted chapters response opens a short window
/// in which chapters-shaped `JSON.parse` results are also captured. Manga /
/// recommendation objects are explicitly rejected (manga-only keys and
/// 1-segment `/title/<slug>` URLs), as are comment/thread objects
/// (comment-only keys; `/threads/` and `/comments` URLs never match),
/// so related-title and discussion payloads can never win as chapters.
/// In parallel, the `apicore-*.js` bundle referenced by
/// `main-*.js` is imported and its exports are probed *behaviorally* —
/// functions are tried arity-first in small concurrent batches with short
/// timeouts while outgoing requests are watched; only a candidate that
/// actually fired a `/chapters` request (sequentially re-verified per
/// candidate, never trusted from shared batch state) and returned chapter
/// items pages the full list. Identity comes from observed network
/// behavior, never from export/property names or stringified function
/// source, and items/envelopes are matched structurally, so key rotation
/// in `comix.to` obfuscated bundles doesn't break chapter loading.
String buildChapterListScript({
  required String passPayloadName,
  required String rejectName,
  required String mangaIdJson,
  required String mainScriptUrlJson,
  required int? latestChapterId,
  Map<String, String>? selectors,
}) =>
    '''
(function () {
    const payloadGuard = '__comixChapterPayload';
    const mangaId = $mangaIdJson;
    const mainScriptUrl = $mainScriptUrlJson;
    const latestChapterId = ${latestChapterId?.toString() ?? 'null'};
    const maxPages = $maxChapterPages;
    const selItem = ${_selectorJson(selectors, 'item', defaultChapterSelectors['item']!)};
    const selLink = ${_selectorJson(selectors, 'link', defaultChapterSelectors['link']!)};
    const selNumber = ${_selectorJson(selectors, 'number', defaultChapterSelectors['number']!)};
    const selTitle = ${_selectorJson(selectors, 'title', defaultChapterSelectors['title']!)};
    const selGroup = ${_selectorJson(selectors, 'group', defaultChapterSelectors['group']!)};
    const selDate = ${_selectorJson(selectors, 'date', defaultChapterSelectors['date']!)};
    const selVotes = ${_selectorJson(selectors, 'votes', defaultChapterSelectors['votes']!)};
    const selPagerButton = ${_selectorJson(selectors, 'pagerButton', defaultChapterSelectors['pagerButton']!)};
    const selPagerActive = ${_selectorJson(selectors, 'pagerActive', defaultChapterSelectors['pagerActive']!)};
    if (window[payloadGuard]) return null;
    window[payloadGuard] = true;
    if (window.__comixChaptersInstalled) return null;
    window.__comixChaptersInstalled = true;

    const byId = new Map();
    const requestLog = [];
    let settled = false;
    let probeDone = false;
    let quietTimer = 0;

    const finish = (items) => {
        if (settled) return;
        settled = true;
        if (quietTimer) clearTimeout(quietTimer);
        window.$passPayloadName(JSON.stringify(items));
    };
    const fail = (message) => {
        if (settled) return;
        settled = true;
        if (quietTimer) clearTimeout(quietTimer);
        window.$rejectName(new Error(message));
    };
    const allItems = () => Array.from(byId.values());

    const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
    // Manga/recommendation objects also carry numbers + strings, so reject
    // them explicitly: manga-only keys, and 1-segment `/title/<slug>` URLs
    // (chapter URLs carry the chapter path as a second segment).
    const mangaOnlyKeys = ['poster', 'synopsis', 'synopsisHtml',
        'contentRating', 'altTitles', 'followsTotal', 'latestChapter',
        'ratedAvg', 'recPivot', 'genres', 'authors'];
    // Comment/thread/collection objects (e.g. `/api/v1/threads/{id}/comments`
    // items) also look chapter-shaped; reject them via comment-only keys.
    const commentOnlyKeys = ['body', 'content', 'text', 'threadId',
        'thread_id', 'userId', 'user_id', 'user', 'author', 'replies',
        'replyCount', 'reply_count', 'parentId', 'parent_id', 'isEdited',
        'is_deleted', 'objectType', 'pageIdentifier', 'itemCount', 'owner',
        'preview'];
    const isMangaUrl = (u) => {
        if (typeof u !== 'string') return false;
        const idx = u.indexOf('/title/');
        if (idx === -1) return false;
        const rest = u.substring(idx + 7).split('?')[0].split('#')[0]
            .split('/').filter((s) => s.length > 0);
        return rest.length === 1;
    };
    const isChapterItem = (o) => {
        if (!isObject(o)) return false;
        for (const k of mangaOnlyKeys) {
            if (k in o) return false;
        }
        for (const k of commentOnlyKeys) {
            if (k in o) return false;
        }
        for (const k of ['url', 'href', 'Az', 'ek']) {
            if (isMangaUrl(o[k])) return false;
        }
        let numbers = 0;
        let strings = 0;
        for (const v of Object.values(o)) {
            if (typeof v === 'number' && isFinite(v)) numbers++;
            else if (typeof v === 'string' && v.length > 0) strings++;
        }
        return numbers >= 1 && strings >= 1;
    };
    // Chapters envelope: a bare array, `{items:[...]}`,
    // `{result|data:{items,...}}`, or any object whose array-valued
    // property holds chapter-shaped entries (covers rotated keys).
    const itemsOf = (node, depth) => {
        if (node === null || node === undefined) return null;
        if (Array.isArray(node)) return node;
        if (!isObject(node) || (depth || 0) > 2) return null;
        if (Array.isArray(node.items)) return node.items;
        for (const key of ['result', 'data']) {
            const inner = itemsOf(node[key], (depth || 0) + 1);
            if (inner) return inner;
        }
        for (const v of Object.values(node)) {
            if (Array.isArray(v) && (v.length === 0 || isChapterItem(v[0]))) return v;
        }
        return null;
    };
    // Pagination meta: known wrappers plus any nested object holding a
    // boolean flag or several numbers (covers rotated meta keys).
    const metaOf = (node) => {
        if (Array.isArray(node) || !isObject(node)) return {};
        for (const key of ['meta', 'pagination']) {
            if (isObject(node[key])) return node[key];
        }
        for (const key of ['result', 'data']) {
            if (isObject(node[key])) {
                const inner = metaOf(node[key]);
                if (Object.keys(inner).length > 0) return inner;
            }
        }
        for (const v of Object.values(node)) {
            if (!isObject(v)) continue;
            const vals = Object.values(v);
            const bools = vals.filter((x) => typeof x === 'boolean').length;
            const nums = vals.filter((x) => typeof x === 'number').length;
            if (bools >= 1 || nums >= 2) return v;
        }
        return {};
    };
    const lastPageOf = (m, page) => {
        for (const k of Object.keys(m)) {
            if (/last/i.test(k) && typeof m[k] === 'number' && m[k] >= page) {
                return Math.floor(m[k]);
            }
        }
        let best = 0;
        for (const v of Object.values(m)) {
            if (typeof v === 'number' && isFinite(v) && v > page && v <= maxPages && v > best) {
                best = Math.floor(v);
            }
        }
        return best;
    };
    const shouldFetchMore = (meta, page, count) => {
        if (meta.hasNext === true) return true;
        if (meta.hasNext === false) return false;
        const last = lastPageOf(meta, page);
        if (last > page) return true;
        if (last > 0) return false;
        // Uninformative envelope (rotated keys): a full page suggests more.
        return count >= 100;
    };
    const containsId = (items, id) => items.some((it) =>
        isObject(it) && Object.values(it).some((v) => v === id || (typeof v === 'string' && Number(v) === id)));

    const absorb = (parsed) => {
        const items = itemsOf(parsed, 0);
        if (!items || items.length === 0) return 'empty';
        let added = 0;
        for (const it of items) {
            if (!isChapterItem(it)) continue;
            const key = JSON.stringify(it);
            if (!byId.has(key)) {
                byId.set(key, it);
                added++;
            }
        }
        return added > 0 ? 'added' : 'dup';
    };
    const armSettle = () => {
        if (settled || byId.size === 0) return;
        if (quietTimer) clearTimeout(quietTimer);
        quietTimer = setTimeout(() => finish(allItems()), 8000);
    };

    // Relaxed on purpose: the path prefix varies between deploys, but the
    // resource pair (`/manga/` + `chapters`, or any `/api/` chapters call)
    // is stable server-side. Threads/comments endpoints are explicitly
    // excluded so discussion payloads can never match.
    const isChaptersUrl = (url) => {
        const u = String(url || '');
        if (u.indexOf('chapters') === -1) return false;
        if (u.indexOf('/comments') !== -1) return false;
        if (u.indexOf('/threads/') !== -1) return false;
        return u.indexOf('/manga/') !== -1 || u.indexOf('/api/') !== -1;
    };
    const noteRequest = (url) => {
        requestLog.push(String(url || ''));
        if (requestLog.length > 400) requestLog.splice(0, requestLog.length - 400);
    };
    const absorbText = (text) => {
        try {
            if (checkChallenge(0, text)) return;
            const parsed = JSON.parse(text);
            noteEncrypted(parsed);
            if (absorb(parsed) === 'added' && probeDone) armSettle();
        } catch (e) {}
    };
    // WAF challenge fast-reject: a 403/503 (or any body mentioning the
    // marker) carrying `{"error":"captcha_required","challenge":"..."}` is
    // rejected immediately instead of waiting out the 30s grace timer.
    const checkChallenge = (status, text) => {
        try {
            const statusBlocked = status === 403 || status === 503;
            const bodySaysCaptcha = typeof text === 'string' &&
                text.indexOf('captcha_required') !== -1;
            if (!statusBlocked && !bodySaysCaptcha) return false;
            const parsed = typeof text === 'string' ? JSON.parse(text) : text;
            if (parsed && (parsed.error === 'captcha_required' ||
                typeof parsed.challenge === 'string')) {
                fail('CAPTCHA_REQUIRED:' + (parsed.challenge || '/@waf/challenge'));
                return true;
            }
        } catch (e) {}
        return false;
    };

    const originalFetch = window.fetch;
    if (typeof originalFetch === 'function') {
        window.fetch = function () {
            let url = '';
            try {
                url = (arguments[0] && arguments[0].url) || String(arguments[0] || '');
            } catch (e) {}
            noteRequest(url);
            return originalFetch.apply(this, arguments).then((response) => {
                try {
                    const status = response ? response.status : 0;
                    const rurl = (response && response.url) || url;
                    if (status === 403 || status === 503) {
                        response.clone().text().then((t) => checkChallenge(status, t)).catch(() => {});
                    }
                    if (isChaptersUrl(rurl)) {
                        response.clone().text().then(absorbText).catch(() => {});
                    }
                } catch (e) {}
                return response;
            });
        };
    }

    const originalOpen = XMLHttpRequest.prototype.open;
    const originalSend = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function (method, url) {
        try {
            this.__comixChaptersUrl = String(url || '');
        } catch (e) {}
        return originalOpen.apply(this, arguments);
    };
    XMLHttpRequest.prototype.send = function () {
        try {
            noteRequest(this.__comixChaptersUrl || '');
        } catch (e) {}
        this.addEventListener('load', function () {
            try {
                const status = this.status || 0;
                const data = this.response;
                if (status === 403 || status === 503) {
                    checkChallenge(status, data);
                }
                if (isChaptersUrl(this.__comixChaptersUrl || '')) {
                    if (typeof data === 'string') {
                        absorbText(data);
                    } else if (data !== null && typeof data === 'object') {
                        noteEncrypted(data);
                        if (absorb(data) === 'added' && probeDone) armSettle();
                    }
                }
            } catch (e) {}
        });
        return originalSend.apply(this, arguments);
    };

    // Encrypted signed responses (`{"e":"..."}`) carry no items at the
    // fetch/XHR layer — apicore decrypts them and parses the plaintext via
    // JSON.parse. So a chapters-URL encrypted response opens a short window
    // during which chapters-shaped JSON.parse results are captured. The
    // window (not blind capture) keeps unrelated SPA JSON from winning.
    let decryptWindowUntil = 0;
    const noteEncrypted = (parsed) => {
        try {
            if (!isObject(parsed)) return;
            const keys = Object.keys(parsed);
            if (keys.length === 1 && typeof parsed[keys[0]] === 'string' &&
                parsed[keys[0]].length > 64) {
                decryptWindowUntil = Date.now() + 15000;
            }
        } catch (e) {}
    };
    const absorbParsedLoose = (parsed) => {
        try {
            const items = itemsOf(parsed, 0);
            if (items && items.length > 0 && items.some(isChapterItem)) {
                if (absorb(parsed) === 'added' && probeDone) armSettle();
            }
        } catch (e) {}
    };

    if (!JSON.parse.__comixChaptersParseInstalled) {
        const originalParse = JSON.parse;
        const proxiedParse = new Proxy(originalParse, {
            apply(target, thisArg, args) {
                const parsed = Reflect.apply(target, thisArg, args);
                try {
                    if (!settled && Date.now() < decryptWindowUntil) {
                        absorbParsedLoose(parsed);
                    }
                } catch (e) {}
                return parsed;
            }
        });
        proxiedParse.__comixChaptersParseInstalled = true;
        JSON.parse = proxiedParse;
    }

    const timeoutAfter = (ms) => new Promise((_, reject) =>
        setTimeout(() => reject(new Error('probe timeout')), ms));
    const firedChapters = (mark) => {
        for (let i = mark; i < requestLog.length; i++) {
            if (requestLog[i].indexOf('chapters') !== -1) return true;
        }
        return false;
    };
    const looksChapters = (r) => {
        const items = itemsOf(r, 0);
        return !!items && items.length > 0 && items.some(isChapterItem);
    };
    // Behavioral probe: call every exported function with chapters-list
    // arguments and watch outgoing requests. Prioritizes functions whose
    // arity fits a `(id, params)` list call, probes in small concurrent
    // batches with a short per-call timeout (hanging exports must not stall
    // the scan — the live chapters export sits behind dozens of them), and
    // confirms batch hits sequentially since concurrent attribution is
    // ambiguous. Never inspects names or function source.
    const probeNamespaces = async (mod) => {
        const namespaces = [];
        try {
            for (const v of Object.values(mod)) {
                if ((v !== null && typeof v === 'object') || typeof v === 'function') namespaces.push(v);
            }
        } catch (e) {}
        if (namespaces.length === 0 && mod !== null &&
            (typeof mod === 'object' || typeof mod === 'function')) {
            namespaces.push(mod);
        }
        const seenFns = new Set();
        const prioritized = [];
        const deferred = [];
        for (const ns of namespaces) {
            let fns = [];
            try {
                fns = (typeof ns === 'function') ? [ns] : Object.values(ns).filter((v) => typeof v === 'function');
            } catch (e) {}
            const target = (typeof ns === 'object' && ns !== null) ? ns : null;
            for (const fn of fns) {
                if (seenFns.has(fn)) continue;
                seenFns.add(fn);
                const arity = (typeof fn.length === 'number') ? fn.length : 99;
                if (arity >= 1 && arity <= 3) prioritized.push({target, fn});
                else deferred.push({target, fn});
            }
        }
        const ordered = prioritized.concat(deferred).slice(0, 240);
        const argSets = [
            [mangaId, {page: 1, limit: 5, order: {number: 'desc'}}],
            [mangaId, {page: 1, limit: 5}],
            [mangaId, {page: '1', limit: '5'}],
        ];
        const deadline = Date.now() + 45000;
        const batchSize = 10;
        const isEncryptedEnvelope = (r) => {
            if (!isObject(r)) return false;
            const keys = Object.keys(r);
            return keys.length === 1 && typeof r[keys[0]] === 'string' &&
                r[keys[0]].length > 64;
        };
        const tryOne = async (cand, args, timeoutMs) => {
            const mark = requestLog.length;
            try {
                const result = await Promise.race([
                    Reflect.apply(cand.fn, cand.target, args),
                    timeoutAfter(timeoutMs),
                ]);
                // NEVER accept shape alone: the recommendations API also
                // returns item arrays. Only a candidate that actually fired
                // a `/chapters` request — and whose result is chapters (or
                // still-encrypted) — is the chapters API.
                if (!firedChapters(mark)) return null;
                if (looksChapters(result) || isEncryptedEnvelope(result)) {
                    return cand;
                }
            } catch (e) {}
            return null;
        };
        for (const args of argSets) {
            for (let i = 0; i < ordered.length; i += batchSize) {
                if (settled || Date.now() > deadline) return null;
                const batch = ordered.slice(i, i + batchSize);
                const hits = await Promise.all(batch.map((c) => tryOne(c, args, 1500)));
                for (let j = 0; j < batch.length; j++) {
                    if (settled || Date.now() > deadline) return null;
                    if (!hits[j]) continue;
                    // Sequential confirm: a batch hit may credit a sibling
                    // sharing requestLog, so re-verify THIS candidate fired.
                    // Never fall back to the batch hit itself.
                    const confirm = await tryOne(batch[j], args, 4000);
                    if (confirm) return confirm;
                }
            }
        }
        return null;
    };

    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    const textOf = (root, sel) => {
        try {
            const el = root.querySelector(sel);
            return ((el && el.textContent) || '').trim();
        } catch (e) {
            return '';
        }
    };
    const attrOf = (root, sel, attr) => {
        try {
            const el = root.querySelector(sel);
            return ((el && el.getAttribute(attr)) || '');
        } catch (e) {
            return '';
        }
    };
    // Primary collector: page-1 chapters are SSR-rendered in
    // `.mchap-list .mchap-item`, so the SPA often never fetches the
    // chapters API on initial load. Scrape the DOM and drive `.npager`
    // pagination by clicking the next-page button.
    const scrapeDomChapters = () => {
        const out = [];
        let items = [];
        try {
            items = Array.from(document.querySelectorAll(selItem));
        } catch (e) {
            return out;
        }
        for (const li of items) {
            try {
                const href = attrOf(li, selLink, 'href');
                if (!href) continue;
                const segs = href.split('?')[0].split('#')[0].split('/').filter((s) => s.length > 0);
                const lastSeg = segs.length > 0 ? segs[segs.length - 1] : '';
                const id = parseInt(lastSeg.split('-')[0], 10);
                if (!isFinite(id)) continue;
                const chText = textOf(li, selNumber).replace('Ch.', '').replace('Ch', '').trim();
                const number = parseFloat(chText);
                const name = textOf(li, selTitle);
                const createdAtFormatted = textOf(li, selDate);
                const groupName = textOf(li, selGroup);
                const groupHref = attrOf(li, selGroup, 'href');
                let groupId = 0;
                if (groupHref) {
                    const gsegs = groupHref.split('?')[0].split('#')[0].split('/').filter((s) => s.length > 0);
                    const gparsed = parseInt(gsegs.length > 0 ? gsegs[gsegs.length - 1] : '', 10);
                    if (isFinite(gparsed)) groupId = gparsed;
                }
                const votes = parseInt(textOf(li, selVotes).replace(/,/g, ''), 10);
                const item = {
                    id, url: href,
                    number: isFinite(number) ? number : 0, name,
                    votes: isFinite(votes) ? votes : 0, createdAtFormatted,
                };
                if (groupName) {
                    item.group = {name: groupName};
                    if (groupId) item.group.id = groupId;
                }
                out.push(item);
            } catch (e) {}
        }
        return out;
    };
    const firstDomHref = () => {
        try {
            const a = document.querySelector(selItem + ' ' + selLink);
            return (a && a.getAttribute('href')) || '';
        } catch (e) {
            return '';
        }
    };
    const collectDomChapters = async () => {
        // SSR renders page 1 immediately; allow briefly for SPA boot.
        let items = [];
        for (let i = 0; i < 100 && items.length === 0; i++) {
            items = scrapeDomChapters();
            if (items.length === 0) await sleep(50);
        }
        if (items.length === 0) return [];
        const seen = new Set();
        const all = [];
        const pushAll = (list) => {
            for (const it of list) {
                const key = String(it.id);
                if (seen.has(key)) continue;
                seen.add(key);
                all.push(it);
                if (latestChapterId !== null && latestChapterId !== undefined && it.id === latestChapterId) {
                    return false;
                }
            }
            return true;
        };
        if (!pushAll(items)) return all;
        let page = 1;
        while (page < maxPages) {
            let nextBtn = null;
            try {
                const btns = Array.from(document.querySelectorAll(selPagerButton));
                for (const b of btns) {
                    if (((b.textContent) || '').trim() === String(page + 1)) {
                        nextBtn = b;
                        break;
                    }
                }
            } catch (e) {}
            if (!nextBtn) break;
            const prevFirst = firstDomHref();
            try {
                nextBtn.click();
            } catch (e) {
                break;
            }
            let changed = false;
            for (let i = 0; i < 100; i++) {
                await sleep(50);
                try {
                    const active = document.querySelector(selPagerActive);
                    if (active && ((active.textContent) || '').trim() === String(page + 1)) {
                        changed = true;
                        break;
                    }
                } catch (e) {}
                if (firstDomHref() !== prevFirst) {
                    changed = true;
                    break;
                }
            }
            if (!changed) break;
            page++;
            const list = scrapeDomChapters();
            if (list.length === 0) break;
            if (!pushAll(list)) break;
        }
        return all;
    };

    (async () => {
        try {
            // DOM first: SSR + npager clicks need no API access at all.
            // Only fall back to behavioral probing when the DOM has
            // no chapters (avoids the probe scan entirely).
            const domItems = await collectDomChapters();
            if (domItems.length > 0) {
                absorb(domItems);
                const items = allItems();
                if (items.length > 0) {
                    finish(items);
                    return;
                }
            }
            let found = null;
            try {
                let mainUrl = mainScriptUrl;
                if (!mainUrl) {
                    const el = document.querySelector('script[type=module][src*="/dist/main-"]');
                    mainUrl = el ? el.src : '';
                }
                if (mainUrl) {
                    const mainResponse = await Promise.race([fetch(mainUrl), timeoutAfter(20000)]);
                    if (mainResponse && mainResponse.ok) {
                        const mainJavaScript = await mainResponse.text();
                        const match = mainJavaScript.match(
                            /from\\s*["']\\.\\/((?:env|apicore)-[^"']+\\.js)["']/
                        );
                        const environmentFile = match ? match[1] : null;
                        if (environmentFile) {
                            const importer = new Function('url', 'return import(url)');
                            const envModule = await Promise.race([
                                importer(new URL(environmentFile, mainUrl).href),
                                timeoutAfter(20000),
                            ]);
                            found = await probeNamespaces(envModule);
                        }
                    }
                }
            } catch (e) {
                found = null;
            }
            if (found) {
                let page = 1;
                let consecutiveEmpty = 0;
                while (page <= maxPages) {
                    let response = null;
                    try {
                        response = await Promise.race([
                            Reflect.apply(found.fn, found.target, [
                                mangaId,
                                {page, limit: 100, order: {number: 'desc'}},
                            ]),
                            timeoutAfter(20000),
                        ]);
                    } catch (e) {
                        break;
                    }
                    const items = itemsOf(response, 0);
                    if (!items || items.length === 0) {
                        consecutiveEmpty++;
                        if (consecutiveEmpty >= 2) break;
                        page++;
                        continue;
                    }
                    consecutiveEmpty = 0;
                    absorb(response);
                    if (latestChapterId !== null && latestChapterId !== undefined &&
                        containsId(items, latestChapterId)) break;
                    if (!shouldFetchMore(metaOf(response), page, items.length)) break;
                    page++;
                }
                const items = allItems();
                if (items.length > 0) {
                    finish(items);
                    return;
                }
            }
        } catch (e) {
            // Fall through to passive capture below.
        } finally {
            probeDone = true;
        }
        if (byId.size > 0) {
            armSettle();
        } else if (!settled) {
            if (quietTimer) clearTimeout(quietTimer);
            quietTimer = setTimeout(() => {
                if (byId.size > 0) finish(allItems());
                else fail('Could not capture chapters list for this title');
            }, 30000);
        }
    })();
    return null;
})();
''';

/// Reader pages capture script — rotation-proof hybrid.
///
/// Primary: URL-verified fetch/XHR hooks for the chapter pages API plus a
/// structural pages-shape check (image-URL items, optional base URL), so
/// obfuscated `apicore-*.js` renames can't break it. Fallback: the
/// `apicore-*.js` bundle is imported and its exports probed behaviorally —
/// each function is tried with the chapter id while outgoing requests are
/// watched; whatever hits the chapter pages endpoint (or returns a
/// pages-shaped envelope) supplies the payload. Posted as canonical
/// `{result:{pages:{baseUrl,items}}}` for `ChapterPagesResponse`.
/// A strict blind `JSON.parse` hook (base URL required) covers SSR shells
/// whose pages payload never crosses fetch/XHR.
String buildPageListScript({
  required String passPayloadName,
  String rejectName = r'$reject',
  String chapterIdJson = 'null',
  String mainScriptUrlJson = 'null',
  Map<String, String>? selectors,
}) =>
    '''
(function () {
    const payloadGuard = '__comixPagePayload';
    if (window[payloadGuard]) return null;
    window[payloadGuard] = true;
    if (window.__comixPagesInstalled) return null;
    window.__comixPagesInstalled = true;

    let chapterId = $chapterIdJson;
    const mainScriptUrl = $mainScriptUrlJson;
    const selPageContainer = ${_selectorJson(selectors, 'pageContainer', defaultReaderSelectors['pageContainer']!)};
    const selPageImage = ${_selectorJson(selectors, 'pageImage', defaultReaderSelectors['pageImage']!)};
    const selPageAttr = ${_selectorJson(selectors, 'pageAttr', defaultReaderSelectors['pageAttr']!)};
    const requestLog = [];
    let settled = false;
    const finish = (baseUrl, items) => {
        if (settled) return;
        settled = true;
        window.$passPayloadName(JSON.stringify({result: {pages: {baseUrl: baseUrl || '', items}}}));
    };
    const fail = (message) => {
        if (settled) return;
        settled = true;
        window.$rejectName(new Error(message));
    };
    // WAF challenge fast-reject: a 403/503 (or any body mentioning the
    // marker) carrying `{"error":"captcha_required","challenge":"..."}` is
    // rejected immediately instead of waiting out the probe scan.
    const checkChallenge = (status, text) => {
        try {
            const statusBlocked = status === 403 || status === 503;
            const bodySaysCaptcha = typeof text === 'string' &&
                text.indexOf('captcha_required') !== -1;
            if (!statusBlocked && !bodySaysCaptcha) return false;
            const parsed = typeof text === 'string' ? JSON.parse(text) : text;
            if (parsed && (parsed.error === 'captcha_required' ||
                typeof parsed.challenge === 'string')) {
                fail('CAPTCHA_REQUIRED:' + (parsed.challenge || '/@waf/challenge'));
                return true;
            }
        } catch (e) {}
        return false;
    };

    const isHttp = (v) => typeof v === 'string' && /^https?:\\/\\//.test(v);
    const isPageItem = (o) => o !== null && typeof o === 'object' && !Array.isArray(o) &&
        Object.values(o).some(isHttp);
    // Structural pages envelope: an object graph containing an array of
    // image-URL items plus the sibling base URL. `strict` (blind JSON.parse
    // path) additionally requires the base URL, which chapters/browse
    // payloads don't carry — that discriminator avoids wrong wins.
    const pagesOf = (node, depth, strict) => {
        if (node === null || node === undefined) return null;
        if (typeof node !== 'object' || (depth || 0) > 3) return null;
        if (Array.isArray(node)) {
            if (node.length === 0) return null;
            const pages = node.filter(isPageItem);
            if (pages.length === 0) return null;
            if (strict && !pages.every(isPageItem)) return null;
            return {baseUrl: '', items: strict ? node : pages};
        }
        const itemArrays = [];
        if (Array.isArray(node.items)) itemArrays.push(node.items);
        for (const v of Object.values(node)) {
            if (Array.isArray(v) && v.length > 0 && v.some(isPageItem) && itemArrays.indexOf(v) === -1) {
                itemArrays.push(v);
            }
        }
        for (const k of ['result', 'data', 'pages']) {
            if (node[k] !== null && typeof node[k] === 'object') {
                const inner = pagesOf(node[k], (depth || 0) + 1, strict);
                if (inner) return inner;
            }
        }
        if (itemArrays.length === 0) return null;
        let baseUrl = '';
        for (const k of Object.keys(node)) {
            if (/base/i.test(k) && isHttp(node[k])) {
                baseUrl = node[k];
                break;
            }
        }
        if (!baseUrl) {
            for (const v of Object.values(node)) {
                if (isHttp(v) && v.endsWith('/')) {
                    baseUrl = v;
                    break;
                }
            }
        }
        if (strict && !baseUrl) return null;
        const items = itemArrays[0];
        if (strict && !items.every(isPageItem)) return null;
        return {baseUrl, items: strict ? items : items.filter(isPageItem)};
    };
    const absorbStrict = (parsed) => {
        const found = pagesOf(parsed, 0, true);
        if (found && found.items.length > 0) finish(found.baseUrl, found.items);
    };
    const absorbLoose = (parsed) => {
        const found = pagesOf(parsed, 0, false);
        if (found && found.items.length > 0) finish(found.baseUrl, found.items);
    };

    try {
        const raw = document.querySelector('script#initial-data')?.textContent;
        const queries = raw && JSON.parse(raw).queries;
        if (queries) {
            for (const q of Object.values(queries)) absorbStrict(q);
            if (!chapterId) {
                try {
                    const parsed = JSON.parse(raw);
                    chapterId = chapterId || parsed?.read?.chapterId;
                } catch (e) {}
            }
        }
    } catch (e) {}
    if (settled) return null;

    const isPagesUrl = (url) => String(url || '').indexOf('/api/v1/chapters') !== -1;
    const noteRequest = (url) => {
        requestLog.push(String(url || ''));
        if (requestLog.length > 400) requestLog.splice(0, requestLog.length - 400);
    };
    const absorbText = (text, loose) => {
        try {
            if (checkChallenge(0, text)) return;
            if (loose) absorbLoose(JSON.parse(text));
            else absorbStrict(JSON.parse(text));
        } catch (e) {}
    };

    const originalFetch = window.fetch;
    if (typeof originalFetch === 'function') {
        window.fetch = function () {
            let url = '';
            try {
                url = (arguments[0] && arguments[0].url) || String(arguments[0] || '');
            } catch (e) {}
            noteRequest(url);
            return originalFetch.apply(this, arguments).then((response) => {
                try {
                    const status = response ? response.status : 0;
                    if (status === 403 || status === 503) {
                        response.clone().text().then((t) => checkChallenge(status, t)).catch(() => {});
                    }
                    if (isPagesUrl(response ? response.url : url)) {
                        response.clone().text().then((t) => absorbText(t, true)).catch(() => {});
                    }
                } catch (e) {}
                return response;
            });
        };
    }

    const originalOpen = XMLHttpRequest.prototype.open;
    const originalSend = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function (method, url) {
        try {
            this.__comixPagesUrl = String(url || '');
        } catch (e) {}
        return originalOpen.apply(this, arguments);
    };
    XMLHttpRequest.prototype.send = function () {
        try {
            noteRequest(this.__comixPagesUrl || '');
        } catch (e) {}
        this.addEventListener('load', function () {
            try {
                const status = this.status || 0;
                const data = this.response;
                if (status === 403 || status === 503) {
                    checkChallenge(status, data);
                }
                if (isPagesUrl(this.__comixPagesUrl || '')) {
                    if (typeof data === 'string') absorbText(data, true);
                    else if (data !== null && typeof data === 'object') absorbLoose(data);
                }
            } catch (e) {}
        });
        return originalSend.apply(this, arguments);
    };

    if (!JSON.parse.__comixPageCaptureInstalled) {
        const originalParse = JSON.parse;
        const proxiedParse = new Proxy(originalParse, {
            apply(target, thisArg, args) {
                const parsed = Reflect.apply(target, thisArg, args);
                try {
                    if (!settled) absorbStrict(parsed);
                } catch (e) {}
                return parsed;
            }
        });
        proxiedParse.__comixPageCaptureInstalled = true;
        JSON.parse = proxiedParse;
    }

    const timeoutAfter = (ms) => new Promise((_, reject) =>
        setTimeout(() => reject(new Error('probe timeout')), ms));
    const firedPages = (mark) => {
        for (let i = mark; i < requestLog.length; i++) {
            if (requestLog[i].indexOf('/api/v1/chapters') !== -1) return true;
        }
        return false;
    };

    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    // Primary collector: reader pages render as `.rpage-page` divs with
    // lazy `img.rpage-page__img`. Scrolling each into view materializes
    // every `src` in milliseconds with no API access at all.
    const collectDomPages = async () => {
        let pages = [];
        for (let i = 0; i < 150 && pages.length === 0; i++) {
            try {
                pages = Array.from(document.querySelectorAll(selPageContainer));
            } catch (e) {
                pages = [];
            }
            if (pages.length === 0) await sleep(100);
        }
        if (pages.length === 0) return false;
        const byPage = new Map();
        const readVisible = () => {
            for (const p of pages) {
                try {
                    const key = (p.getAttribute(selPageAttr) || '').trim();
                    if (!key || byPage.has(key)) continue;
                    const img = p.querySelector(selPageImage);
                    const src = (img && img.getAttribute('src')) || '';
                    if (src) byPage.set(key, src);
                } catch (e) {}
            }
        };
        readVisible();
        // Bounded to two passes (forward + one retry): with a real
        // viewport each scroll materializes its image in ~ms, so a missing
        // page only needs a short settle wait, never a 30s loop.
        const scanPass = async () => {
            for (const p of pages) {
                if (settled) return;
                let key = '';
                try {
                    key = (p.getAttribute(selPageAttr) || '').trim();
                } catch (e) {}
                if (!key || byPage.has(key)) continue;
                try {
                    p.scrollIntoView({behavior: 'instant', block: 'center'});
                } catch (e) {}
                for (let i = 0; i < 8; i++) {
                    await sleep(20);
                    try {
                        const img = p.querySelector(selPageImage);
                        const src = (img && img.getAttribute('src')) || '';
                        if (src) {
                            byPage.set(key, src);
                            break;
                        }
                    } catch (e) {}
                }
            }
            readVisible();
        };
        await scanPass();
        if (byPage.size < pages.length && !settled) {
            try {
                pages = Array.from(document.querySelectorAll(selPageContainer));
            } catch (e) {}
            await scanPass();
        }
        if (byPage.size === 0) return false;
        const orderedKeys = Array.from(byPage.keys())
            .sort((a, b) => Number(a) - Number(b));
        finish('', orderedKeys.map((k) => ({url: byPage.get(k)})));
        return true;
    };

    (async () => {
        try {
            // DOM first: scrolling `.rpage-page` into view needs no API
            // access. Only probe apicore when the DOM has no pages.
            try {
                if (await collectDomPages()) return;
            } catch (e) {}
            if (settled) return;
            if (!chapterId) return;
            let mainUrl = mainScriptUrl;
            if (!mainUrl) {
                const scriptEl = document.querySelector('script[type=module][src*="/dist/main-"]');
                mainUrl = scriptEl ? scriptEl.src : '';
            }
            if (!mainUrl) return;
            const mainResponse = await Promise.race([fetch(mainUrl), timeoutAfter(20000)]);
            if (!mainResponse || !mainResponse.ok) return;
            const mainJavaScript = await mainResponse.text();
            const match = mainJavaScript.match(
                /from\\s*["']\\.\\/((?:env|apicore)-[^"']+\\.js)["']/
            );
            const environmentFile = match ? match[1] : null;
            if (!environmentFile) return;
            const importer = new Function('url', 'return import(url)');
            const envModule = await Promise.race([
                importer(new URL(environmentFile, mainUrl).href),
                timeoutAfter(20000),
            ]);
            const seenFns = new Set();
            const prioritized = [];
            const deferred = [];
            for (const ns of namespaces) {
                let fns = [];
                try {
                    fns = (typeof ns === 'function') ? [ns] : Object.values(ns).filter((v) => typeof v === 'function');
                } catch (e) {}
                const target = (typeof ns === 'object' && ns !== null) ? ns : null;
                for (const fn of fns) {
                    if (seenFns.has(fn)) continue;
                    seenFns.add(fn);
                    const arity = (typeof fn.length === 'number') ? fn.length : 99;
                    if (arity >= 1 && arity <= 2) prioritized.push({target, fn});
                    else deferred.push({target, fn});
                }
            }
            const ordered = prioritized.concat(deferred).slice(0, 240);
            const variants = [chapterId];
            try {
                const n = Number(chapterId);
                if (isFinite(n)) variants.push(n, String(n));
            } catch (e) {}
            const deadline = Date.now() + 45000;
            const batchSize = 10;
            const tryPageFn = async (cand, variant, timeoutMs) => {
                const mark = requestLog.length;
                try {
                    const result = await Promise.race([
                        Reflect.apply(cand.fn, cand.target, [variant]),
                        timeoutAfter(timeoutMs),
                    ]);
                    // Require `/chapters/` URL proof: shape alone also matches
                    // unrelated item arrays, and a blind win here would post
                    // manga payloads as reader pages.
                    if (!firedPages(mark)) return null;
                    const found = pagesOf(result, 0, false);
                    if (found && found.items.length > 0) {
                        return {cand, found, result};
                    }
                    return {cand, found: null, result};
                } catch (e) {}
                return null;
            };
            for (const variant of variants) {
                for (let i = 0; i < ordered.length; i += batchSize) {
                    if (settled || Date.now() > deadline) return;
                    const batch = ordered.slice(i, i + batchSize);
                    const hits = await Promise.all(batch.map((c) => tryPageFn(c, variant, 1500)));
                    for (let j = 0; j < batch.length; j++) {
                        if (!hits[j] || settled || Date.now() > deadline) continue;
                        const confirm = await tryPageFn(batch[j], variant, 4000);
                        const win = confirm || hits[j];
                        if (win.found && win.found.items.length > 0) {
                            finish(win.found.baseUrl, win.found.items);
                        } else if (win.result !== null && typeof win.result === 'object') {
                            absorbLoose(win.result);
                        }
                        if (settled) return;
                    }
                }
                if (settled) return;
            }
        } catch (e) {
            // Passive hooks remain active if active fetch fails.
        } finally {
            // Nothing captured and nothing still running: fail fast after a
            // brief grace period for late fetch/XHR captures instead of
            // hanging until the 120s native WebView timeout.
            if (!settled) {
                setTimeout(() => {
                    if (!settled) {
                        fail('Could not capture reader pages for this chapter');
                    }
                }, 5000);
            }
        }
    })();

    return null;
})();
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

  ComixCipher? get cipher => _cipher;
  bool get hasCipher => _cipher != null;

  void resetCipher() => _cipher = null;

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

    final capture = WebViewCapture.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
    );
    final material = capture.material;
    if (material != null && material.isValid) {
      _cipher = ComixCipher(material);
      _logger.i('comix: cipher material captured, Tier-1 unlocked');
    }
    return capture.payload;
  }
}
