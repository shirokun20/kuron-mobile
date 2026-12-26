import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/domain/entities/history.dart';
import 'package:nhasixapp/domain/entities/watch_progress.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/pages/history/widgets/history_card_shell.dart';
import 'package:nhasixapp/presentation/pages/history/widgets/history_item_widget.dart';
import 'package:nhasixapp/presentation/pages/history/widgets/watch_history_item_widget.dart';

void main() {
  final fixedNow = DateTime(2026, 12, 26, 12, 0, 0);

  Widget wrap(Widget child, {double width = 360}) {
    return MaterialApp(
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('en')],
      home: Scaffold(
        body: SizedBox(
          width: width,
          child: Padding(padding: const EdgeInsets.all(12), child: child),
        ),
      ),
    );
  }

  testWidgets('Reading and Watching cards share unified anatomy at 320dp', (
    tester,
  ) async {
    final reading = History(
      contentId: 'r1',
      sourceId: 'komikindo',
      title: 'Rumah Atap Yasking — Chapter 96 Very Long Title',
      coverUrl: '',
      totalPages: 60,
      lastPage: 18,
      lastViewed: fixedNow.subtract(const Duration(seconds: 4)),
    );
    final watching = WatchProgress(
      sourceId: 'hanime1',
      contentId: 'w1',
      chapterId: 'ep1',
      chapterTitle: 'Episode 1',
      title: 'Mizuhara Chizuru Short Clip Very Long Title',
      coverUrl: '',
      positionMs: 25000,
      durationMs: 243000,
      lastViewed: fixedNow.subtract(const Duration(minutes: 12)),
    );

    await tester.pumpWidget(
      wrap(
        Column(
          children: [
            HistoryItemWidget(
              history: reading,
              sourceLabel: 'KomikIndo',
              now: fixedNow,
              onTap: () {},
              onRemove: () {},
              onOpenDetail: () {},
            ),
            WatchHistoryItemWidget(
              progress: watching,
              sourceLabel: 'Hanime1',
              now: fixedNow,
              onTap: () {},
              onRemove: () {},
              onOpenDetail: () {},
            ),
          ],
        ),
        width: 320,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('4s ago'), findsOneWidget);
    expect(find.textContaining('12m ago'), findsOneWidget);
    expect(find.text('KomikIndo'), findsOneWidget);
    expect(find.text('Hanime1'), findsOneWidget);
    expect(find.text('Image not available'), findsNothing);
    expect(find.byKey(const Key('historyMutedPlaceholder')), findsNWidgets(2));
    expect(find.byKey(const Key('historyResumeButton')), findsNWidgets(2));
    expect(find.byKey(const Key('historyMoreButton')), findsNWidgets(2));

    // Shared 3.5dp progress bar height
    for (final bar in tester.widgetList<LinearProgressIndicator>(
      find.byKey(const Key('historyProgressBar')),
    )) {
      expect(bar.minHeight, UnifiedHistoryCard.progressBarHeight);
    }

    // Shared 34x34 circular resume button size
    for (final finder in [
      find.byKey(const Key('historyResumeButton')).first,
      find.byKey(const Key('historyResumeButton')).last,
    ]) {
      final size = tester.getSize(finder);
      expect(size.width, 34);
      expect(size.height, 34);
    }

    expect(tester.takeException(), isNull);
  });

  testWidgets('completed reading card shows Done pill and replay icon', (
    tester,
  ) async {
    final completed = History(
      contentId: 'r2',
      sourceId: 'mangadex',
      title: 'Klan',
      coverUrl: '',
      totalPages: 38,
      lastPage: 38,
      isCompleted: true,
      lastViewed: fixedNow.subtract(const Duration(days: 1)),
    );

    await tester.pumpWidget(
      wrap(
        HistoryItemWidget(
          history: completed,
          sourceLabel: 'MangaDex',
          now: fixedNow,
          onTap: () {},
          onRemove: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Done'), findsOneWidget);
    expect(find.textContaining('1d ago'), findsOneWidget);
    expect(find.byIcon(Icons.replay_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'completed card avoids hardcoded green in monochrome note theme',
    (tester) async {
      final completed = History(
        contentId: 'r3',
        sourceId: 'mangadex',
        title: 'Note Mode Item',
        coverUrl: '',
        totalPages: 10,
        lastPage: 10,
        isCompleted: true,
        lastViewed: fixedNow.subtract(const Duration(hours: 2)),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            colorScheme: const ColorScheme.light(
              surface: Color(0xFFF5F5F5),
              onSurface: Colors.black,
              primary: Colors.black,
            ),
          ),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('en')],
          home: Scaffold(
            body: HistoryItemWidget(
              history: completed,
              now: fixedNow,
              onTap: () {},
              onRemove: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final bar = tester.widget<LinearProgressIndicator>(
        find.byKey(const Key('historyProgressBar')),
      );
      final anim = bar.valueColor as AlwaysStoppedAnimation<Color>;
      expect(anim.value, Colors.black);
      expect(find.textContaining('2h ago'), findsOneWidget);
    },
  );

  testWidgets('overflow menu triggers Open Detail and Remove callbacks', (
    tester,
  ) async {
    var detailTapped = false;
    var removeTapped = false;
    final item = WatchProgress(
      sourceId: 'nekopoirn',
      contentId: 'w2',
      chapterId: 'ep1',
      title: 'Test Video',
      coverUrl: '',
      positionMs: 10000,
      durationMs: 60000,
      lastViewed: fixedNow.subtract(const Duration(days: 1)),
    );

    await tester.pumpWidget(
      wrap(
        WatchHistoryItemWidget(
          progress: item,
          now: fixedNow,
          onTap: () {},
          onOpenDetail: () => detailTapped = true,
          onRemove: () => removeTapped = true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('historyMoreButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(detailTapped, isTrue);

    await tester.tap(find.byKey(const Key('historyMoreButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(removeTapped, isTrue);
  });

  testWidgets('groupHistoryByDate buckets Today and Yesterday with count', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(
        Builder(
          builder: (context) {
            final groups = groupHistoryByDate<DateTime>(
              context,
              [
                fixedNow.subtract(const Duration(minutes: 5)),
                fixedNow.subtract(const Duration(hours: 1)),
                fixedNow.subtract(const Duration(days: 1)),
              ],
              (d) => d,
              now: fixedNow,
            );
            return Column(
              children: [
                for (final g in groups)
                  HistoryDateGroupHeader(label: g.label, count: g.items.length),
              ],
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('TODAY'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('YESTERDAY'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
  });
}
