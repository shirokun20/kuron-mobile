// Bounded HTTP 429 retry: `Retry-After` honored but capped, at most
// [rateLimitMaxRetries] retries, cancellation honored during the wait,
// non-429 errors pass through untouched, and a final 429 surfaces a
// clear rate-limit DioException instead of silent failure/retry storm.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/network/rate_limit_retry.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

Headers _headers(String? retryAfter) => retryAfter == null
    ? Headers()
    : Headers.fromMap({
        'retry-after': [retryAfter],
      });

DioException _dioError(
  int status, {
  String? retryAfter,
  CancelToken? cancelToken,
}) {
  final ro = RequestOptions(path: '/x', cancelToken: cancelToken);
  return DioException(
    requestOptions: ro,
    response: Response<dynamic>(
      requestOptions: ro,
      statusCode: status,
      headers: _headers(retryAfter),
    ),
    type: DioExceptionType.badResponse,
  );
}

DioException _dio429({String? retryAfter, CancelToken? cancelToken}) =>
    _dioError(429, retryAfter: retryAfter, cancelToken: cancelToken);

void main() {
  group('rateLimitRetryDelay parsing + cap', () {
    test('seconds value honored', () {
      expect(rateLimitRetryDelay(_headers('2')), const Duration(seconds: 2));
      expect(rateLimitRetryDelay(_headers('0')), Duration.zero);
    });

    test('values above the ceiling are capped to 3s', () {
      expect(rateLimitRetryDelay(_headers('120')), rateLimitMaxDelay);
      expect(rateLimitMaxDelay, const Duration(seconds: 3));
    });

    test('absent/invalid header falls back to bounded default', () {
      expect(rateLimitRetryDelay(_headers(null)), rateLimitDefaultDelay);
      expect(rateLimitRetryDelay(_headers('junk')), rateLimitDefaultDelay);
      expect(rateLimitDefaultDelay <= rateLimitMaxDelay, isTrue);
    });

    test('negative seconds clamp to zero', () {
      expect(rateLimitRetryDelay(_headers('-5')), Duration.zero);
    });

    test(
      'duplicate/multi-value Retry-After handled safely, first parseable wins',
      () {
        Headers multi(List<String> values) =>
            Headers.fromMap({'retry-after': values});
        // First valid value wins; nothing throws on duplicates.
        expect(
          rateLimitRetryDelay(multi(['2', '5'])),
          const Duration(seconds: 2),
        );
        expect(rateLimitRetryDelay(multi(['120', '2'])), rateLimitMaxDelay);
        // Unparseable leading value falls through to the next value.
        expect(
          rateLimitRetryDelay(multi(['junk', '2'])),
          const Duration(seconds: 2),
        );
        // Combined single value (`2, 5`) uses its first token.
        expect(
          rateLimitRetryDelay(multi(['2, 5'])),
          const Duration(seconds: 2),
        );
        // All-junk duplicates fall back to the bounded default.
        expect(
          rateLimitRetryDelay(multi(['junk', 'also-junk'])),
          rateLimitDefaultDelay,
        );
        expect(rateLimitRetryDelay(multi(['', '  '])), rateLimitDefaultDelay);
      },
    );

    test('huge numeric Retry-After clamps before Duration (no overflow)', () {
      Headers h(String v) => Headers.fromMap({
        'retry-after': [v],
      });
      expect(rateLimitRetryDelay(h('99999999999999999999')), rateLimitMaxDelay);
      expect(rateLimitRetryDelay(h('-99999999999999999999')), Duration.zero);
      expect(rateLimitRetryDelay(h('9999999999')), rateLimitMaxDelay);
      expect(
        rateLimitRetryDelay(h('99999999999999999999, 2')),
        rateLimitMaxDelay,
      );
    });

    test('HTTP-date is honored and capped; past date is zero', () {
      final now = DateTime.now().toUtc();
      final future = HttpDate.format(now.add(const Duration(seconds: 30)));
      expect(
        rateLimitRetryDelay(_headers(future), now: now),
        rateLimitMaxDelay,
      );
      final soon = HttpDate.format(now.add(const Duration(seconds: 2)));
      final delay = rateLimitRetryDelay(_headers(soon), now: now);
      expect(delay, greaterThan(Duration.zero));
      expect(delay, lessThanOrEqualTo(const Duration(seconds: 2)));
      final past = HttpDate.format(now.subtract(const Duration(seconds: 30)));
      expect(rateLimitRetryDelay(_headers(past), now: now), Duration.zero);
    });
  });

  group('executeWithRateLimitRetry', () {
    test(
      '429 then success: waits Retry-After once and returns value',
      () async {
        final delays = <Duration>[];
        var attempts = 0;
        final result = await executeWithRateLimitRetry<String>(() async {
          attempts++;
          if (attempts == 1) throw _dio429(retryAfter: '2');
          return 'ok';
        }, delay: (d, _) async => delays.add(d));
        expect(result, 'ok');
        expect(attempts, 2);
        expect(delays, [const Duration(seconds: 2)]);
      },
    );

    test('Retry-After 120 is capped to the 3s ceiling', () async {
      final delays = <Duration>[];
      var attempts = 0;
      await executeWithRateLimitRetry<String>(() async {
        attempts++;
        if (attempts == 1) throw _dio429(retryAfter: '120');
        return 'ok';
      }, delay: (d, _) async => delays.add(d));
      expect(delays, [rateLimitMaxDelay]);
    });

    test(
      'max retries exhausted: throws clear rate-limit error, bounded attempts',
      () async {
        final delays = <Duration>[];
        var attempts = 0;
        await expectLater(
          executeWithRateLimitRetry<String>(() async {
            attempts++;
            throw _dio429();
          }, delay: (d, _) async => delays.add(d)),
          throwsA(
            isA<DioException>()
                .having((e) => e.response?.statusCode, 'status', 429)
                .having(
                  (e) => e.message ?? '',
                  'message',
                  contains('Rate limited'),
                ),
          ),
        );
        expect(attempts, 1 + rateLimitMaxRetries);
        expect(delays.length, rateLimitMaxRetries);
        expect(delays.every((d) => d <= rateLimitMaxDelay), isTrue);
      },
    );

    test('explicit maxRetries=1 stops after one retry', () async {
      var attempts = 0;
      await expectLater(
        executeWithRateLimitRetry<String>(
          () async {
            attempts++;
            throw _dio429(retryAfter: '0');
          },
          maxRetries: 1,
          delay: (_, _) async {},
        ),
        throwsA(isA<DioException>()),
      );
      expect(attempts, 2);
    });

    test('cancel during the wait aborts before the next attempt', () async {
      final token = CancelToken();
      var attempts = 0;
      await expectLater(
        executeWithRateLimitRetry<String>(
          () async {
            attempts++;
            throw _dio429(retryAfter: '30', cancelToken: token);
          },
          cancelToken: token,
          delay: (_, _) async => token.cancel('user left'),
        ),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      expect(attempts, 1);
    });

    test('already-cancelled token at 429 receipt: no wait, no retry', () async {
      final token = CancelToken()..cancel('gone');
      final delays = <Duration>[];
      var attempts = 0;
      await expectLater(
        executeWithRateLimitRetry<String>(
          () async {
            attempts++;
            throw _dio429(retryAfter: '2', cancelToken: token);
          },
          cancelToken: token,
          delay: (d, _) async => delays.add(d),
        ),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      expect(attempts, 1);
      expect(delays, isEmpty);
    });

    test(
      'cancel token carried only by the Dio error still guards the wait',
      () async {
        final token = CancelToken();
        var attempts = 0;
        await expectLater(
          executeWithRateLimitRetry<String>(() async {
            attempts++;
            throw _dio429(retryAfter: '2', cancelToken: token);
          }, delay: (_, _) async => token.cancel('gone')),
          throwsA(
            isA<DioException>().having(
              (e) => e.type,
              'type',
              DioExceptionType.cancel,
            ),
          ),
        );
        expect(attempts, 1);
      },
    );

    test(
      'maxRetries above the policy ceiling is clamped to 2 retries',
      () async {
        var attempts = 0;
        await expectLater(
          executeWithRateLimitRetry<String>(
            () async {
              attempts++;
              throw _dio429(retryAfter: '0');
            },
            maxRetries: 99,
            delay: (_, _) async {},
          ),
          throwsA(isA<DioException>()),
        );
        expect(attempts, 1 + rateLimitMaxRetries);
      },
    );

    test('reused CancelToken: success leaves it usable; mid-wait cancel aborts promptly', () async {
      final token = CancelToken();
      var attempts = 0;
      // First run on the shared token: one real 1s wait, then success.
      // The token must remain uncancelled and reusable afterwards.
      final ok = await executeWithRateLimitRetry<String>(() async {
        attempts++;
        if (attempts == 1) throw _dio429(retryAfter: '1', cancelToken: token);
        return 'ok';
      }, cancelToken: token);
      expect(ok, 'ok');
      expect(token.isCancelled, isFalse);

      // Second run on the SAME token: cancel lands during the real
      // (capped 3s) wait; the retry must abort well before the wait ends.
      var attempts2 = 0;
      Timer(const Duration(milliseconds: 120), () => token.cancel('stop'));
      final sw = Stopwatch()..start();
      await expectLater(
        executeWithRateLimitRetry<String>(() async {
          attempts2++;
          throw _dio429(retryAfter: '3', cancelToken: token);
        }, cancelToken: token),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      expect(attempts2, 1);
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('non-429 Dio errors pass through immediately', () async {
      final delays = <Duration>[];
      var attempts = 0;
      final err = _dioError(500);
      await expectLater(
        executeWithRateLimitRetry<String>(() async {
          attempts++;
          throw err;
        }, delay: (d, _) async => delays.add(d)),
        throwsA(same(err)),
      );
      expect(attempts, 1);
      expect(delays, isEmpty);
    });

    test('non-Dio errors pass through immediately', () async {
      var attempts = 0;
      await expectLater(
        executeWithRateLimitRetry<String>(() async {
          attempts++;
          throw const FormatException('bad payload');
        }, delay: (_, _) async {}),
        throwsFormatException,
      );
      expect(attempts, 1);
    });
  });

  group('scraper adapter wiring (429 once, then 200)', () {
    test(
      'search retries a 429 with Retry-After: 0 and returns items',
      () async {
        const baseUrl = 'https://rl.test';
        final recorder = _Flaky429Adapter();
        final dio = Dio(BaseOptions(baseUrl: baseUrl))
          ..httpClientAdapter = recorder;
        final adapter = GenericScraperAdapter(
          dio: dio,
          urlBuilder: const GenericUrlBuilder(baseUrl: baseUrl),
          parser: GenericHtmlParser(logger: Logger(level: Level.off)),
          logger: Logger(level: Level.off),
          sourceId: 'rl',
        );
        final config = <String, dynamic>{
          'source': 'rl',
          'baseUrl': baseUrl,
          'scraper': {
            'urlPatterns': {
              'search': {
                'url': '/search?q={query}',
                'list': {
                  'container': '.card',
                  'fields': {
                    'id': {
                      'selector': 'a.series',
                      'attribute': 'href',
                      'transform': 'slug',
                    },
                    'title': {'selector': '.ttl'},
                  },
                  'pagination': {'next': '.pager a.next'},
                },
              },
            },
          },
        };

        final result = await adapter.search(
          const SearchFilter(query: 'alpha', page: 1),
          config,
        );

        expect(result.items, isNotEmpty);
        expect(recorder.requests, 2);
      },
    );

    test(
      'exhausted 429 propagates rate-limit error instead of an empty page',
      () async {
        const baseUrl = 'https://rl.test';
        final recorder = _Flaky429Adapter(always429: true);
        final dio = Dio(BaseOptions(baseUrl: baseUrl))
          ..httpClientAdapter = recorder;
        final adapter = GenericScraperAdapter(
          dio: dio,
          urlBuilder: const GenericUrlBuilder(baseUrl: baseUrl),
          parser: GenericHtmlParser(logger: Logger(level: Level.off)),
          logger: Logger(level: Level.off),
          sourceId: 'rl',
        );
        final config = <String, dynamic>{
          'source': 'rl',
          'baseUrl': baseUrl,
          'scraper': {
            'urlPatterns': {
              'search': {
                'url': '/search?q={query}',
                'list': {
                  'container': '.card',
                  'fields': {
                    'id': {
                      'selector': 'a.series',
                      'attribute': 'href',
                      'transform': 'slug',
                    },
                    'title': {'selector': '.ttl'},
                  },
                  'pagination': {'next': '.pager a.next'},
                },
              },
            },
          },
        };

        await expectLater(
          adapter.search(const SearchFilter(query: 'alpha', page: 1), config),
          throwsA(
            isA<DioException>()
                .having((e) => e.response?.statusCode, 'status', 429)
                .having(
                  (e) => e.message ?? '',
                  'message',
                  contains('Rate limited'),
                ),
          ),
        );
        // 1 initial attempt + bounded retries (rateLimitMaxRetries), no storm.
        expect(recorder.requests, 1 + rateLimitMaxRetries);
      },
    );
  });
}

/// First request answers 429 (`Retry-After: 0` keeps the wait instant),
/// every later request serves a normal list page.
class _Flaky429Adapter implements HttpClientAdapter {
  _Flaky429Adapter({this.always429 = false});

  final bool always429;
  var requests = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    if (always429 || requests == 1) {
      return ResponseBody.fromString(
        'rate limited',
        429,
        headers: {
          Headers.contentTypeHeader: ['text/plain; charset=utf-8'],
          'retry-after': ['0'],
        },
      );
    }
    final buf = StringBuffer('<html><body>');
    for (var i = 1; i <= 3; i++) {
      buf.write(
        '<div class="card">'
        '<a class="series" href="https://rl.test/v/item$i/"></a>'
        '<h4 class="ttl">Item $i</h4></div>',
      );
    }
    buf.write('</body></html>');
    return ResponseBody.fromString(
      buf.toString(),
      200,
      headers: {
        Headers.contentTypeHeader: ['text/html; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
