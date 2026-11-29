import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/presentation/cubits/detail/detail_cubit.dart';
import 'package:nhasixapp/presentation/pages/detail/detail_screen.dart';
import 'package:nhasixapp/presentation/widgets/kuro_mascot.dart';

class _TestDetailCubit extends Cubit<DetailState> {
  _TestDetailCubit(super.initialState);

  void emitState(DetailState next) => emit(next);
}

void main() {
  final now = DateTime(2026, 11, 30);
  final content = Content(
    id: 'series-1',
    sourceId: 'mangafire',
    title: 'Test Series',
    coverUrl: '',
    tags: const [],
    artists: const [],
    characters: const [],
    parodies: const [],
    groups: const [],
    language: 'en',
    pageCount: 10,
    imageUrls: const [],
    uploadDate: now,
  );

  group('DetailScreen.shouldRebuildDetailBody', () {
    test('skips DetailReaderReady and DetailActionFailure as current state',
        () {
      final opening = DetailOpeningChapter(
        content: content,
        isFavorited: false,
        lastUpdated: now,
      );
      final ready = DetailReaderReady(
        chapterContent: content.copyWith(id: 'ch-1'),
        content: content,
        isFavorited: false,
        lastUpdated: now,
      );
      final failure = DetailActionFailure(
        message: 'err',
        content: content,
        isFavorited: false,
        lastUpdated: now,
      );

      expect(DetailScreen.shouldRebuildDetailBody(opening, ready), isFalse);
      expect(DetailScreen.shouldRebuildDetailBody(opening, failure), isFalse);
    });

    test('rebuilds when exiting DetailReaderReady/DetailActionFailure to DetailLoaded',
        () {
      final loaded = DetailLoaded(
        content: content,
        isFavorited: false,
        lastUpdated: now,
      );
      final ready = DetailReaderReady(
        chapterContent: content.copyWith(id: 'ch-1'),
        content: content,
        isFavorited: false,
        lastUpdated: now,
      );
      final failure = DetailActionFailure(
        message: 'err',
        content: content,
        isFavorited: false,
        lastUpdated: now,
      );

      expect(DetailScreen.shouldRebuildDetailBody(ready, loaded), isTrue);
      expect(DetailScreen.shouldRebuildDetailBody(failure, loaded), isTrue);
    });
  });

  testWidgets(
      'unmounts KuroLoading overlay after DetailOpeningChapter -> DetailReaderReady -> DetailLoaded',
      (tester) async {
    final loaded = DetailLoaded(
      content: content,
      isFavorited: false,
      lastUpdated: now,
    );
    final cubit = _TestDetailCubit(loaded);

    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider.value(
          value: cubit,
          child: BlocListener<_TestDetailCubit, DetailState>(
            listener: (context, state) {
              if (state is DetailReaderReady) {
                cubit.emitState(loaded);
              }
            },
            child: BlocBuilder<_TestDetailCubit, DetailState>(
              buildWhen: DetailScreen.shouldRebuildDetailBody,
              builder: (context, state) {
                return Stack(
                  children: [
                    const Text('Detail Body'),
                    if (state is DetailOpeningChapter)
                      const KuroLoading(size: 96),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );

    expect(find.byType(KuroLoading), findsNothing);

    cubit.emitState(
      DetailOpeningChapter(
        content: content,
        isFavorited: false,
        lastUpdated: now,
      ),
    );
    await tester.pump();
    expect(find.byType(KuroLoading), findsOneWidget);

    cubit.emitState(
      DetailReaderReady(
        chapterContent: content.copyWith(id: 'ch-1'),
        content: content,
        isFavorited: false,
        lastUpdated: now,
      ),
    );
    await tester.pump();

    expect(find.byType(KuroLoading), findsNothing);
    await cubit.close();
  });
}
