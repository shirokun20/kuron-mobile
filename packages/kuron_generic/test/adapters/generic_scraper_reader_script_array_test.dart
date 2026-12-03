library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/src/adapters/generic_scraper_adapter.dart';
import 'package:kuron_generic/src/parsers/generic_html_parser.dart';
import 'package:kuron_generic/src/url_builder/generic_url_builder.dart';
import 'package:logger/logger.dart';
import 'package:test/test.dart';

void main() {
  const baseUrl = 'https://mangakatana.com';

  GenericScraperAdapter buildAdapter(Dio dio) {
    final logger = Logger(level: Level.off);
    return GenericScraperAdapter(
      dio: dio,
      urlBuilder: const GenericUrlBuilder(baseUrl: baseUrl),
      parser: GenericHtmlParser(logger: logger),
      logger: logger,
      sourceId: 'mangakatana',
    );
  }

  test(
    'extracts image URLs from inline JS array via scriptArrayRegex',
    () async {
      final dio = Dio(BaseOptions(baseUrl: baseUrl));
      final adapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
      const readerHtml = '''
<!DOCTYPE html>
<html>
<body>
  <div id="imgs">
    <div class="wrap_img"><img data-src="#" alt="page 1"/></div>
    <div class="wrap_img"><img data-src="#" alt="page 2"/></div>
  </div>
  <script>
    var ytaw=['https://i1.mangakatana.com/token/abc/0.jpg',];
    var thzq=['https://i1.mangakatana.com/token/abc/0.jpg','https://i1.mangakatana.com/token/abc/1.jpg','https://i1.mangakatana.com/token/def/2.jpg',];
  </script>
</body>
</html>
''';
      adapter.onGet(
        '$baseUrl/manga/kindergarten-wars.26652/c149',
        (server) => server.reply(200, readerHtml),
      );

      final scraper = buildAdapter(dio);
      final rawConfig = <String, dynamic>{
        'source': 'mangakatana',
        'baseUrl': baseUrl,
        'scraper': {
          'enabled': true,
          'urlPatterns': {'chapter': '/manga/{id}'},
          'selectors': {
            'reader': {
              'scriptArrayRegex': r'var\s+thzq\s*=\s*\[(.*?)\]\s*;',
              'images': {
                'selector': '#imgs .wrap_img img',
                'attribute': 'data-src',
              },
            },
          },
        },
      };

      final result = await scraper.fetchChapterImages(
        'kindergarten-wars.26652/c149',
        rawConfig,
      );

      expect(result, isNotNull);
      expect(result!.images, [
        'https://i1.mangakatana.com/token/abc/0.jpg',
        'https://i1.mangakatana.com/token/abc/1.jpg',
        'https://i1.mangakatana.com/token/def/2.jpg',
      ]);
    },
  );

  test('mangakatana config parses multi-item list with pagination and multi-chapter detail', () async {
    final configFile = File(
      '/Users/asix/Documents/ektensi/kuron-extensions/config/en/mangakatana-config.json',
    );
    if (!configFile.existsSync()) return;
    final rawConfig =
        json.decode(configFile.readAsStringSync()) as Map<String, dynamic>;

    final dio = Dio(BaseOptions(baseUrl: baseUrl));
    final adapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
    const listHtml = '''
<!DOCTYPE html><html><body>
  <div id="book_list">
    <div class="item">
      <div class="media"><div class="wrap_img"><a href="https://mangakatana.com/manga/aishiteru-uso-dakedo.10797"><img src="https://mangakatana.com/imgs/cover/1.jpg"/></a></div></div>
      <div class="text"><h3 class="title"><a href="https://mangakatana.com/manga/aishiteru-uso-dakedo.10797">Aishiteru</a></h3></div>
    </div>
    <div class="item">
      <div class="media"><div class="wrap_img"><a href="https://mangakatana.com/manga/kindergarten-wars.26652"><img src="https://mangakatana.com/imgs/cover/2.jpg"/></a></div></div>
      <div class="text"><h3 class="title"><a href="https://mangakatana.com/manga/kindergarten-wars.26652">Kindergarten Wars</a></h3></div>
    </div>
  </div>
  <ul class="uk-pagination">
    <li class="uk-active"><span class="page-numbers current">1</span></li>
    <li><a class="page-numbers" href="https://mangakatana.com/manga/page/2">2</a></li>
    <li><a class="next page-numbers" href="https://mangakatana.com/manga/page/2">&gt;</a></li>
  </ul>
</body></html>
''';
    const detailHtml = '''
<!DOCTYPE html><html><body>
  <h1 class="heading">Kindergarten Wars</h1>
  <div class="cover"><img src="https://mangakatana.com/imgs/cover/09c/22/f41d0.jpg"/></div>
  <ul class="meta d-table">
    <li><div class="value authors"><a class="author" href="https://mangakatana.com/author/yuu-chiba.16175">Yuu Chiba</a></div></li>
    <li><div class="value"><div class="genres"><a href="https://mangakatana.com/genre/action">Action</a><a href="https://mangakatana.com/genre/comedy">Comedy</a></div></div></li>
    <li><div class="value status ongoing">Ongoing</div></li>
  </ul>
  <div class="summary"><p>Kindergarten synopsis.</p></div>
  <div class="chapters"><table class="uk-table"><tbody>
    <tr><td><div class="chapter"><a href="https://mangakatana.com/manga/kindergarten-wars.26652/c149">Chapter 149: The Great Reset</a></div></td><td><div class="update_time">Dec-03-2026</div></td></tr>
    <tr><td><div class="chapter"><a href="https://mangakatana.com/manga/kindergarten-wars.26652/c148">Chapter 148: Good</a></div></td><td><div class="update_time">Nov-26-2026</div></td></tr>
    <tr><td><div class="chapter"><a href="https://mangakatana.com/manga/kindergarten-wars.26652/c147">Chapter 147: Start</a></div></td><td><div class="update_time">Nov-19-2026</div></td></tr>
  </tbody></table></div>
</body></html>
''';
    const htmlHeaders = {
      Headers.contentTypeHeader: ['text/html; charset=utf-8'],
    };
    adapter.onGet(
      '$baseUrl/manga/page/1',
      (server) => server.reply(200, listHtml, headers: htmlHeaders),
    );
    adapter.onGet(
      '$baseUrl/manga/kindergarten-wars.26652',
      (server) => server.reply(200, detailHtml, headers: htmlHeaders),
    );

    final scraper = buildAdapter(dio);
    final list = await scraper.search(const SearchFilter(page: 1), rawConfig);
    expect(list.items, hasLength(2));
    expect(list.hasNextPage, isTrue);

    final detail = await scraper.fetchDetail(
      'kindergarten-wars.26652',
      rawConfig,
    );
    expect(detail.content.title, 'Kindergarten Wars');
    expect(detail.content.chapters, hasLength(3));
    expect(detail.content.chapters!.first.id, 'kindergarten-wars.26652/c149');
  });

  test('mangago config parses multi-item list with pagination and multi-chapter detail', () async {
    final configFile = File(
      '/Users/asix/Documents/ektensi/kuron-extensions/config/en/mangago-config.json',
    );
    if (!configFile.existsSync()) return;
    final rawConfig =
        json.decode(configFile.readAsStringSync()) as Map<String, dynamic>;
    const mgBase = 'https://www.mangago.me';
    final dio = Dio(BaseOptions(baseUrl: mgBase));
    final adapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
    final logger = Logger(level: Level.off);
    final scraper = GenericScraperAdapter(
      dio: dio,
      urlBuilder: const GenericUrlBuilder(baseUrl: mgBase),
      parser: GenericHtmlParser(logger: logger),
      logger: logger,
      sourceId: 'mangago',
    );

    const listHtml = '''
<!DOCTYPE html><html><body>
  <ul id="search_list">
    <li>
      <a href="https://www.mangago.me/read-manga/lookism/" class="thm-effect" title="Lookism"><img src="https://i8.mangapicgallery.com/r/coverlink/a.jpg"/></a>
      <h2><a href="https://www.mangago.me/read-manga/lookism/">Lookism</a></h2>
    </li>
    <li>
      <a href="https://www.mangago.me/read-manga/i_just_went_for_a_health_checkup/" class="thm-effect" title="Health Checkup"><img src="https://i2.mangapicgallery.com/r/coverlink/b.jpg"/></a>
      <h2><a href="https://www.mangago.me/read-manga/i_just_went_for_a_health_checkup/">I Just Went for a Health Checkup</a></h2>
    </li>
  </ul>
  <div class="pagination" total="455"><ol>
    <li class="current"><a href="https://www.mangago.me/list/latest/all/1/"><span>1</span></a></li>
    <li><a href="https://www.mangago.me/list/latest/all/2/"><span>2</span></a></li>
  </ol></div>
</body></html>
''';
    const detailHtml = '''
<!DOCTYPE html><html><body>
  <div class="w-title"><h1>I Just Went for a Health Checkup</h1></div>
  <div class="cover"><img src="https://i2.mangapicgallery.com/r/coverlink/b.jpg"/></div>
  <div class="manga_info">
    <a href="https://www.mangago.me/r/l_search/?name=Taenggeul">Taenggeul</a>
    <a href="https://www.mangago.me/genre/Yaoi/">Yaoi</a>
  </div>
  <div class="manga_summary">Summary text</div>
  <table id="chapter_table">
    <tr><td><h4><a class="chico" href="https://www.mangago.me/read-manga/i_just_went_for_a_health_checkup/uu/nml_chapter-20/pg-1/"><b>Ch.20</b></a></h4></td><td class="no"></td><td class="no">Dec 2, 2026</td></tr>
    <tr><td><h4><a class="chico" href="https://www.mangago.me/read-manga/i_just_went_for_a_health_checkup/uu/nml_chapter-19/pg-1/"><b>Ch.19</b></a></h4></td><td class="no"></td><td class="no">Nov 25, 2026</td></tr>
  </table>
</body></html>
''';
    const htmlHeaders = {
      Headers.contentTypeHeader: ['text/html; charset=utf-8'],
    };
    adapter.onGet(
      '$mgBase/list/latest/all/1/',
      (server) => server.reply(200, listHtml, headers: htmlHeaders),
    );
    adapter.onGet(
      '$mgBase/read-manga/i_just_went_for_a_health_checkup/',
      (server) => server.reply(200, detailHtml, headers: htmlHeaders),
    );

    final list = await scraper.search(const SearchFilter(page: 1), rawConfig);
    expect(list.items, hasLength(2));
    expect(list.hasNextPage, isTrue);

    final detail = await scraper.fetchDetail(
      'i_just_went_for_a_health_checkup',
      rawConfig,
    );
    expect(detail.content.title, 'I Just Went for a Health Checkup');
    expect(detail.content.chapters, hasLength(2));
    expect(
      detail.content.chapters!.first.id,
      '/read-manga/i_just_went_for_a_health_checkup/uu/nml_chapter-20/pg-1/',
    );
  });

  test('mangago config parses genreSearch and genreSearchPage with data-src covers and pagination', () async {
    final configFile = File(
      '/Users/asix/Documents/ektensi/kuron-extensions/config/en/mangago-config.json',
    );
    if (!configFile.existsSync()) return;
    final rawConfig =
        json.decode(configFile.readAsStringSync()) as Map<String, dynamic>;
    const mgBase = 'https://www.mangago.me';
    final dio = Dio(BaseOptions(baseUrl: mgBase));
    final adapter = DioAdapter(dio: dio, matcher: const UrlRequestMatcher());
    final logger = Logger(level: Level.off);
    final scraper = GenericScraperAdapter(
      dio: dio,
      urlBuilder: const GenericUrlBuilder(baseUrl: mgBase),
      parser: GenericHtmlParser(logger: logger),
      logger: logger,
      sourceId: 'mangago',
    );

    const genrePage1Html = '''
<!DOCTYPE html><html><body>
  <div class="genre_page multi_genre" id="left_side">
    <div class="pic_list">
      <div class="flex1 listitem">
        <div class="updatesli">
          <div class="left">
            <a class="thm-effect lazy" href="https://www.mangago.me/read-manga/annarasumanara/" title="Annarasumanara Manhwa">
              <img class="showdesc" data-src="https://i4.mangapicgallery.com/r/coverlink/cover1.jpg" src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"/>
            </a>
          </div>
          <span class="title">
            <a href="https://www.mangago.me/read-manga/annarasumanara/" title="Annarasumanara Manhwa">Annarasumanara Manhwa</a>
          </span>
        </div>
      </div>
      <div class="flex1 listitem">
        <div class="updatesli">
          <div class="left">
            <a class="thm-effect lazy" href="https://www.mangago.me/read-manga/bastard_hwang_youngchan/" title="Bastard">
              <img class="showdesc" data-src="https://i1.mangapicgallery.com/r/coverlink/cover2.jpg" src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"/>
            </a>
          </div>
          <span class="title">
            <a href="https://www.mangago.me/read-manga/bastard_hwang_youngchan/" title="Bastard">Bastard</a>
          </span>
        </div>
      </div>
    </div>
    <div class="pagination" total="417">
      <div><ol>
        <li class="current"><a class="transform" href="https://www.mangago.me/genre/Webtoons/1/?f=1&amp;o=1&amp;e="><span>1</span></a></li>
        <li><a class="transform" href="https://www.mangago.me/genre/Webtoons/2/?f=1&amp;o=1&amp;e="><span>2</span></a></li>
        <li class="gap"><span>..</span></li>
        <li><a href="https://www.mangago.me/genre/Webtoons/417/?f=1&amp;o=1&amp;e="><span>417</span></a></li>
      </ol></div>
    </div>
  </div>
</body></html>
''';
    const genrePage2Html = '''
<!DOCTYPE html><html><body>
  <div class="genre_page multi_genre" id="left_side">
    <div class="pic_list">
      <div class="flex1 listitem">
        <div class="updatesli">
          <div class="left">
            <a class="thm-effect lazy" href="https://www.mangago.me/read-manga/feng_shen_ji/" title="Feng Shen Ji">
              <img class="showdesc" data-src="https://i1.mangapicgallery.com/r/coverlink/cover3.jpg" src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"/>
            </a>
          </div>
          <span class="title">
            <a href="https://www.mangago.me/read-manga/feng_shen_ji/" title="Feng Shen Ji">Feng Shen Ji</a>
          </span>
        </div>
      </div>
    </div>
    <div class="pagination" total="417">
      <div><ol>
        <li><a class="transform" href="https://www.mangago.me/genre/Webtoons/1/?f=1&amp;o=1&amp;e="><span>1</span></a></li>
        <li class="current"><a class="transform" href="https://www.mangago.me/genre/Webtoons/2/?f=1&amp;o=1&amp;e="><span>2</span></a></li>
        <li><a class="transform" href="https://www.mangago.me/genre/Webtoons/3/?f=1&amp;o=1&amp;e="><span>3</span></a></li>
        <li class="gap"><span>..</span></li>
        <li><a href="https://www.mangago.me/genre/Webtoons/417/?f=1&amp;o=1&amp;e="><span>417</span></a></li>
      </ol></div>
    </div>
  </div>
</body></html>
''';
    const htmlHeaders = {
      Headers.contentTypeHeader: ['text/html; charset=utf-8'],
    };
    adapter.onGet(
      '$mgBase/genre/webtoons/1/',
      (server) => server.reply(200, genrePage1Html, headers: htmlHeaders),
    );
    adapter.onGet(
      '$mgBase/genre/Webtoons/2/?f=1&o=1&e=',
      (server) => server.reply(200, genrePage2Html, headers: htmlHeaders),
    );
    adapter.onGet(
      '$mgBase/genre/webtoons/2/',
      (server) => server.reply(200, genrePage2Html, headers: htmlHeaders),
    );

    final page1 = await scraper.search(
      const SearchFilter(
        query: '',
        page: 1,
        includeTags: [FilterItem(id: 0, name: 'webtoons', type: 'tag')],
      ),
      rawConfig,
    );
    expect(page1.items, hasLength(2));
    expect(page1.items.first.id, 'annarasumanara');
    expect(page1.items.first.title, 'Annarasumanara Manhwa');
    expect(
      page1.items.first.coverUrl,
      'https://i4.mangapicgallery.com/r/coverlink/cover1.jpg',
    );
    expect(page1.hasNextPage, isTrue);
    expect(page1.totalPages, 417);

    final page2 = await scraper.search(
      const SearchFilter(
        query: '',
        page: 2,
        includeTags: [FilterItem(id: 0, name: 'webtoons', type: 'tag')],
      ),
      rawConfig,
    );
    expect(page2.items, hasLength(1));
    expect(page2.items.first.id, 'feng_shen_ji');
    expect(page2.items.first.title, 'Feng Shen Ji');
    expect(
      page2.items.first.coverUrl,
      'https://i1.mangapicgallery.com/r/coverlink/cover3.jpg',
    );
    expect(page2.hasNextPage, isTrue);
    expect(page2.totalPages, 417);
  });
}
