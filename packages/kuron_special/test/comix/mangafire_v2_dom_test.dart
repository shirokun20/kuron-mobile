import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_special/src/webview_proxy/webview_proxy_engine.dart';

void main() {
  Future<Map<String, dynamic>> runScenario({
    required String scenario,
    required String script,
  }) async {
    final harness = File(
      'packages/kuron_special/test/comix/fixtures/mangafire_v2_dom_harness.js',
    );
    expect(harness.existsSync(), isTrue, reason: 'harness missing');
    final dir = await Directory.systemTemp.createTemp('mf_v2_dom');
    final scriptFile = File('${dir.path}/script.js');
    await scriptFile.writeAsString(script);
    try {
      final result = await Process.run('node', [
        harness.path,
        scriptFile.path,
        scenario,
      ]);
      expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
      return jsonDecode(result.stdout as String) as Map<String, dynamic>;
    } finally {
      await dir.delete(recursive: true);
    }
  }

  test(
    'detail DOM extracts genres with ids, has_volumes, and languages',
    () async {
      final script = buildApiCaptureScript(
        payloadKey: '__mfDetailPayload',
        passPayloadName: 'passPayload',
        captureTestJs:
            'parsed && parsed.data && (parsed.data.hid || parsed.data.id)',
        apiPathMarker: '/api/v2/titles/',
        renderedPayloadJs: mangaFireRenderedDetailJs,
      );
      final out = await runScenario(scenario: 'detail_dom', script: script);
      expect(out['captured'], isTrue);
      final data =
          (out['payload'] as Map<String, dynamic>)['data']
              as Map<String, dynamic>;
      expect(data['id'], 'w1q37');
      expect(data['has_volumes'], isTrue);
      expect(data['authors'], ['Author A']);
      expect(data['genres'], [
        {'id': 26, 'name': 'Romance'},
        {'id': 7, 'name': 'Ecchi'},
      ]);
      expect(data['languages'], containsAll(['en', 'ja', 'es-la']));
      expect(data['languages'], isNot(contains('mx')));
    },
  );

  test(
    'detail DOM sets has_volumes false when Volumes tab is absent',
    () async {
      final script = buildApiCaptureScript(
        payloadKey: '__mfDetailPayload',
        passPayloadName: 'passPayload',
        captureTestJs:
            'parsed && parsed.data && (parsed.data.hid || parsed.data.id)',
        apiPathMarker: '/api/v2/titles/',
        renderedPayloadJs: mangaFireRenderedDetailJs,
      );
      final out = await runScenario(
        scenario: 'detail_dom_no_volumes',
        script: script,
      );
      expect(out['captured'], isTrue);
      final data =
          (out['payload'] as Map<String, dynamic>)['data']
              as Map<String, dynamic>;
      expect(data['has_volumes'], isFalse);
    },
  );

  test(
    'chapter pagination past page 5 clicks Next page and captures page 6',
    () async {
      final script = buildApiCaptureScript(
        payloadKey: '__mfChaptersPayload_p6',
        passPayloadName: 'passPayload',
        captureTestJs:
            'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
        apiPathMarker: '/chapters',
        targetPage: 6,
        renderedPayloadJs: mangaFireRenderedChaptersJs,
      );
      final out = await runScenario(
        scenario: 'chapter_pagination_past_5',
        script: script,
      );
      expect(out['captured'], isTrue);
      expect(out['currentPage'], 6);
      expect(out['nextPageClicks'], greaterThan(0));
      final data =
          (out['payload'] as Map<String, dynamic>)['data'] as List<dynamic>;
      final ch = data.single as Map<String, dynamic>;
      expect(ch['id'], 'ch_p6');
      expect(ch['language'], 'es-la');
      expect(ch['name'], 'Direct Confrontation…!?');
    },
  );

  test(
    'volumes tab switch and DOM pagination captures page 2 volume',
    () async {
      final script = buildApiCaptureScript(
        payloadKey: '__mfVolumesPayload_p2',
        passPayloadName: 'passPayload',
        captureTestJs:
            'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
        apiPathMarker: '/volumes',
        targetPage: 2,
        renderedPayloadJs: mangaFireRenderedVolumesJs,
      );
      final out = await runScenario(
        scenario: 'volumes_tab_and_dom',
        script: script,
      );
      expect(out['captured'], isTrue);
      expect(out['activeTab'], 'Volumes');
      expect(out['volumeTabClicks'], 1);
      expect(out['currentPage'], 2);
      final data =
          (out['payload'] as Map<String, dynamic>)['data'] as List<dynamic>;
      final first = data.single as Map<String, dynamic>;
      expect(first['id'], 'abc123');
      expect(first['number'], 87);
    },
  );

  test(
    'volumes tab switches language to es-la and waits before capturing',
    () async {
      final script = buildApiCaptureScript(
        payloadKey: '__mfVolumesPayload',
        passPayloadName: 'passPayload',
        captureTestJs:
            'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
        apiPathMarker: '/volumes',
        targetPage: 1,
        targetLanguage: 'es-la',
        renderedPayloadJs: mangaFireRenderedVolumesJs,
      );
      final out = await runScenario(
        scenario: 'volumes_lang_switch',
        script: script,
      );
      expect(out['captured'], isTrue);
      expect(out['activeTab'], 'Volumes');
      expect(out['selectedLanguageLabel'], 'Spanish (LATAM)');
      expect(out['optionClickCalls'], 0);
      expect(out['mousedownEvents'], [
        {'text': 'Spanish (LATAM)', 'bubbles': true, 'cancelable': true},
      ]);
      final data =
          (out['payload'] as Map<String, dynamic>)['data'] as List<dynamic>;
      final first = data.single as Map<String, dynamic>;
      expect(first['id'], '66vrv');
      expect(first['number'], 6);
    },
  );

  test('volumes DOM never captures wrong language after 24+ ticks', () async {
    final script = buildApiCaptureScript(
      payloadKey: '__mfVolumesPayload',
      passPayloadName: 'passPayload',
      captureTestJs:
          'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
      apiPathMarker: '/volumes',
      targetPage: 1,
      targetLanguage: 'es-la',
      renderedPayloadJs: mangaFireRenderedVolumesJs,
    );
    final out = await runScenario(
      scenario: 'volumes_lang_never_changes',
      script: script,
    );
    expect(out['captured'], isFalse);
    expect(out['payload'], isNull);
  });

  test('api capture script rejects wrong-language fetch and accepts matching language', () async {
    final script = buildApiCaptureScript(
      payloadKey: '__mfVolumesPayload_langGate',
      passPayloadName: 'passPayload',
      captureTestJs:
          'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
      apiPathMarker: '/volumes',
      targetPage: 1,
      targetLanguage: 'es-la',
    );
    final dir = await Directory.systemTemp.createTemp('mf_lang_gate');
    final scriptFile = File('${dir.path}/script.js');
    await scriptFile.writeAsString(script);
    final runnerFile = File('${dir.path}/run.js');
    await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let captured = [];
const sandbox = {
  URL,
  console,
  location: { origin: 'https://mangafire.to' },
  document: {
    querySelector: (s) =>
      s === 'button[aria-label^="Language:"]'
        ? { getAttribute: () => 'Language: Spanish (LATAM)' }
        : null,
    querySelectorAll: () => [],
  },
  setInterval: () => 1,
  clearInterval: () => {},
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to' },
    XMLHttpRequest: function () {},
    fetch: async (url) => ({
      url,
      clone: () => ({
        text: async () =>
          url.includes('es-la')
            ? JSON.stringify({ data: [{ id: '66vrv', number: 6 }] })
            : JSON.stringify({ data: [{ id: 'wrong_en', number: 99 }] }),
      }),
    }),
    passPayload: (raw) => captured.push(JSON.parse(raw)),
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
vm.runInContext(script, sandbox);
(async () => {
  await sandbox.window.fetch('https://mangafire.to/api/v2/titles/w1q37/volumes?order=desc&page=1');
  await sandbox.window.fetch('https://mangafire.to/api/v2/titles/w1q37/volumes?language=en&order=desc&page=1');
  await new Promise((r) => setTimeout(r, 10));
  const afterWrong = captured.length;
  await sandbox.window.fetch('https://mangafire.to/api/v2/titles/w1q37/volumes?language=es-la&order=desc&page=1');
  await new Promise((r) => setTimeout(r, 10));
  console.log(JSON.stringify({ afterWrong, captured }));
})();
''');
    try {
      final result = await Process.run('node', [
        runnerFile.path,
        scriptFile.path,
      ]);
      expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
      final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(out['afterWrong'], 0);
      final captured = out['captured'] as List<dynamic>;
      expect(captured, hasLength(1));
      final data =
          (captured.single as Map<String, dynamic>)['data'] as List<dynamic>;
      expect((data.single as Map<String, dynamic>)['id'], '66vrv');
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('volumes DOM rejects es target when label is Spanish (LATAM)', () async {
    final script = buildApiCaptureScript(
      payloadKey: '__mfVolumesPayload_esVsLatam',
      passPayloadName: 'passPayload',
      captureTestJs:
          'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
      apiPathMarker: '/volumes',
      targetPage: 1,
      targetLanguage: 'es',
      renderedPayloadJs: mangaFireRenderedVolumesJs,
    );
    final dir = await Directory.systemTemp.createTemp('mf_es_vs_latam');
    final scriptFile = File('${dir.path}/script.js');
    await scriptFile.writeAsString(script);
    final runnerFile = File('${dir.path}/run.js');
    await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let captured = false;
const sandbox = {
  URL,
  console,
  location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
  document: {
    querySelector: (s) =>
      s === 'button[aria-label^="Language:"]'
        ? { getAttribute: () => 'Language: Spanish (LATAM)' }
        : null,
    querySelectorAll: (s) =>
      s.includes('volume-card')
        ? [
            {
              href: 'https://mangafire.to/title/w1q37/volume/66vrv',
              textContent: 'Vol 6',
              querySelector: () => null,
            },
          ]
        : [],
  },
  setInterval: () => 1,
  clearInterval: () => {},
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: () => { captured = true; },
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
vm.runInContext(script, sandbox);
console.log(JSON.stringify({ captured }));
''');
    try {
      final result = await Process.run('node', [
        runnerFile.path,
        scriptFile.path,
      ]);
      expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
      final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(out['captured'], isFalse);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test(
    'pagination trigger selects exact es option over earlier Spanish (LATAM)',
    () async {
      final script = buildApiCaptureScript(
        payloadKey: '__mfExactEsOption',
        passPayloadName: 'passPayload',
        captureTestJs:
            'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
        apiPathMarker: '/volumes',
        targetPage: 2,
        targetLanguage: 'es',
      );
      final dir = await Directory.systemTemp.createTemp('mf_exact_es');
      final scriptFile = File('${dir.path}/script.js');
      await scriptFile.writeAsString(script);
      final runnerFile = File('${dir.path}/run.js');
      await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
const clicked = [];
const intervals = [];
const langBtn = {
  closest: () => null,
  getAttribute: (k) => (k === 'aria-label' ? 'Language: English' : 'true'),
  click: () => clicked.push('open'),
};
const options = [
  {
    textContent: 'Spanish (LATAM)',
    querySelector: () => null,
    dispatchEvent: (e) => { if (e && e.type === 'mousedown') clicked.push('latam'); },
  },
  {
    textContent: 'Spanish',
    querySelector: () => null,
    dispatchEvent: (e) => { if (e && e.type === 'mousedown') clicked.push('es'); },
  },
];
const sandbox = {
  URL,
  console,
  MouseEvent: function (type, init) {
    this.type = type;
    Object.assign(this, init);
  },
  location: { origin: 'https://mangafire.to' },
  document: {
    querySelector: (s) => {
      if (s === 'button[aria-label^="Language:"]') return langBtn;
      if (s.includes('volume')) return { href: 'https://mangafire.to/title/w1q37/volume/en1' };
      return null;
    },
    querySelectorAll: (s) => (s.includes('[role="option"]') ? options : []),
  },
  setInterval: (fn) => {
    intervals.push(fn);
    return intervals.length;
  },
  clearInterval: () => {},
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: () => {},
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
vm.runInContext(script, sandbox);
intervals.forEach((fn) => fn());
console.log(JSON.stringify({ clicked }));
''');
      try {
        final result = await Process.run('node', [
          runnerFile.path,
          scriptFile.path,
        ]);
        expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
        final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
        expect(out['clicked'], ['es']);
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );

  test(
    'page 2 does not settle empty after 12 failed language switch attempts',
    () async {
      final script = buildApiCaptureScript(
        payloadKey: '__mfPage2LangGuard',
        passPayloadName: 'passPayload',
        captureTestJs:
            'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
        apiPathMarker: '/volumes',
        targetPage: 2,
        targetLanguage: 'es-la',
      );
      final dir = await Directory.systemTemp.createTemp('mf_p2_lang_guard');
      final scriptFile = File('${dir.path}/script.js');
      await scriptFile.writeAsString(script);
      final runnerFile = File('${dir.path}/run.js');
      await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let captured = false;
let langClicks = 0;
const intervals = [];
const langBtn = {
  closest: () => null,
  getAttribute: (k) => (k === 'aria-label' ? 'Language: English' : 'false'),
  click: () => { langClicks++; },
};
const sandbox = {
  URL,
  console,
  location: { origin: 'https://mangafire.to' },
  document: {
    querySelector: (s) => {
      if (s === 'button[aria-label^="Language:"]') return langBtn;
      if (s.includes('volume')) return { href: 'https://mangafire.to/title/w1q37/volume/en1' };
      return null;
    },
    querySelectorAll: (s) =>
      s.includes('volume-card')
        ? [{ href: 'https://mangafire.to/title/w1q37/volume/en1' }]
        : [],
  },
  setInterval: (fn) => {
    intervals.push(fn);
    return intervals.length;
  },
  clearInterval: () => {},
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: () => { captured = true; },
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
vm.runInContext(script, sandbox);
for (let i = 0; i < 20; i++) intervals.forEach((fn) => fn());
console.log(JSON.stringify({ captured, langClicks }));
''');
      try {
        final result = await Process.run('node', [
          runnerFile.path,
          scriptFile.path,
        ]);
        expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
        final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
        expect(out['captured'], isFalse);
        expect(out['langClicks'], 12);
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );

  test('volumes dropdown waits past 12 ticks for slow options and switches language', () async {
    final script = buildApiCaptureScript(
      payloadKey: '__mfSlowDropdownPayload',
      passPayloadName: 'passPayload',
      rejectName: 'rejectPayload',
      captureTestJs:
          'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
      apiPathMarker: '/volumes',
      targetPage: 1,
      targetLanguage: 'es-la',
      renderedPayloadJs: mangaFireRenderedVolumesJs,
    );
    final dir = await Directory.systemTemp.createTemp('mf_slow_dropdown');
    final scriptFile = File('${dir.path}/script.js');
    await scriptFile.writeAsString(script);
    final runnerFile = File('${dir.path}/run.js');
    await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let tick = 0;
let captured = false;
let rejected = null;
let expanded = false;
let selected = 'English';
const intervals = [];
const langBtn = {
  closest: () => null,
  getAttribute: (k) => (k === 'aria-label' ? 'Language: ' + selected : String(expanded)),
  click: () => { expanded = true; },
};
const makeOpt = (text, src, onMouseDown) => ({
  textContent: text,
  querySelector: (s) => (s === 'img.flag' ? { getAttribute: () => src } : null),
  dispatchEvent: (e) => { if (e && e.type === 'mousedown') onMouseDown(); },
});
const sandbox = {
  URL,
  console,
  MouseEvent: function (type, init) {
    this.type = type;
    Object.assign(this, init);
  },
  location: { origin: 'https://mangafire.to' },
  document: {
    querySelector: (s) => (s === 'button[aria-label^="Language:"]' ? langBtn : null),
    querySelectorAll: (s) => {
      if (s.includes('[role="listbox"] [role="option"]') && expanded && tick >= 16) {
        return [
          makeOpt('English', 'https://flagcdn.com/w40/gb.png', () => { selected = 'English'; }),
          makeOpt('Spanish (LATAM)', 'https://flagcdn.com/w40/mx.png', () => { selected = 'Spanish (LATAM)'; }),
        ];
      }
      if (s.includes('volume-card') && selected === 'Spanish (LATAM)') {
        return [{
          textContent: 'Vol 6',
          href: 'https://mangafire.to/title/w1q37/volume/66vrv',
          querySelector: () => null,
        }];
      }
      return [];
    },
  },
  setInterval: (fn) => { intervals.push(fn); return intervals.length; },
  clearInterval: () => {},
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: () => { captured = true; },
    rejectPayload: (e) => { rejected = String(e && e.message || e); },
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
vm.runInContext(script, sandbox);
for (tick = 0; tick < 25 && !captured && !rejected; tick++) {
  vm.runInContext(script, sandbox);
  intervals.forEach((fn) => fn());
}
console.log(JSON.stringify({ captured, rejected, selected }));
''');
    try {
      final result = await Process.run('node', [
        runnerFile.path,
        scriptFile.path,
      ]);
      expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
      final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(out['rejected'], isNull);
      expect(out['captured'], isTrue);
      expect(out['selected'], 'Spanish (LATAM)');
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('volumes dropdown fast-fails via rejectName when requested language option is absent', () async {
    final script = buildApiCaptureScript(
      payloadKey: '__mfMissingLangPayload',
      passPayloadName: 'passPayload',
      rejectName: 'rejectPayload',
      captureTestJs:
          'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
      apiPathMarker: '/volumes',
      targetPage: 1,
      targetLanguage: 'ja',
    );
    final dir = await Directory.systemTemp.createTemp('mf_missing_lang');
    final scriptFile = File('${dir.path}/script.js');
    await scriptFile.writeAsString(script);
    final runnerFile = File('${dir.path}/run.js');
    await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let captured = false;
let rejected = null;
let cleared = 0;
const intervals = [];
const langBtn = {
  closest: () => null,
  getAttribute: (k) => (k === 'aria-label' ? 'Language: English' : 'true'),
  click: () => {},
};
const sandbox = {
  URL,
  console,
  location: { origin: 'https://mangafire.to' },
  document: {
    querySelector: (s) => (s === 'button[aria-label^="Language:"]' ? langBtn : null),
    querySelectorAll: (s) =>
      s.includes('[role="listbox"] [role="option"]')
        ? [{
            textContent: 'English',
            querySelector: () => ({ getAttribute: () => 'https://flagcdn.com/w40/gb.png' }),
            click: () => {},
          }]
        : [],
  },
  setInterval: (fn) => { intervals.push(fn); return intervals.length; },
  clearInterval: () => { cleared++; },
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: () => { captured = true; },
    rejectPayload: (e) => { rejected = String(e && e.message || e); },
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
vm.runInContext(script, sandbox);
let ticks = 0;
for (; ticks < 50 && !captured && !rejected; ticks++) {
  intervals.forEach((fn) => fn());
}
console.log(JSON.stringify({ captured, rejected, cleared, ticks }));
''');
    try {
      final result = await Process.run('node', [
        runnerFile.path,
        scriptFile.path,
      ]);
      expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
      final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(out['captured'], isFalse);
      expect(out['rejected'], contains('ja'));
      expect(out['cleared'], greaterThan(0));
      expect(out['ticks'], lessThanOrEqualTo(40));
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test(
    'volumes dropdown waits for partially populated menu option past tick 6',
    () async {
      final script = buildApiCaptureScript(
        payloadKey: '__mfPartialMenuPayload',
        passPayloadName: 'passPayload',
        rejectName: 'rejectPayload',
        captureTestJs:
            'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
        apiPathMarker: '/volumes',
        targetPage: 1,
        targetLanguage: 'es-la',
        renderedPayloadJs: mangaFireRenderedVolumesJs,
      );
      final dir = await Directory.systemTemp.createTemp('mf_partial_menu');
      final scriptFile = File('${dir.path}/script.js');
      await scriptFile.writeAsString(script);
      final runnerFile = File('${dir.path}/run.js');
      await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let tick = 0;
let captured = false;
let rejected = null;
let selected = 'English';
const intervals = [];
const langBtn = {
  closest: () => null,
  getAttribute: (k) => (k === 'aria-label' ? 'Language: ' + selected : 'true'),
  click: () => {},
};
const makeOpt = (text, src, onMouseDown) => ({
  textContent: text,
  querySelector: (s) => (s === 'img.flag' ? { getAttribute: () => src } : null),
  dispatchEvent: (e) => { if (e && e.type === 'mousedown') onMouseDown(); },
});
const sandbox = {
  URL,
  console,
  MouseEvent: function (type, init) {
    this.type = type;
    Object.assign(this, init);
  },
  location: { origin: 'https://mangafire.to' },
  document: {
    querySelector: (s) => (s === 'button[aria-label^="Language:"]' ? langBtn : null),
    querySelectorAll: (s) => {
      if (s.includes('[role="listbox"] [role="option"]')) {
        const opts = [
          makeOpt('English', 'https://flagcdn.com/w40/gb.png', () => { selected = 'English'; }),
        ];
        if (tick >= 16) {
          opts.push(
            makeOpt('Spanish (LATAM)', 'https://flagcdn.com/w40/mx.png', () => { selected = 'Spanish (LATAM)'; }),
          );
        }
        return opts;
      }
      if (s.includes('volume-card') && selected === 'Spanish (LATAM)') {
        return [{
          textContent: 'Vol 6',
          href: 'https://mangafire.to/title/w1q37/volume/66vrv',
          querySelector: () => null,
        }];
      }
      return [];
    },
  },
  setInterval: (fn) => { intervals.push(fn); return intervals.length; },
  clearInterval: () => {},
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: () => { captured = true; },
    rejectPayload: (e) => { rejected = String(e && e.message || e); },
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
for (tick = 0; tick < 25 && !captured && !rejected; tick++) {
  vm.runInContext(script, sandbox);
  intervals.forEach((fn) => fn());
}
console.log(JSON.stringify({ captured, rejected, selected }));
''');
      try {
        final result = await Process.run('node', [
          runnerFile.path,
          scriptFile.path,
        ]);
        expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
        final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
        expect(out['rejected'], isNull);
        expect(out['captured'], isTrue);
        expect(out['selected'], 'Spanish (LATAM)');
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );

  test('volumes dropdown fast-fails via rejectName when language button never appears', () async {
    final script = buildApiCaptureScript(
      payloadKey: '__mfNoLangBtnPayload',
      passPayloadName: 'passPayload',
      rejectName: 'rejectPayload',
      captureTestJs:
          'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
      apiPathMarker: '/volumes',
      targetPage: 1,
      targetLanguage: 'es-la',
    );
    final dir = await Directory.systemTemp.createTemp('mf_no_lang_btn');
    final scriptFile = File('${dir.path}/script.js');
    await scriptFile.writeAsString(script);
    final runnerFile = File('${dir.path}/run.js');
    await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let captured = false;
let rejected = null;
let cleared = 0;
const intervals = [];
const sandbox = {
  URL,
  console,
  location: { origin: 'https://mangafire.to' },
  document: {
    querySelector: () => null,
    querySelectorAll: () => [],
  },
  setInterval: (fn) => { intervals.push(fn); return intervals.length; },
  clearInterval: () => { cleared++; },
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: () => { captured = true; },
    rejectPayload: (e) => { rejected = String(e && e.message || e); },
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
vm.runInContext(script, sandbox);
let ticks = 0;
for (; ticks < 100 && !captured && !rejected; ticks++) {
  intervals.forEach((fn) => fn());
}
console.log(JSON.stringify({ captured, rejected, cleared, ticks }));
''');
    try {
      final result = await Process.run('node', [
        runnerFile.path,
        scriptFile.path,
      ]);
      expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
      final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(out['captured'], isFalse);
      expect(out['rejected'], contains('es-la'));
      expect(out['cleared'], greaterThan(0));
      expect(out['ticks'], lessThanOrEqualTo(80));
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('404 Title not found page rejects with Title not found instead of missing language', () async {
    final script = buildApiCaptureScript(
      payloadKey: '__mfTitleNotFoundPayload',
      passPayloadName: 'passPayload',
      rejectName: 'rejectPayload',
      captureTestJs:
          'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
      apiPathMarker: '/chapters',
      targetPage: 1,
      targetLanguage: 'en',
    );
    final dir = await Directory.systemTemp.createTemp('mf_title_not_found');
    final scriptFile = File('${dir.path}/script.js');
    await scriptFile.writeAsString(script);
    final runnerFile = File('${dir.path}/run.js');
    await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let captured = false;
let rejected = null;
let cleared = 0;
const intervals = [];
const sandbox = {
  URL,
  console,
  location: { origin: 'https://mangafire.to' },
  document: {
    querySelector: (s) => (s === 'h1' ? { textContent: '  Title Not Found  ' } : null),
    querySelectorAll: () => [],
  },
  setInterval: (fn) => { intervals.push(fn); return intervals.length; },
  clearInterval: () => { cleared++; },
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: () => { captured = true; },
    rejectPayload: (e) => { rejected = String(e && e.message || e); },
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
vm.runInContext(script, sandbox);
let ticks = 0;
for (; ticks < 10 && !captured && !rejected; ticks++) {
  intervals.forEach((fn) => fn());
}
console.log(JSON.stringify({ captured, rejected, cleared, ticks }));
''');
    try {
      final result = await Process.run('node', [
        runnerFile.path,
        scriptFile.path,
      ]);
      expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
      final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(out['captured'], isFalse);
      expect(out['rejected'], 'Title not found');
      expect(out['rejected'], isNot(contains('Language option not available')));
      expect(out['cleared'], greaterThan(0));
      expect(out['ticks'], 1);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test(
    'browse DOM fallback populates last_page and hasNext for pagination',
    () async {
      final script = buildBrowseScript(
        passPayloadName: 'passPayload',
        expectedKeywordJson: '""',
        apiPathMarker: '/api/v2/titles',
        targetPage: 2,
      );
      final out = await runScenario(
        scenario: 'browse_dom_pagination',
        script: script,
      );
      expect(out['captured'], isTrue);
      final result =
          (out['payload'] as Map<String, dynamic>)['result']
              as Map<String, dynamic>;
      final meta = result['meta'] as Map<String, dynamic>;
      expect(meta['page'], 2);
      expect(meta['last_page'], 5);
      expect(meta['hasNext'], isTrue);
    },
  );

  test(
    'page 2 waits past tick 6 after langMatched before emitting empty',
    () async {
      final script = buildApiCaptureScript(
        payloadKey: '__mfPage2WaitAfterLang',
        passPayloadName: 'passPayload',
        captureTestJs:
            'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
        apiPathMarker: '/chapters',
        targetPage: 2,
        targetLanguage: 'es-la',
        renderedPayloadJs: mangaFireRenderedChaptersJs,
      );
      final dir = await Directory.systemTemp.createTemp('mf_p2_wait_lang');
      final scriptFile = File('${dir.path}/script.js');
      await scriptFile.writeAsString(script);
      final runnerFile = File('${dir.path}/run.js');
      await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let tick = 0;
let capturedPayload = null;
let currentPage = 1;
const intervals = [];
const langBtn = {
  closest: () => null,
  getAttribute: (k) => (k === 'aria-label' ? 'Language: Spanish (LATAM)' : 'false'),
  click: () => {},
};
const sandbox = {
  URL,
  console,
  location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
  document: {
    querySelector: (s) => {
      if (s === 'button[aria-label^="Language:"]') return langBtn;
      if (s === '.chapters__list') {
        return {
          querySelectorAll: (sel) =>
            sel === 'a.chapter__num[href]'
              ? [{
                  href: 'https://mangafire.to/title/w1q37/chapter/es_p' + currentPage,
                  querySelector: (qs) => {
                    if (qs === '.chapter__label') return { textContent: 'Chapter ' + (currentPage === 1 ? 37 : 17) };
                    if (qs === '.chapter__name') return { textContent: 'Ch' };
                    if (qs === 'img.flag') return { getAttribute: () => '/flags/mx.png' };
                    return null;
                  },
                }]
              : [],
        };
      }
      if (s === '.chapters .pagination__page.control--primary') {
        if (tick < 10) return null;
        return { textContent: String(currentPage) };
      }
      if (s.includes('a.chapter__num[href]')) {
        return { href: 'https://mangafire.to/title/w1q37/chapter/es_p' + currentPage };
      }
      return null;
    },
    querySelectorAll: (s) => {
      if (s.includes('button.pagination__page') && tick >= 10) {
        return [1, 2].map((n) => ({
          textContent: String(n),
          disabled: false,
          classList: { contains: (c) => c === 'control--primary' && n === currentPage },
          click: () => { currentPage = n; },
        }));
      }
      if (s.includes('a.chapter__num[href]')) return [{}];
      return [];
    },
  },
  setInterval: (fn) => { intervals.push(fn); return intervals.length; },
  clearInterval: () => {},
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: (raw) => { capturedPayload = JSON.parse(raw); },
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
for (tick = 0; tick < 20 && !capturedPayload; tick++) {
  vm.runInContext(script, sandbox);
  intervals.forEach((fn) => fn());
}
console.log(JSON.stringify({ currentPage, payload: capturedPayload }));
''');
      try {
        final result = await Process.run('node', [
          runnerFile.path,
          scriptFile.path,
        ]);
        expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
        final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
        expect(out['currentPage'], 2);
        final data =
            (out['payload'] as Map<String, dynamic>)['data'] as List<dynamic>;
        expect((data.single as Map<String, dynamic>)['id'], 'es_p2');
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );

  test(
    'page 2 retries clicking pager button when first click does not advance',
    () async {
      final script = buildApiCaptureScript(
        payloadKey: '__mfPage2RetryClick',
        passPayloadName: 'passPayload',
        captureTestJs:
            'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
        apiPathMarker: '/chapters',
        targetPage: 2,
        targetLanguage: 'en',
        renderedPayloadJs: mangaFireRenderedChaptersJs,
      );
      final dir = await Directory.systemTemp.createTemp('mf_p2_retry_click');
      final scriptFile = File('${dir.path}/script.js');
      await scriptFile.writeAsString(script);
      final runnerFile = File('${dir.path}/run.js');
      await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let clicks = 0;
let currentPage = 1;
let cleared = 0;
const intervals = [];
const langBtn = {
  closest: () => null,
  getAttribute: (k) => (k === 'aria-label' ? 'Language: English' : 'false'),
  click: () => {},
};
const sandbox = {
  URL,
  console,
  location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
  document: {
    querySelector: (s) => {
      if (s === 'button[aria-label^="Language:"]') return langBtn;
      if (s === '.chapters .pagination__page.control--primary') {
        return { textContent: String(currentPage) };
      }
      return null;
    },
    querySelectorAll: (s) => {
      if (s.includes('button.pagination__page')) {
        return [1, 2].map((n) => ({
          textContent: String(n),
          disabled: false,
          classList: { contains: (c) => c === 'control--primary' && n === currentPage },
          click: () => {
            if (n === 2) {
              clicks++;
              if (clicks >= 2) currentPage = 2;
            }
          },
        }));
      }
      return [];
    },
  },
  setInterval: (fn) => { intervals.push(fn); return intervals.length; },
  clearInterval: () => { cleared++; },
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: () => {},
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
vm.runInContext(script, sandbox);
for (let tick = 0; tick < 15 && cleared === 0; tick++) {
  intervals.forEach((fn) => fn());
}
console.log(JSON.stringify({ clicks, currentPage, cleared }));
''');
      try {
        final result = await Process.run('node', [
          runnerFile.path,
          scriptFile.path,
        ]);
        expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
        final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
        expect(out['clicks'], 2);
        expect(out['currentPage'], 2);
        expect(out['cleared'], greaterThan(0));
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );

  test(
    'volumes DOM waits past stale English cards after language label switches',
    () async {
      final script = buildApiCaptureScript(
        payloadKey: '__mfVolumesStaleDom',
        passPayloadName: 'passPayload',
        captureTestJs:
            'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
        apiPathMarker: '/volumes',
        targetPage: 1,
        targetLanguage: 'es-la',
        renderedPayloadJs: mangaFireRenderedVolumesJs,
      );
      final dir = await Directory.systemTemp.createTemp('mf_vol_stale_dom');
      final scriptFile = File('${dir.path}/script.js');
      await scriptFile.writeAsString(script);
      final runnerFile = File('${dir.path}/run.js');
      await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let tick = 0;
let capturedPayload = null;
const intervals = [];
const langBtn = {
  closest: () => null,
  getAttribute: (k) => (k === 'aria-label' ? 'Language: Spanish (LATAM)' : 'false'),
  click: () => {},
};
const sandbox = {
  URL,
  console,
  location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
  document: {
    querySelector: (s) => (s === 'button[aria-label^="Language:"]' ? langBtn : null),
    querySelectorAll: (s) => {
      if (s.includes('volume-card')) {
        if (tick < 3) {
          return [{
            href: 'https://mangafire.to/title/w1q37/volume/stale_en',
            textContent: 'Volume 6',
            querySelector: () => ({ getAttribute: () => '/flags/gb.png' }),
          }];
        }
        return [{
          href: 'https://mangafire.to/title/w1q37/volume/es_vol_6',
          textContent: 'Volume 6',
          querySelector: () => null,
        }];
      }
      return [];
    },
  },
  setInterval: (fn) => { intervals.push(fn); return intervals.length; },
  clearInterval: () => {},
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: (raw) => { capturedPayload = JSON.parse(raw); },
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
for (tick = 0; tick < 6 && !capturedPayload; tick++) {
  vm.runInContext(script, sandbox);
  intervals.forEach((fn) => fn());
}
console.log(JSON.stringify({ payload: capturedPayload }));
''');
      try {
        final result = await Process.run('node', [
          runnerFile.path,
          scriptFile.path,
        ]);
        expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
        final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
        final data =
            (out['payload'] as Map<String, dynamic>)['data'] as List<dynamic>;
        expect((data.single as Map<String, dynamic>)['id'], 'es_vol_6');
        expect((data.single as Map<String, dynamic>)['language'], isNull);
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );

  test('page 2 resets pageAttempts on language rematch and does not emit empty during transient pager absence after click', () async {
    final script = buildApiCaptureScript(
      payloadKey: '__mfPage2RematchAndAbsentPager',
      passPayloadName: 'passPayload',
      captureTestJs:
          'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
      apiPathMarker: '/chapters',
      targetPage: 2,
      targetLanguage: 'es-la',
      renderedPayloadJs: mangaFireRenderedChaptersJs,
    );
    final dir = await Directory.systemTemp.createTemp('mf_p2_rematch');
    final scriptFile = File('${dir.path}/script.js');
    await scriptFile.writeAsString(script);
    final runnerFile = File('${dir.path}/run.js');
    await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let tick = 0;
let currentPage = 1;
let label = 'Spanish (LATAM)';
let capturedPayload = null;
const intervals = [];
const langBtn = {
  closest: () => null,
  getAttribute: (k) => (k === 'aria-label' ? 'Language: ' + label : 'false'),
  click: () => {},
};
const sandbox = {
  URL,
  console,
  location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
  document: {
    querySelector: (s) => {
      if (s === 'button[aria-label^="Language:"]') return langBtn;
      if (s === '.chapters__list') {
        return {
          querySelectorAll: (sel) =>
            sel === 'a.chapter__num[href]'
              ? [{
                  href: 'https://mangafire.to/title/w1q37/chapter/es_p' + currentPage,
                  querySelector: (qs) => {
                    if (qs === '.chapter__label') return { textContent: 'Chapter ' + (currentPage === 1 ? 37 : 17) };
                    if (qs === '.chapter__name') return { textContent: 'Ch' };
                    if (qs === 'img.flag') return { getAttribute: () => '/flags/mx.png' };
                    return null;
                  },
                }]
              : [],
        };
      }
      if (s === '.chapters .pagination__page.control--primary') {
        if (tick < 30 || (tick >= 32 && tick <= 55)) return null;
        return { textContent: String(currentPage) };
      }
      if (s.includes('a.chapter__num[href]')) {
        return { href: 'https://mangafire.to/title/w1q37/chapter/es_p' + currentPage };
      }
      return null;
    },
    querySelectorAll: (s) => {
      if (s.includes('button.pagination__page')) {
        // Absent during initial rematch (ticks 0..29) and temporarily absent
        // after the click at tick 30 (ticks 32..55).
        if (tick < 30 || (tick >= 32 && tick <= 55)) return [];
        return [1, 2].map((n) => ({
          textContent: String(n),
          disabled: false,
          classList: { contains: (c) => c === 'control--primary' && n === currentPage },
          click: () => {
            if (n === 2) {
              // Simulate delayed page update appearing after pager re-mounts.
            }
          },
        }));
      }
      return [];
    },
  },
  setInterval: (fn) => { intervals.push(fn); return intervals.length; },
  clearInterval: () => {},
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: (raw) => { capturedPayload = JSON.parse(raw); },
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
vm.runInContext(script, sandbox);
for (tick = 0; tick < 60 && !capturedPayload; tick++) {
  if (tick === 15) label = 'English';
  if (tick === 16) label = 'Spanish (LATAM)';
  if (tick === 56) currentPage = 2;
  if (tick >= 56) vm.runInContext(script, sandbox);
  intervals.forEach((fn) => fn());
}
console.log(JSON.stringify({ currentPage, payload: capturedPayload }));
''');
    try {
      final result = await Process.run('node', [
        runnerFile.path,
        scriptFile.path,
      ]);
      expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
      final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(out['currentPage'], 2);
      final data =
          (out['payload'] as Map<String, dynamic>)['data'] as List<dynamic>;
      expect((data.single as Map<String, dynamic>)['id'], 'es_p2');
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test(
    'volumes DOM waits past stale flagless English cards after language switch',
    () async {
      final script = buildApiCaptureScript(
        payloadKey: '__mfVolumesStaleFlagless',
        passPayloadName: 'passPayload',
        captureTestJs:
            'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
        apiPathMarker: '/volumes',
        targetPage: 1,
        targetLanguage: 'es-la',
        renderedPayloadJs: mangaFireRenderedVolumesJs,
      );
      final dir = await Directory.systemTemp.createTemp(
        'mf_vol_stale_flagless',
      );
      final scriptFile = File('${dir.path}/script.js');
      await scriptFile.writeAsString(script);
      final runnerFile = File('${dir.path}/run.js');
      await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let tick = 0;
let selected = 'English';
let capturedPayload = null;
const intervals = [];
const langBtn = {
  closest: () => null,
  getAttribute: (k) => (k === 'aria-label' ? 'Language: ' + selected : 'true'),
  click: () => {},
};
const sandbox = {
  URL,
  console,
  MouseEvent: function (type, init) {
    this.type = type;
    Object.assign(this, init);
  },
  location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
  document: {
    querySelector: (s) => (s === 'button[aria-label^="Language:"]' ? langBtn : null),
    querySelectorAll: (s) => {
      if (s.includes('[role="listbox"] [role="option"]')) {
        return [{
          textContent: 'Spanish (LATAM)',
          querySelector: () => null,
          dispatchEvent: (e) => {
            if (e && e.type === 'mousedown') selected = 'Spanish (LATAM)';
          },
        }];
      }
      if (s.includes('volume-card')) {
        // Both before and after switching, cards are flagless (language: null).
        // Keep stale English id until tick 4, then swap to real es-la id.
        if (tick < 4) {
          return [{
            href: 'https://mangafire.to/title/w1q37/volume/stale_en_flagless',
            textContent: 'Volume 6',
            querySelector: () => null,
          }];
        }
        return [{
          href: 'https://mangafire.to/title/w1q37/volume/es_vol_6_flagless',
          textContent: 'Volume 6',
          querySelector: () => null,
        }];
      }
      return [];
    },
  },
  setInterval: (fn) => { intervals.push(fn); return intervals.length; },
  clearInterval: () => {},
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: (raw) => { capturedPayload = JSON.parse(raw); },
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
for (tick = 0; tick < 7 && !capturedPayload; tick++) {
  vm.runInContext(script, sandbox);
  intervals.forEach((fn) => fn());
}
console.log(JSON.stringify({ selected, payload: capturedPayload }));
''');
      try {
        final result = await Process.run('node', [
          runnerFile.path,
          scriptFile.path,
        ]);
        expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
        final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
        expect(out['selected'], 'Spanish (LATAM)');
        final data =
            (out['payload'] as Map<String, dynamic>)['data'] as List<dynamic>;
        expect(
          (data.single as Map<String, dynamic>)['id'],
          'es_vol_6_flagless',
        );
        expect((data.single as Map<String, dynamic>)['language'], isNull);
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );

  test('page 2 holds through temporarily disabled pager after click and remounted language button', () async {
    final script = buildApiCaptureScript(
      payloadKey: '__mfPage2DisabledAndRemount',
      passPayloadName: 'passPayload',
      captureTestJs:
          'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
      apiPathMarker: '/chapters',
      targetPage: 2,
      targetLanguage: 'es-la',
      renderedPayloadJs: mangaFireRenderedChaptersJs,
    );
    final dir = await Directory.systemTemp.createTemp('mf_p2_disabled_remount');
    final scriptFile = File('${dir.path}/script.js');
    await scriptFile.writeAsString(script);
    final runnerFile = File('${dir.path}/run.js');
    await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let tick = 0;
let currentPage = 1;
let capturedPayload = null;
const intervals = [];
const langBtn = {
  closest: () => null,
  getAttribute: (k) => (k === 'aria-label' ? 'Language: Spanish (LATAM)' : 'false'),
  click: () => {},
};
const sandbox = {
  URL,
  console,
  location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
  document: {
    querySelector: (s) => {
      if (s === 'button[aria-label^="Language:"]') {
        return tick === 15 ? null : langBtn;
      }
      if (s === '.chapters__list') {
        return {
          querySelectorAll: (sel) =>
            sel === 'a.chapter__num[href]'
              ? [{
                  href: 'https://mangafire.to/title/w1q37/chapter/es_p' + currentPage,
                  querySelector: (qs) => {
                    if (qs === '.chapter__label') return { textContent: 'Chapter ' + (currentPage === 1 ? 37 : 17) };
                    if (qs === '.chapter__name') return { textContent: 'Ch' };
                    if (qs === 'img.flag') return { getAttribute: () => '/flags/mx.png' };
                    return null;
                  },
                }]
              : [],
        };
      }
      if (s === '.chapters .pagination__page.control--primary') {
        if (tick < 25) return null;
        return { textContent: String(currentPage) };
      }
      if (s.includes('button[aria-label="Next page"]')) {
        return { disabled: true, click: () => {} };
      }
      if (s.includes('a.chapter__num[href]')) {
        return { href: 'https://mangafire.to/title/w1q37/chapter/es_p' + currentPage };
      }
      return null;
    },
    querySelectorAll: (s) => {
      if (s.includes('button.pagination__page')) {
        if (tick < 25) return [];
        // At tick 25, button 2 is enabled and clicked; ticks 26..50 pager stays visible but disabled.
        const isDisabled = tick >= 26 && tick <= 50;
        return [1, 2].map((n) => ({
          textContent: String(n),
          disabled: isDisabled,
          classList: { contains: (c) => c === 'control--primary' && n === currentPage },
          click: () => {},
        }));
      }
      return [];
    },
  },
  setInterval: (fn) => { intervals.push(fn); return intervals.length; },
  clearInterval: () => {},
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: (raw) => { capturedPayload = JSON.parse(raw); },
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
vm.runInContext(script, sandbox);
for (tick = 0; tick < 55 && !capturedPayload; tick++) {
  if (tick === 51) currentPage = 2;
  if (tick >= 51) vm.runInContext(script, sandbox);
  intervals.forEach((fn) => fn());
}
console.log(JSON.stringify({ currentPage, payload: capturedPayload }));
''');
    try {
      final result = await Process.run('node', [
        runnerFile.path,
        scriptFile.path,
      ]);
      expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
      final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(out['currentPage'], 2);
      final data =
          (out['payload'] as Map<String, dynamic>)['data'] as List<dynamic>;
      expect((data.single as Map<String, dynamic>)['id'], 'es_p2');
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('volumes DOM rejects partial stale flagless render with overlapping id and ignores other tab ids', () async {
    final script = buildApiCaptureScript(
      payloadKey: '__mfVolumesPartialStaleOverlap',
      passPayloadName: 'passPayload',
      captureTestJs:
          'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
      apiPathMarker: '/volumes',
      targetPage: 1,
      targetLanguage: 'es-la',
      renderedPayloadJs: mangaFireRenderedVolumesJs,
    );
    final dir = await Directory.systemTemp.createTemp('mf_vol_partial_overlap');
    final scriptFile = File('${dir.path}/script.js');
    await scriptFile.writeAsString(script);
    final runnerFile = File('${dir.path}/run.js');
    await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let tick = 0;
let selected = 'English';
let capturedPayload = null;
const intervals = [];
const langBtn = {
  closest: () => null,
  getAttribute: (k) => (k === 'aria-label' ? 'Language: ' + selected : 'true'),
  click: () => {},
};
const sandbox = {
  URL,
  console,
  MouseEvent: function (type, init) {
    this.type = type;
    Object.assign(this, init);
  },
  location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
  document: {
    querySelector: (s) => (s === 'button[aria-label^="Language:"]' ? langBtn : null),
    querySelectorAll: (s) => {
      if (s.includes('[role="listbox"] [role="option"]')) {
        return [{
          textContent: 'Spanish (LATAM)',
          querySelector: () => null,
          dispatchEvent: (e) => {
            if (e && e.type === 'mousedown') selected = 'Spanish (LATAM)';
          },
        }];
      }
      if (s.includes('volume-card')) {
        if (tick < 2) {
          return [
            {
              href: 'https://mangafire.to/title/w1q37/volume/stale_en_1',
              textContent: 'Volume 6',
              querySelector: () => null,
            },
            {
              href: 'https://mangafire.to/title/w1q37/volume/stale_en_2',
              textContent: 'Volume 5',
              querySelector: () => null,
            },
          ];
        }
        if (tick < 4) {
          // Partial stale render: only one old id remains.
          return [{
            href: 'https://mangafire.to/title/w1q37/volume/stale_en_2',
            textContent: 'Volume 5',
            querySelector: () => null,
          }];
        }
        return [{
          href: 'https://mangafire.to/title/w1q37/volume/es_vol_6_fresh',
          textContent: 'Volume 6',
          querySelector: () => null,
        }];
      }
      return [];
    },
  },
  setInterval: (fn) => { intervals.push(fn); return intervals.length; },
  clearInterval: () => {},
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to', pathname: '/title/w1q37' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: (raw) => { capturedPayload = JSON.parse(raw); },
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
for (tick = 0; tick < 7 && !capturedPayload; tick++) {
  vm.runInContext(script, sandbox);
  intervals.forEach((fn) => fn());
}
console.log(JSON.stringify({ selected, payload: capturedPayload }));
''');
    try {
      final result = await Process.run('node', [
        runnerFile.path,
        scriptFile.path,
      ]);
      expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
      final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(out['selected'], 'Spanish (LATAM)');
      final data =
          (out['payload'] as Map<String, dynamic>)['data'] as List<dynamic>;
      expect((data.single as Map<String, dynamic>)['id'], 'es_vol_6_fresh');
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('page 6 holds through asynchronous Next page transition when arrow disables in flight', () async {
    final script = buildApiCaptureScript(
      payloadKey: '__mfPage6AsyncNext',
      passPayloadName: 'passPayload',
      captureTestJs:
          'parsed && Array.isArray(parsed.data) && parsed.data.length > 0',
      apiPathMarker: '/chapters',
      targetPage: 6,
      targetLanguage: 'en',
      renderedPayloadJs: mangaFireRenderedChaptersJs,
    );
    final dir = await Directory.systemTemp.createTemp('mf_p6_async_next');
    final scriptFile = File('${dir.path}/script.js');
    await scriptFile.writeAsString(script);
    final runnerFile = File('${dir.path}/run.js');
    await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let tick = 0;
let currentPage = 5;
let arrowClicked = false;
let capturedPayload = null;
const intervals = [];
const langBtn = {
  closest: () => null,
  getAttribute: (k) => (k === 'aria-label' ? 'Language: English' : 'false'),
  click: () => {},
};
const sandbox = {
  URL,
  console,
  location: { origin: 'https://mangafire.to', pathname: '/title/dkw' },
  document: {
    querySelector: (s) => {
      if (s === 'button[aria-label^="Language:"]') return langBtn;
      if (s === '.chapters__list') {
        return {
          querySelectorAll: (sel) =>
            sel === 'a.chapter__num[href]'
              ? [{
                  href: 'https://mangafire.to/title/dkw/chapter/ch_p' + currentPage,
                  querySelector: (qs) => {
                    if (qs === '.chapter__label') return { textContent: 'Chapter ' + (100 - currentPage) };
                    if (qs === '.chapter__name') return { textContent: 'Ch' };
                    if (qs === 'img.flag') return { getAttribute: () => '/flags/gb.png' };
                    return null;
                  },
                }]
              : [],
        };
      }
      if (s === '.chapters .pagination__page.control--primary') {
        return { textContent: String(currentPage) };
      }
      if (s.includes('button[aria-label="Next page"]')) {
        return {
          disabled: arrowClicked && currentPage < 6,
          click: () => { arrowClicked = true; },
        };
      }
      if (s.includes('a.chapter__num[href]')) {
        return { href: 'https://mangafire.to/title/dkw/chapter/ch_p' + currentPage };
      }
      return null;
    },
    querySelectorAll: (s) => {
      if (s.includes('button.pagination__page')) {
        const pages = currentPage < 6 ? [1, 2, 3, 4, 5] : [2, 3, 4, 5, 6];
        // Temporarily drop active marker while arrow transition is in flight (ticks 2..25).
        const hideActive = arrowClicked && currentPage < 6 && tick >= 2 && tick <= 25;
        return pages.map((n) => ({
          textContent: String(n),
          disabled: false,
          classList: { contains: (c) => c === 'control--primary' && !hideActive && n === currentPage },
          click: () => {},
        }));
      }
      return [];
    },
  },
  setInterval: (fn) => { intervals.push(fn); return intervals.length; },
  clearInterval: () => {},
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to', pathname: '/title/dkw' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: (raw) => { capturedPayload = JSON.parse(raw); },
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
vm.runInContext(script, sandbox);
for (tick = 0; tick < 30 && !capturedPayload; tick++) {
  if (tick === 26) currentPage = 6;
  if (tick >= 26) vm.runInContext(script, sandbox);
  intervals.forEach((fn) => fn());
}
console.log(JSON.stringify({ arrowClicked, currentPage, payload: capturedPayload }));
''');
    try {
      final result = await Process.run('node', [
        runnerFile.path,
        scriptFile.path,
      ]);
      expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
      final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(out['arrowClicked'], isTrue);
      expect(out['currentPage'], 6);
      final data =
          (out['payload'] as Map<String, dynamic>)['data'] as List<dynamic>;
      expect((data.single as Map<String, dynamic>)['id'], 'ch_p6');
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('requesting page 7 of a 6-page list emits empty after arrow advances to page 6', () async {
    final script = buildApiCaptureScript(
      payloadKey: '__mfPage7BeyondLast',
      passPayloadName: 'passPayload',
      captureTestJs: 'parsed && Array.isArray(parsed.data) && (parsed.data.length === 0 || typeof parsed.data[0].number === "number")',
      apiPathMarker: '/chapters',
      targetPage: 7,
      targetLanguage: 'en',
      renderedPayloadJs: mangaFireRenderedChaptersJs,
    );
    final dir = await Directory.systemTemp.createTemp('mf_p7_beyond_last');
    final scriptFile = File('${dir.path}/script.js');
    await scriptFile.writeAsString(script);
    final runnerFile = File('${dir.path}/run.js');
    await runnerFile.writeAsString(r'''
const fs = require('fs');
const vm = require('vm');
const script = fs.readFileSync(process.argv[2], 'utf8');
let tick = 0;
let currentPage = 5;
let capturedPayload = null;
const intervals = [];
const langBtn = {
  closest: () => null,
  getAttribute: (k) => (k === 'aria-label' ? 'Language: English' : 'false'),
  click: () => {},
};
const sandbox = {
  URL,
  console,
  location: { origin: 'https://mangafire.to', pathname: '/title/dkw' },
  document: {
    querySelector: (s) => {
      if (s === 'button[aria-label^="Language:"]') return langBtn;
      if (s === '.chapters .pagination__page.control--primary') {
        return { textContent: String(currentPage) };
      }
      if (s.includes('button[aria-label="Next page"]')) {
        return {
          disabled: currentPage >= 6,
          click: () => { if (currentPage < 6) currentPage++; },
        };
      }
      if (s.includes('a.chapter__num[href]')) {
        return { href: 'https://mangafire.to/title/dkw/chapter/ch_p' + currentPage };
      }
      return null;
    },
    querySelectorAll: (s) => {
      if (s.includes('button.pagination__page')) {
        const pages = currentPage < 6 ? [1, 2, 3, 4, 5] : [2, 3, 4, 5, 6];
        return pages.map((n) => ({
          textContent: String(n),
          disabled: false,
          classList: { contains: (c) => c === 'control--primary' && n === currentPage },
          click: () => {},
        }));
      }
      return [];
    },
  },
  setInterval: (fn) => { intervals.push(fn); return intervals.length; },
  clearInterval: () => {},
  XMLHttpRequest: function () {},
  window: {
    location: { origin: 'https://mangafire.to', pathname: '/title/dkw' },
    XMLHttpRequest: function () {},
    fetch: () => Promise.reject(new Error('offline')),
    passPayload: (raw) => { capturedPayload = JSON.parse(raw); },
  },
};
sandbox.window.XMLHttpRequest.prototype = { open: () => {}, send: () => {} };
vm.createContext(sandbox);
vm.runInContext(script, sandbox);
for (tick = 0; tick < 30 && !capturedPayload; tick++) {
  intervals.forEach((fn) => fn());
}
console.log(JSON.stringify({ currentPage, payload: capturedPayload }));
''');
    try {
      final result = await Process.run('node', [
        runnerFile.path,
        scriptFile.path,
      ]);
      expect(result.exitCode, 0, reason: 'node failed: ${result.stderr}');
      final out = jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(out['currentPage'], 6);
      final payload = out['payload'] as Map<String, dynamic>?;
      expect(payload, isNotNull);
      expect(payload!['data'], isEmpty);
    } finally {
      await dir.delete(recursive: true);
    }
  });
}
