// Synthetic Home contract for OpenSpec `native-source-engine` task 1.1.
//
// Proposed enrollment: source `nicomanga`, config revision `1.3.5`
// (`config/ja/nicomanga-config.json`, baseUrl `https://nicomanga.com`).
// Enrollment key: `nicomanga@1.3.5:home`.
//
// Effective request semantics (from the installed config):
//   * GET `/manga-list.html?p={page}&v=grid`
//   * headers `Referer: https://nicomanga.com/`, `User-Agent: Mozilla/5.0`
//   * rate limit 1 req/s, max 2 concurrent
//   * container `.manga-grid .manga-card`
//   * id: `a.manga-title[href]`, title: `.manga-title` (cleanText),
//     cover: `a.manga-cover img[src]`
//   * pagination next `.custom-pagination .page-link.next:not(.disabled)`,
//     links `.custom-pagination .page-link`
//
// Scope note: the installed config also declares a `secondaryFetch`
// (ad-frame token) for the home list. This contract pins the static-DOM
// subset only (no second request), which is the simple and supported path
// the existing `nicomanga_grid_list` reference test exercises. The token
// fetch stays a follow-up parity row for the Kotlin implementation.
//
// Continuation binding: opaque token bound to
// (source, configRevision, operation=home, query, page). Page N+1 is
// requested with the same source/revision/query and page+1; a token from
// another revision or operation must be rejected before any HTTP.
library;

import 'dart:io';

/// Proposed enrolled source id.
const String kNseSourceId = 'nicomanga';

/// Pinned installed config revision (manifest + `configUrl` agree).
const String kNseConfigRevision = '1.3.5';

/// Manifest `url` of the pinned config.
const String kNseConfigUrl = 'config/ja/nicomanga-config.json';

/// Proposed enrollment key: `<source>@<revision>:<operation>`.
const String kNseHomeEnrollmentKey = 'nicomanga@1.3.5:home';

/// Synthetic static-DOM subset of the pinned home list block.
/// Mirrors revision 1.3.5 field/pagination selectors; `secondaryFetch`
/// is intentionally absent (see scope note above).
const Map<String, Object?> kNseHomeConfig = {
  'source': kNseSourceId,
  'baseUrl': 'https://nicomanga.com',
  'scraper': {
    'urlPatterns': {
      'home': {
        'url': '/manga-list.html?p={page}&v=grid',
        'list': {
          'container': '.manga-grid .manga-card',
          'fields': {
            'id': {'selector': 'a.manga-title', 'attribute': 'href'},
            'title': {'selector': '.manga-title', 'transform': 'cleanText'},
            'coverUrl': {'selector': 'a.manga-cover img', 'attribute': 'src'},
          },
          'pagination': {
            'next': '.custom-pagination .page-link.next:not(.disabled)',
            'links': '.custom-pagination .page-link',
          },
        },
      },
    },
  },
};

/// Fixture file names under `packages/kuron_generic/test/fixtures/`.
const String kNseHomeP1Fixture =
    'test/fixtures/native_source_engine/nicomanga_home_p1.html';
const String kNseHomeP2Fixture =
    'test/fixtures/native_source_engine/nicomanga_home_p2.html';
const String kNseHomeEmptyFixture =
    'test/fixtures/native_source_engine/nicomanga_home_empty.html';
const String kNseHomeMismatchFixture =
    'test/fixtures/native_source_engine/nicomanga_home_mismatch.html';

/// Home request URLs the reference adapter must issue (page 1 and 2).
const String kNseHomeP1Url = 'https://nicomanga.com/manga-list.html?p=1&v=grid';
const String kNseHomeP2Url = 'https://nicomanga.com/manga-list.html?p=2&v=grid';

/// Reads a fixture regardless of the Dart working directory
/// (workspace root or `packages/kuron_generic/`).
String readNseFixture(String relativePath) {
  final candidates = <String>[
    'packages/kuron_generic/$relativePath',
    relativePath,
    '../$relativePath',
    '../../$relativePath',
  ];
  for (final path in candidates) {
    final file = File(path);
    if (file.existsSync()) return file.readAsStringSync();
  }
  throw StateError('Missing NSE fixture: $relativePath');
}
