// Dart reference tests for OpenSpec `native-source-engine` task 2.1.
//
// Pins the verification-only native searchForm/submitForm seam: typed field
// defaults, options and constraints survive the wire decode, invalid
// submissions surface verbatim per-field messages, cancellation reaches the
// executor, and unenrolled sources keep legacy routing (null = Dart path).
// Pure Dart: fake executor, no channel, no HTTP, no Flutter.
library;

import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:test/test.dart';

/// Engine `searchForm` wire shape for a nicomanga-like HTML source
/// (mirrors DefaultSourceEngine.executeSearchForm field mapping).
Map<String, Object?> nicomangaFormWire() => const <String, Object?>{
  'urlPattern': 'search',
  'fields': [
    {
      'id': 'query',
      'kind': 'text',
      'label': 'Search manga...',
      'queryParam': 'n',
      'defaultValue': '',
    },
    {'id': 'page', 'kind': 'page', 'queryParam': 'p', 'defaultValue': 1},
    {
      'id': 'status',
      'kind': 'select',
      'label': 'Status',
      'queryParam': 'st',
      'defaultValue': 'all',
      'options': [
        {'value': 'all', 'label': 'All'},
        {'value': 'ongoing', 'label': 'Ongoing'},
      ],
      'constraints': {'required': true},
    },
    {
      'id': 'minChapters',
      'kind': 'number',
      'label': 'Min chapters',
      'queryParam': 'mc',
      'defaultValue': 1,
      'constraints': {'min': 1, 'max': 999},
    },
  ],
};

/// Fake executor recording calls and cancellation hooks.
class FakeSearchExecutor implements NativeSearchExecutor {
  Map<String, Object?> formReply = const <String, Object?>{};
  Map<String, Object?> submitReply = const <String, Object?>{};
  int fetchSearchFormCalls = 0;
  int submitFormCalls = 0;
  int cancelHooksFired = 0;
  OnCancelRegister? lastOnCancel;

  @override
  Future<Map<String, Object?>> fetchSearchForm({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    OnCancelRegister? onCancel,
  }) async {
    fetchSearchFormCalls++;
    lastOnCancel = onCancel;
    onCancel?.call(() => cancelHooksFired++);
    return formReply;
  }

  @override
  Future<Map<String, Object?>> submitForm({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required Map<String, Object?> values,
    int page = 1,
    OnCancelRegister? onCancel,
  }) async {
    submitFormCalls++;
    lastOnCancel = onCancel;
    onCancel?.call(() => cancelHooksFired++);
    return submitReply;
  }

  @override
  Future<AdapterSearchResult> fetchSearch({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required SearchFilter filter,
    OnCancelRegister? onCancel,
  }) => throw UnimplementedError();

  @override
  Future<AdapterSearchResult> fetchTagFeed({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required Tag tag,
    required int page,
    OnCancelRegister? onCancel,
  }) => throw UnimplementedError();
}

void main() {
  group('NativeSearchFormMapper.fromSearchFormData', () {
    test('preserves kinds, typed defaults, options and constraints', () {
      final form = NativeSearchFormMapper.fromSearchFormData(
        nicomangaFormWire(),
      );

      expect(form.contract.urlPattern, 'search');
      expect(form.contract.fields.map((f) => f.id), [
        'query',
        'page',
        'status',
        'minChapters',
      ]);

      final query = form.contract.fields[0];
      expect(query.queryParam, 'n');
      expect(query.label, 'Search manga...');

      // page kinds become hidden transport fields, never shown inputs.
      final page = form.contract.fields[1];
      expect(page.queryParam, 'p');

      final status = form.contract.fields[2];
      expect(status.options.map((o) => o.value), ['all', 'ongoing']);

      // Typed defaults keep wire types: '' stays String, 1 stays num.
      expect(form.defaults['query'], '');
      expect(form.defaults['page'], 1);
      expect(form.defaults['minChapters'], 1);
      expect(form.defaults['status'], 'all');

      // Validation constraints preserved verbatim per field id.
      expect(form.constraints['status'], {'required': true});
      expect(form.constraints['minChapters'], {'min': 1, 'max': 999});
      expect(form.constraints.containsKey('query'), isFalse);
    });

    test('missing urlPattern falls back to search', () {
      final form = NativeSearchFormMapper.fromSearchFormData(
        const <String, Object?>{
          'fields': [
            {'id': 'q', 'kind': 'text'},
          ],
        },
      );
      expect(form.contract.urlPattern, 'search');
      expect(form.contract.fields.single.queryParam, 'q');
    });

    test('missing fields list throws FormatException', () {
      expect(
        () => NativeSearchFormMapper.fromSearchFormData(
          const <String, Object?>{},
        ),
        throwsFormatException,
      );
      expect(
        () => NativeSearchFormMapper.fromSearchFormData(const <String, Object?>{
          'fields': 'nope',
        }),
        throwsFormatException,
      );
    });

    test('field without id or kind throws FormatException', () {
      expect(
        () => NativeSearchFormMapper.fromSearchFormData(const <String, Object?>{
          'fields': [
            {'kind': 'text'},
          ],
        }),
        throwsFormatException,
      );
      expect(
        () => NativeSearchFormMapper.fromSearchFormData(const <String, Object?>{
          'fields': [
            {'id': 'q'},
          ],
        }),
        throwsFormatException,
      );
    });
  });

  group('NativeSearchFormMapper.fromSubmitData', () {
    test('invalid submission surfaces verbatim field errors', () {
      final outcome = NativeSearchFormMapper.fromSubmitData(
        data: const <String, Object?>{
          'valid': false,
          'fieldErrors': {'status': 'Required field', 'mc': 'Must be >= 1'},
        },
        sourceId: 'nicomanga',
        page: 1,
      );

      expect(outcome.valid, isFalse);
      expect(outcome.result, isNull);
      expect(outcome.fieldErrors, {
        'status': 'Required field',
        'mc': 'Must be >= 1',
      });
    });

    test('valid list data decodes items and pagination', () {
      final outcome = NativeSearchFormMapper.fromSubmitData(
        data: const <String, Object?>{
          'items': [
            {
              'id': '/manga1/a.html',
              'title': 'Case One',
              'coverUrl': 'https://img/x.jpg',
            },
          ],
          'pagination': {'hasNext': true, 'totalPages': 4},
        },
        sourceId: 'nicomanga',
        page: 2,
      );

      expect(outcome.valid, isTrue);
      expect(outcome.fieldErrors, isEmpty);
      expect(outcome.result!.items.single.title, 'Case One');
      expect(outcome.result!.hasNextPage, isTrue);
      expect(outcome.result!.totalPages, 4);
    });
  });

  group('native form seam gating (fake executor)', () {
    const revision = '1.3.5';
    const enrolled = NativeHomeRoutePolicy(
      verificationEnabled: true,
      enrolledSearchFormKeys: {'nicomanga@1.3.5:searchForm'},
    );

    test('unenrolled source keeps legacy routing (no executor call)', () async {
      final executor = FakeSearchExecutor()..formReply = nicomangaFormWire();
      final off = NativeHomeRoutePolicy(verificationEnabled: false);

      Future<NativeSearchForm?> viaPolicy(NativeHomeRoutePolicy policy) async {
        if (!policy.isSearchFormEnrolled('nicomanga', revision)) return null;
        final data = await executor.fetchSearchForm(
          sourceId: 'nicomanga',
          configRevision: revision,
          config: const {},
        );
        return NativeSearchFormMapper.fromSearchFormData(data);
      }

      expect(await viaPolicy(off), isNull);
      expect(await viaPolicy(const NativeHomeRoutePolicy()), isNull);
      expect(executor.fetchSearchFormCalls, 0);
    });

    test('enrolled source decodes form and fires cancellation hook', () async {
      final executor = FakeSearchExecutor()..formReply = nicomangaFormWire();

      final data = await executor.fetchSearchForm(
        sourceId: 'nicomanga',
        configRevision: revision,
        config: const {},
        onCancel: (register) => register(),
      );
      final form = NativeSearchFormMapper.fromSearchFormData(data);

      expect(enrolled.isSearchFormEnrolled('nicomanga', revision), isTrue);
      expect(executor.fetchSearchFormCalls, 1);
      expect(executor.cancelHooksFired, 1);
      expect(form.defaults['status'], 'all');
    });

    test(
      'submit invalid preserves errors, submit valid decodes list',
      () async {
        final executor = FakeSearchExecutor()
          ..submitReply = const <String, Object?>{
            'valid': false,
            'fieldErrors': {'status': 'Required field'},
          };

        var data = await executor.submitForm(
          sourceId: 'nicomanga',
          configRevision: revision,
          config: const {},
          values: const <String, Object?>{},
        );
        var outcome = NativeSearchFormMapper.fromSubmitData(
          data: data,
          sourceId: 'nicomanga',
          page: 1,
        );
        expect(outcome.valid, isFalse);
        expect(outcome.fieldErrors, {'status': 'Required field'});

        executor.submitReply = const <String, Object?>{
          'items': [
            {'id': '/manga1/a.html', 'title': 'Case One'},
          ],
          'pagination': {'hasNext': false, 'totalPages': 1},
        };
        data = await executor.submitForm(
          sourceId: 'nicomanga',
          configRevision: revision,
          config: const {},
          values: const <String, Object?>{'status': 'all'},
          page: 2,
        );
        outcome = NativeSearchFormMapper.fromSubmitData(
          data: data,
          sourceId: 'nicomanga',
          page: 2,
        );
        expect(outcome.valid, isTrue);
        expect(outcome.result!.items.single.id, '/manga1/a.html');
        expect(executor.submitFormCalls, 2);
      },
    );
  });
}
