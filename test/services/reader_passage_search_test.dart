import 'package:flutter_test/flutter_test.dart';
import 'package:yunchuang/services/reader_passage_search.dart';

void main() {
  test('bounded matching returns first and most recent snippets in order', () {
    final search = ReadPassageSearch(bookId: 8, query: '方源');
    search.add((id: 1, title: '最初', text: '方源一。方源二。方源三。方源四。'));
    const text = '正好看到方源。这里是后文方源身份。';
    search.add((id: 2, title: '当前', text: text), readEnd: text.indexOf('。'));
    expect(search.first?.locator.chapterId, 1);
    expect(search.first?.locator.textOffsetStart, 0);
    expect(search.recent, hasLength(3));
    expect(search.recent.first.locator.chapterId, 2);
    expect(search.recent.first.excerpt, '正好看到方源');
    expect(search.recent.first.locator.contextAfter, isNull);
    expect(search.recent[1].locator.textOffsetStart, '方源一。方源二。方源三。'.length);
    expect(
      search.recent.map((entry) => entry.excerpt).join(),
      isNot(contains('后文')),
    );
  });

  test(
    'search treats pattern characters literally and excludes crossing cutoff',
    () {
      final search = ReadPassageSearch(bookId: 8, query: 'a.*');
      search.add((id: 1, title: '当前', text: 'ABC a.*'), readEnd: 6);
      expect(search.first, isNull);
    },
  );

  test(
    'stale chapter recovers a distinct original quote without guessing repeat',
    () {
      final search = StalePassageSearch(
        bookId: 8,
        exactAnchor: '长长青藤上的旧日信笺随风飘走了',
      );
      search.add((id: 2, title: '新章', text: '序言。长长青藤上的旧日信笺随风飘走了。'));
      expect(search.result?.chapterId, 2);
      expect(search.result?.textOffsetStart, 3);
      search.add((id: 3, title: '另一章', text: '长长青藤上的旧日信笺随风飘走了。'));
      expect(search.result, isNull);
      expect(search.ambiguous, isTrue);
    },
  );

  test('adjacent text disambiguates a short anchor after re-chaptering', () {
    final search = StalePassageSearch(
      bookId: 8,
      exactAnchor: '方源',
      contextAfter: '走进了昏暗的书库。',
    );
    search.add((id: 10, title: '移除原句', text: '方源去了别处。'));
    expect(search.result, isNull);
    search.add((id: 20, title: '合并章', text: '方源走进了昏暗的书库。'));
    expect(search.result?.chapterId, 20);
    expect(search.result?.textOffsetStart, 0);
  });
}
