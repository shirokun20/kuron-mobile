part of 'webview_proxy_engine.dart';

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
    const keyHolders = window.__comixKeyHolders = new Set();
    const originalDefineProperty = Object.defineProperty;
    Object.defineProperty = new Proxy(originalDefineProperty, {
        apply(define, self, args) {
            const holder = Reflect.apply(define, self, args);
            try {
                if (holder && typeof holder === 'object') keyHolders.add(holder);
            } catch (e) {}
            return holder;
        },
    });
    const findSiteKey = () => {
        for (const holder of keyHolders) {
            let names = [];
            try {
                names = Object.getOwnPropertyNames(holder);
            } catch (e) {
                continue;
            }
            for (const name of names) {
                try {
                    const value = holder[name];
                    if (
                        !value ||
                        typeof value !== 'object' ||
                        typeof value.kid !== 'string' ||
                        typeof value.material !== 'function'
                    ) {
                        continue;
                    }
                    const material = value.material();
                    if (material && material.length === 1088) {
                        return { kid: value.kid, material: Array.from(material) };
                    }
                } catch (e) {
                    continue;
                }
            }
        }
        return null;
    };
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
        const siteKey = findSiteKey();
        window.$bridgeName.post(JSON.stringify({ payload, material, siteKey }));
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
/// `?keyword=` and `/search/{kw}` styles). When [rejectName] is supplied,
/// `captcha_required` JSON payloads reject immediately and persistent
/// 403/5xx responses on the target API reject after a bounded count.
String buildBrowseScript({
  required String passPayloadName,
  String? rejectName,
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
    const canReject = ${rejectName != null};
    let settled = false;
    let targetErrorCount = 0;
    const maxTargetErrors = 2;
    const fail = (message) => {
        if (!canReject || settled || window[payloadKey]) return;
        settled = true;
        ${rejectName != null ? "if (typeof window.$rejectName === 'function') window.$rejectName(new Error(message));" : ''}
    };
    const checkChallenge = (status, text) => {
        if (!canReject) return false;
        try {
            const statusBlocked = status === 403 || status === 503;
            const bodySaysCaptcha = typeof text === 'string' &&
                text.indexOf('captcha_required') !== -1;
            const objSaysCaptcha = text && typeof text === 'object' &&
                (text.error === 'captcha_required' ||
                    text.code === 'captcha_required' ||
                    typeof text.challenge === 'string');
            if (!statusBlocked && !bodySaysCaptcha && !objSaysCaptcha) return false;
            const parsed = typeof text === 'string' ? JSON.parse(text) : text;
            if (parsed && (parsed.error === 'captcha_required' ||
                parsed.code === 'captcha_required' ||
                typeof parsed.challenge === 'string')) {
                fail('CAPTCHA_REQUIRED:' + (parsed.challenge || '/@waf/challenge'));
                return true;
            }
        } catch (e) {}
        return false;
    };
    const recordTargetError = (status) => {
        if (!canReject) return false;
        if (status === 403 || status >= 500) {
            targetErrorCount++;
            if (targetErrorCount >= maxTargetErrors) {
                fail('HTTP_' + status + ':' + apiPathMarker);
            }
            return true;
        }
        return false;
    };
    const capture = (parsed, allowEmpty = false) => {
        if (settled) return false;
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
                settled = true;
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
                    const status = response && response.status || 0;
                    const url = response && response.url || '';
                    const matchesTarget = shouldCaptureUrl(url);
                    if (matchesTarget || status === 403 || status === 503) {
                        response.clone().text().then(text => {
                            if (checkChallenge(status, text)) return;
                            if (matchesTarget && recordTargetError(status)) return;
                            if (matchesTarget) captureText(text, url);
                        }).catch(() => {});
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
        if (!this.__comixBrowseLoadBound) {
            this.__comixBrowseLoadBound = true;
            this.addEventListener('load', function () {
                try {
                    const status = this.status || 0;
                    const url = this.__comixBrowseUrl || '';
                    const matchesTarget = shouldCaptureUrl(url);
                    if (!matchesTarget && status !== 403 && status !== 503) return;
                    const data = (this.response != null && typeof this.response === 'object') ? this.response : this.responseText;
                    if (status === 403 || status === 503 ||
                        (matchesTarget && typeof data === 'string' &&
                            data.indexOf('captcha_required') !== -1) ||
                        (matchesTarget && data && typeof data === 'object' &&
                            (data.error === 'captcha_required' ||
                                data.code === 'captcha_required' ||
                                typeof data.challenge === 'string'))) {
                        if (checkChallenge(status, data)) return;
                    }
                    if (matchesTarget && recordTargetError(status)) return;
                    if (!matchesTarget) return;
                    if (typeof data === 'string') {
                        captureText(data);
                    } else if (data && typeof data === 'object') {
                        capture(data, true);
                    }
                } catch (e) {}
            });
        }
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
  String? rejectName,
  String apiPathMarker = '',
  int? targetPage,
  String? targetLanguage,
  String renderedPayloadJs = '',
}) {
  final targetPageNum = targetPage ?? 1;
  final targetLang = (targetLanguage ?? '').trim().toLowerCase();
  final rejectMissingLangJs = rejectName != null
      ? "if (typeof window.$rejectName === 'function') window.$rejectName(new Error('Language option not available: ' + targetLanguage));"
      : '';
  final rejectTitleNotFoundJs = rejectName != null
      ? "if (typeof window.$rejectName === 'function') window.$rejectName(new Error('Title not found'));"
      : '';
  final isVolumesMarker = apiPathMarker.contains('volumes');
  final needsTimer =
      targetPageNum > 1 || isVolumesMarker || targetLang.isNotEmpty;
  final paginationTriggerJs = needsTimer
      ? '''
    let pageAttempts = 0;
    let totalAttempts = 0;
    let pageClickAttempts = 0;
    let nextClickAttempt = 0;
    let pageNavPending = false;
    let lastNavPage = null;
    let langAttempts = 0;
    let langOpenAttempts = 0;
    let langOptionsSeenAttempts = 0;
    let langClicked = false;
    let langWaitAfterClickAttempts = 0;
    let langBtnMissingAttempts = 0;
    let langMatched = false;
    const pageTimer = setInterval(() => {
        totalAttempts++;
        pageAttempts++;
        if (window[payloadKey]) {
            clearInterval(pageTimer);
            return;
        }
        if (totalAttempts > 200) {
            clearInterval(pageTimer);
            if (targetLanguage && targetLanguage !== 'all' && !langMatched) {
                $rejectMissingLangJs
            }
            return;
        }
        try {
            if (apiPathMarker.includes('volumes')) {
                const volTab = Array.from(document.querySelectorAll('.section-tabs__item'))
                    .find(el => el.textContent.trim().toLowerCase() === 'volumes');
                const isVolActive = volTab && (volTab.classList.contains('section-tabs__item--active') || volTab.getAttribute('aria-selected') === 'true');
                if (volTab && !isVolActive) {
                    pageAttempts = 0;
                    pageClickAttempts = 0;
                    nextClickAttempt = 0;
                    pageNavPending = false;
                    lastNavPage = null;
                    volTab.click();
                    return;
                }
            }
            if (targetLanguage && targetLanguage !== 'all') {
                const langBtn = document.querySelector('button[aria-label^="Language:"]');
                if (!langBtn) {
                    langMatched = false;
                    const h1Text = (document.querySelector('h1')?.textContent || '').trim().toLowerCase();
                    if (h1Text === 'title not found') {
                        clearInterval(pageTimer);
                        $rejectTitleNotFoundJs
                        return;
                    }
                    langBtnMissingAttempts++;
                    if (langBtnMissingAttempts >= 80) {
                        clearInterval(pageTimer);
                        $rejectMissingLangJs
                    }
                    return;
                }
                langBtnMissingAttempts = 0;
                const langNames = {
                    en: 'english', ja: 'japanese', ko: 'korean', zh: 'chinese',
                    es: 'spanish', 'es-la': 'spanish (la)', fr: 'french',
                    id: 'indonesian', 'pt-br': 'portuguese (br)', pt: 'portuguese',
                    de: 'german', it: 'italian', ru: 'russian', vi: 'vietnamese',
                    uk: 'ukrainian', ar: 'arabic', th: 'thai', pl: 'polish', tr: 'turkish'
                };
                const wantedName = langNames[targetLanguage] || targetLanguage;
                const currentLabel = (langBtn.getAttribute('aria-label') || '')
                    .toLowerCase()
                    .replace(/^language:\\s*/, '')
                    .trim();
                const labelMatches = targetLanguage === 'es-la'
                    ? currentLabel === 'spanish (la)' || currentLabel === 'spanish (latam)'
                    : currentLabel === wantedName;
                if (!labelMatches) {
                    langMatched = false;
                    if (langClicked) {
                        langWaitAfterClickAttempts++;
                        if (langWaitAfterClickAttempts >= 40) {
                            clearInterval(pageTimer);
                            $rejectMissingLangJs
                        }
                        return;
                    }
                    const dropdownRoot = langBtn.closest('.dropdown');
                    const options = Array.from(document.querySelectorAll(
                        '[role="listbox"] [role="option"], [role="listbox"] button, [role="listbox"] li, .dropdown__menu button, .dropdown__menu a, .dropdown__menu li, .dropdown__item, .dropdown__option'
                    )).concat(
                        dropdownRoot
                            ? Array.from(dropdownRoot.querySelectorAll('button:not(.dropdown__toggle), a, li, [role="option"]'))
                            : []
                    );
                    if (options.length) {
                        const match = options.find(opt => {
                            const txt = opt.textContent.trim().toLowerCase();
                            const flag = opt.querySelector('img.flag')?.getAttribute('src')?.match(/\\/([a-z]{2})\\.png/)?.[1];
                            const flagMap = {gb: 'en', us: 'en', jp: 'ja', kr: 'ko', cn: 'zh', mx: 'es-la', br: 'pt-br', vn: 'vi', ua: 'uk'};
                            const code = flag ? (flagMap[flag] || flag) : '';
                            return code === targetLanguage || txt === wantedName || (targetLanguage === 'es-la' && txt === 'spanish (latam)');
                        });
                        if (match) {
                            const preSel = apiPathMarker.includes('volumes')
                                ? '.chapters__panel a[href*="/volume/"], a.volume-card[href*="/volume/"]'
                                : '.chapters__list a.chapter__num[href]';
                            const preIds = Array.from(document.querySelectorAll(preSel)).map(el => {
                                try {
                                    const u = new URL(el.href, location.origin);
                                    return u.pathname.split('/')[4] || '';
                                } catch (e) {
                                    return '';
                                }
                            }).filter(Boolean);
                            if (preIds.length) window['__mfPreSwitchIds_' + payloadKey] = preIds;
                            langClicked = true;
                            match.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }));
                            return;
                        }
                        langOptionsSeenAttempts++;
                        if (langOptionsSeenAttempts >= 40) {
                            clearInterval(pageTimer);
                            $rejectMissingLangJs
                        }
                        return;
                    }
                    langAttempts++;
                    if (langAttempts >= 40) {
                        clearInterval(pageTimer);
                        $rejectMissingLangJs
                        return;
                    }
                    if (langBtn.getAttribute('aria-expanded') !== 'true' && langOpenAttempts < 12) {
                        langOpenAttempts++;
                        langBtn.click();
                    }
                    return;
                }
                if (!langMatched) {
                    langMatched = true;
                    pageAttempts = 0;
                    pageClickAttempts = 0;
                    nextClickAttempt = 0;
                    pageNavPending = false;
                    lastNavPage = null;
                }
            }
            const isLangReady = !targetLanguage || targetLanguage === 'all' || langMatched;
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
                const explicitCur = current ? Number(current.textContent) : NaN;
                const hasExplicitCurrent = Number.isFinite(explicitCur) && explicitCur > 0;
                const curNum = hasExplicitCurrent ? explicitCur : 1;
                if (hasExplicitCurrent && curNum === targetPage) {
                    clearInterval(pageTimer);
                    return;
                }
                if (pageNavPending && lastNavPage !== null && hasExplicitCurrent && curNum !== lastNavPage) {
                    pageNavPending = false;
                    lastNavPage = null;
                    pageAttempts = 0;
                }
                const next = Array.from(chapterButtons).find(
                    button => Number(button.textContent) === targetPage);
                if (next && !next.disabled) {
                    if (pageClickAttempts < 5 && pageAttempts >= nextClickAttempt) {
                        pageClickAttempts++;
                        nextClickAttempt = pageAttempts + 8;
                        pageNavPending = true;
                        lastNavPage = curNum;
                        next.click();
                    }
                    return;
                }
                const arrowSel = curNum < targetPage
                    ? 'button[aria-label="Next page"]'
                    : 'button[aria-label="Previous page"]';
                const arrowBtn = document.querySelector('.chapters ' + arrowSel) ||
                    document.querySelector(arrowSel);
                if (arrowBtn && !arrowBtn.disabled) {
                    pageNavPending = true;
                    lastNavPage = curNum;
                    arrowBtn.click();
                    return;
                }
                if (isLangReady && curNum < targetPage && (!arrowBtn || arrowBtn.disabled) && !pageNavPending && pageAttempts >= 20) {
                    clearInterval(pageTimer);
                    window[payloadKey] = JSON.stringify({data: []});
                    window.$passPayloadName(window[payloadKey]);
                }
                return;
            }
            const hasList = Boolean(document.querySelector('.chapters__list a.chapter__num[href], a.volume-card[href*="/volume/"], a[href*="/volume/"]'));
            if (isLangReady && hasList && !pageNavPending && pageAttempts >= 20) {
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

    const isLanguageMatch = rawUrl => {
        if (!targetLanguage || targetLanguage === 'all' || !rawUrl) return true;
        try {
            const u = new URL(rawUrl, window.location.origin);
            const lang = u.searchParams.get('language');
            if (lang) return lang.toLowerCase() === targetLanguage;
            // MangaFire omits `language=` only for its default English request;
            // never accept a language-less (possibly late in-flight) response
            // when another language lane was requested.
            return targetLanguage === 'en';
        } catch (e) {
            return false;
        }
    };

    const capture = (parsed, rawUrl) => {
        try {
            if (window[payloadKey]) return true;
            let ok = false;
            try { ok = ($captureTestJs); } catch (e) { ok = false; }
            if (ok && isPageMatch(parsed, rawUrl) && isLanguageMatch(rawUrl)) {
                delete window['__mfPreSwitchIds_' + payloadKey];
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
