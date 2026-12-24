import 'dart:convert';
import 'dart:io';

import 'package:bento_navi/main.dart';
import 'package:bento_navi/services/bento_service.dart';
import 'package:bento_navi/services/venue_search.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final data = File('assets/sports.json').readAsStringSync();
  final search = VenueSearch(data);

  test('47都道府県の位置と識別子を検証', () {
    final rows = jsonDecode(data) as List;
    final ids = <String>{}, areas = <String>{};
    for (final row in rows) {
      expect(ids.add(row['id']), isTrue);
      areas.add(RegExp(r'^(北海道|東京都|大阪府|京都府|.{2,3}?県)')
          .firstMatch(row['region'])![0]!);
      expect(row['lat'], inInclusiveRange(24, 46));
      expect(row['lon'], inInclusiveRange(122, 146));
    }
    expect(areas, hasLength(47));
  });

  test('愛称・旧名・読み・全角英数・語順から地域の正しい会場をオフラインで提示', () async {
    var calls = 0;
    final service = BentoService(client: MockClient((_) async {
      calls++;
      throw StateError('offline');
    }));
    addTearDown(service.dispose);
    for (final item in {
      'エスコン 北海道': '北広島市',
      '札幌ドーム': 'プレミストドーム',
      '宮城県 楽天生命パーク宮城': '仙台市',
      'はますた　神奈川': '横浜スタジアム',
      'ナゴヤドーム': 'バンテリン',
      'エコスタ 新潟県': '新潟市',
      '富山 アルペン': '富山市民球場',
      'こうしえん': '阪神甲子園球場',
      'ズムスタ': '広島市南区',
      '坊っちゃん球場': '松山市',
      'ＰａｙＰａｙドーム　福岡': '福岡市',
      '藤崎台　熊本': '熊本市',
      '宮崎県アイビー球場': 'アイビースタジアム',
      '生目の杜 野球場': 'アイビースタジアム',
      'さんまりん 宮崎市': 'サンマリンスタジアム',
      '沖縄県 奥武山球場': '那覇市',
      '味スタ': '調布市',
      '埼玉県　たまアリ': 'さいたま市',
    }.entries) {
      final places = await service.geocode(item.key);
      expect(places.first.displayName, contains(item.value), reason: item.key);
      expect(places.first.requiresConfirmation, isTrue, reason: item.key);
    }
    expect(calls, 0);
  });

  test('地名と競技種別では同じ地域の複数の候補を表示し自動確定しない', () {
    for (final query in ['宮崎市 球場', '宮崎市野球場', '球場 宮崎市', '宮崎県 宮崎市 野球場']) {
      final places = search.search(query);
      expect(places.length, greaterThan(2), reason: query);
      expect(
          places.every((p) =>
              p.displayName.contains('宮崎県宮崎市') && p.requiresConfirmation),
          isTrue,
          reason: query);
      expect(places.any((p) => p.displayName.contains('アイビースタジアム')), isTrue);
      expect(places.any((p) => p.displayName.contains('庭球場')), isFalse);
    }
    expect(search.search('ハマスタ 福岡県'), isEmpty);
    expect(search.search('サンマリン 熊本市'), isEmpty);
    expect(search.search('アイビー球場 佐賀'), isEmpty);
    expect(search.search('野球場'), isEmpty);
    expect(search.search('宮崎'), isEmpty);
    expect(search.search('宮崎市'), isEmpty);
    expect(search.search('東京駅'), isEmpty);
    for (final query in ['広島市 球場', '広島市野球場', '球場 広島市']) {
      final places = search.search(query);
      expect(places, isNotEmpty);
      expect(places.every((p) => p.displayName.contains('広島県広島市')), isTrue,
          reason: query);
    }
    expect(search.search('横浜スタジアム').single.requiresConfirmation, isFalse);
  });

  test('地図に登録された旧名を照合し、別の県や地名だけの一致は除外', () async {
    final service = BentoService(client: MockClient((r) async {
      expect(r.url.queryParameters['namedetails'], '1');
      return http.Response.bytes(
          utf8.encode(jsonEncode([
            for (final name in ['新名称, 佐賀県', '新名称, 長崎県', '別の施設, 佐賀県'])
              {
                'display_name': name,
                'lat': '33',
                'lon': '130',
                'namedetails': {
                  'old_name': name.startsWith('新') ? '架空球場' : '他の球場'
                }
              }
          ])),
          200);
    }));
    addTearDown(service.dispose);
    final places = await service.geocode('架空球場 佐賀県');
    expect(places.single.displayName, '新名称, 佐賀県');
    expect(places.single.requiresConfirmation, isTrue);
  });

  testWidgets('愛称1件でも選択を待ち、閉じると検索画面に戻る', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() async {
      final service = BentoService();
      try {
        await service.geocode('ハマスタ');
      } finally {
        service.dispose();
      }
    });
    await tester.pumpWidget(const BentoNaviApp());
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'ハマスタ');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('横浜スタジアム'), findsOneWidget);
    expect(find.textContaining('地図データで再検索'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('会場周辺を検索'), findsOneWidget);
  });
}
