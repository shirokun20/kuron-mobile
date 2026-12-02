import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_special/src/webview_proxy/webview_proxy_engine.dart';

// Phase-1 feedback loop for: "mangafire home -> Unknown Error
// (WEBVIEW_PROXY, Timed out waiting for WebView)".
//
// Captured 2026-09-27: every mangafire route returns the same ~3KB React
// SPA shell with NO script#initial-data and a single JS bundle host
// (s.mfcdn.nl). So Tier-2 scrape can never work and Tier-3 MUST boot the
// SPA (bundle host allowed) and capture /api/titles traffic (not the
// comix /api/v1/manga gate).
void main() {
  /// Mirrors ProxyWebViewHandler.shouldInterceptRequest allow matching.
  bool covers(List<String> allowed, String host) => allowed.any(
    (entry) => entry.startsWith('.')
        ? host == entry.substring(1) || host.endsWith(entry)
        : host == entry,
  );

  List<String> shellSubresourceHosts(String html) {
    final hosts = <String>{};
    for (final m in RegExp(
      r'''(?:src|href)="https://([^"/]+)/''',
    ).allMatches(html)) {
      hosts.add(m.group(1)!);
    }
    return hosts.toList();
  }

  test('mangafire SPA shell boots: bundle hosts are allowlisted', () {
    final hosts = shellSubresourceHosts(_mangafireShell);
    expect(hosts, isNotEmpty);
    for (final host in hosts) {
      expect(
        covers(mangafireAllowedHosts, host),
        isTrue,
        reason: 'bundle host $host blocked -> SPA never boots -> timeout',
      );
    }
  });

  test('browse capture watches the mangafire titles API', () {
    final script = buildBrowseScript(
      passPayloadName: 'passC',
      expectedKeywordJson: '""',
      apiPathMarker: '/api/titles',
    );
    expect(script, contains('/api/titles'));
    expect(script, isNot(contains('/api/v1/manga')));
  });

  test('v2 browse reads rendered cards for the requested page', () async {
    final script = buildBrowseScript(
      passPayloadName: 'passC',
      expectedKeywordJson: '"one piece"',
      apiPathMarker: '/api/v2/titles',
      targetPage: 2,
      urlFragment: 'relevance',
    );
    final result = await Process.run('node', [
      '-e',
      '''
global.window = global;
global.location = new URL('https://mangafire.to/browse?page=2&keyword=one+piece&sort=relevance:desc');
global.XMLHttpRequest = class {};
const card = {
  href: 'https://mangafire.to/title/example-one-piece',
  querySelector: selector => selector === '.manga-row__title'
    ? {textContent: 'One Piece'} : {getAttribute: () => 'https://s.mfcdn.nl/cover.jpg'},
};
let activePage = '1';
global.document = {
  querySelector: selector => {
    if (selector.includes('pagination__page')) return {textContent: activePage};
    if (selector.includes('Next page')) return {disabled: false};
    return null;
  },
  querySelectorAll: selector => selector.includes('.manga-list') ? [card] : [],
};
let received;
global.passC = payload => { received = JSON.parse(payload); };
const poll = () => { $script };
poll();
if (received) throw Error('captured wrong page');
activePage = '2';
poll();
const item = received?.result?.data[0];
if (item?.id !== 'example' || item?.title !== 'One Piece' ||
    item?.url !== '/title/example-one-piece' || !received.result.meta.hasNext) {
  throw Error('missing rendered listing or pagination');
}
''',
    ]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
  });

  test('comix gate unchanged by default', () {
    final script = buildBrowseScript(
      passPayloadName: 'passC',
      expectedKeywordJson: '""',
    );
    expect(script, contains('/api/v1/manga'));
  });

  test('keyworded browse must not blindly capture items from JSON.parse', () {
    final script = buildBrowseScript(
      passPayloadName: 'passC',
      expectedKeywordJson: '"the honor student"',
      apiPathMarker: '/api/titles',
    );
    // JSON.parse proxy must not race unrelated SPA payloads; only URL-gated
    // fetch/XHR hooks may capture when a keyword is expected.
    expect(
      script,
      isNot(
        contains(
          'else if (parsed && (Array.isArray(parsed.items) || (parsed.result && Array.isArray(parsed.result.items)))) {\n                capture(parsed, true);',
        ),
      ),
    );
    expect(script, contains('rely on fetch/XHR hooks'));
  });

  test('Tier-2 scrape of mangafire shell is null (Tier-3 required)', () {
    expect(_mangafireShell.contains('id="initial-data"'), isFalse);
  });

  test('browse capture keyword matching is case-insensitive', () {
    final script = buildBrowseScript(
      passPayloadName: 'passC',
      expectedKeywordJson: '"The Honor Student"',
      apiPathMarker: '/api/titles',
    );
    expect(script, contains("const kw = expectedKeyword.toLowerCase();"));
    expect(script, contains("const rawLower = raw.toLowerCase();"));
    expect(script, contains("const decodedLower = decoded.toLowerCase();"));
    expect(script, contains("decodedLower.includes(kw)"));
    expect(script, contains("rawLower.includes(kw.replace(/ /g, '+'))"));
    expect(
      script,
      contains("rawLower.includes(encodeURIComponent(kw).toLowerCase())"),
    );
  });
}

// Captured https://mangafire.to/ (3024 bytes, structure only).
const _mangafireShell = '''
<!doctype html>
<html lang="en">
<head>
<meta charset="UTF-8" />
<link rel="icon" type="image/x-icon" href="https://s.mfcdn.nl/favicon.ico" />
<script type="module" crossorigin src="https://s.mfcdn.nl/build/mf/assets/main-tlfroa-CFNRJhF7.js"></script>
<link rel="stylesheet" crossorigin href="https://s.mfcdn.nl/build/mf/assets/main-tlfroa-C5Ac0ix7.css">
</head>
<body>
<div id="root"></div>
</body>
</html>
''';
