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
      expect(data['languages'], containsAll(['en', 'ja']));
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
      expect((data.single as Map<String, dynamic>)['id'], 'ch_p6');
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
}
