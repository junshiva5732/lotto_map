// 역·지역 검색 + 명당 공유 화면 시험 (에뮬레이터에서 직접 실행).
// "SHOT:이름" 이 출력되면 바깥 스크립트가 adb screencap 으로 화면을 저장한다.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:lotto_map/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> wait(WidgetTester t, double sec) async {
    final end = DateTime.now().add(Duration(milliseconds: (sec * 1000).round()));
    while (DateTime.now().isBefore(end)) {
      await t.pump(const Duration(milliseconds: 100));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  Future<void> shot(WidgetTester t, String name, {bool back = false}) async {
    await wait(t, 2.5);
    // ignore: avoid_print
    print('SHOT:$name${back ? ':BACK' : ''}');
    await wait(t, back ? 5 : 3);
  }

  Finder field() => find.byType(TextField).first;

  Future<void> typeQ(WidgetTester t, String q) async {
    await t.tap(field());
    await wait(t, .5);
    await t.enterText(field(), q);
    await wait(t, 1);
  }

  // 공유 글 폐점 표시만 빠르게 볼 때: --dart-define=ONLY_SHARE=true
  const onlyShare = bool.fromEnvironment('ONLY_SHARE');

  Future<void> shareFromSheet(WidgetTester t, String name, String shotName) async {
    await typeQ(t, name);
    await t.tap(find.widgetWithText(ListTile, name).first);
    await wait(t, 2);
    await t.tap(find.byIcon(Icons.share_outlined).last);
    await shot(t, shotName, back: true);
    // 시트 닫기
    await t.tapAt(const Offset(200, 200));
    await wait(t, 1);
  }

  testWidgets('share closed / open store', (t) async {
    app.main();
    final end = DateTime.now().add(const Duration(seconds: 40));
    while (find.byType(TextField).evaluate().isEmpty && DateTime.now().isBefore(end)) {
      await wait(t, 1);
    }
    await wait(t, 4);
    await shareFromSheet(t, '로또복권대치점', '14_share_closed');
    await shareFromSheet(t, '바이복', '15_share_open');
  }, skip: !onlyShare);

  testWidgets('search + share', skip: onlyShare, (t) async {
    app.main();
    // 스플래시·데이터 로딩
    final end = DateTime.now().add(const Duration(seconds: 40));
    while (find.byType(TextField).evaluate().isEmpty && DateTime.now().isBefore(end)) {
      await wait(t, 1);
    }
    await wait(t, 4);
    expect(field(), findsOneWidget);

    // 1. 강남역 → 목록 → 탭
    await typeQ(t, '강남역');
    await shot(t, '01_gangnam_station_list');
    final tile = find.widgetWithText(ListTile, '강남역').first;
    // ignore: avoid_print
    print('first tile subtitle check: ${find.descendant(of: tile, matching: find.byType(Text)).evaluate().map((e) => (e.widget as Text).data).toList()}');
    await t.tap(tile);
    await shot(t, '02_gangnam_station_map');

    // 2. 엔터로 이동
    for (final (i, q) in [(3, '서면역'), (4, '역삼동'), (5, '관악구'), (6, '서울'), (7, '홍대입구역')]) {
      await typeQ(t, q);
      if (q == '서울') await shot(t, '0${i}a_seoul_list');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await shot(t, '0${i}_$i');
    }

    // 3. "강남" 엔터 → 판매점 결과
    await typeQ(t, '강남');
    await shot(t, '08a_gangnam_list');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await shot(t, '08_gangnam_store_results');

    // 4. 판매점 하나 골라 아래 시트 → 공유
    await typeQ(t, '로또복권대치점');
    await t.tap(find.widgetWithText(ListTile, '로또복권대치점').first);
    await shot(t, '09_store_sheet');
    await t.tap(find.byIcon(Icons.share_outlined).last);
    await shot(t, '10_share_sheet_from_sheet', back: true);

    // 5. 상세 화면 → 상단 공유
    await t.tap(find.textContaining('상세 ·').first);
    await shot(t, '11_detail');
    await t.tap(find.byIcon(Icons.share_outlined).first);
    await shot(t, '12_share_sheet_from_detail', back: true);
  });
}
