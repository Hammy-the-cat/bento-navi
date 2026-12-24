import 'package:bento_navi/models/shop.dart';
import 'package:bento_navi/screens/home_screen.dart';
import 'package:bento_navi/services/bento_service.dart';
import 'package:bento_navi/services/favorite_places.dart';
import 'package:bento_navi/services/place_directory.dart';
import 'package:bento_navi/widgets/shop_markers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

const venue = Place(
    displayName: 'アイビースタジアム（宮崎県宮崎市）',
    lat: 31.94335,
    lon: 131.37,
    isSportsVenue: true);

class _LocalService extends BentoService {
  final searches = <(double, double, int)>[];
  final queries = <String>[];
  Map<String, List<FacilityEntry>>? loaded;
  @override
  Future<Map<String, List<FacilityEntry>>> facilities(String pref) async {
    return loaded ??= await super.facilities(pref);
  }

  @override
  Future<void> warmUp() async {}
  @override
  Future<List<Place>> suggestPlaces(String input) async {
    queries.add(input);
    return [venue];
  }

  @override
  Future<List<Shop>> searchShops(double lat, double lon,
      {int radiusMeters = 1000,
      void Function(List<Shop>)? onInitialResults,
      void Function(String)? onNotice}) async {
    searches.add((lat, lon, radiusMeters));
    return [
      if (radiusMeters == 10000)
        const Shop(
            name: 'テストのお弁当屋さん',
            category: ShopCategory.bentoDeli,
            lat: 31.99,
            lon: 131.37,
            distanceMeters: 5220)
    ];
  }
}

Future<void> tap(WidgetTester t, Finder target) async {
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets('地図でタップした場所に名前を付けて周辺検索する', (t) async {
    final service = _LocalService();
    await t.pumpWidget(MaterialApp(home: HomeScreen(service: service)));
    await t.pumpAndSettle();
    await tap(t, find.text('地図で指定'));
    expect(service.searches, isEmpty);
    await t.tapAt(t.getCenter(find.byType(FlutterMap)) + const Offset(12, 12));
    await t.pump(const Duration(milliseconds: 450));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '球場の正面入口');
    await tap(t, find.text('この地点の周辺を検索'));
    expect(find.text('球場の正面入口'), findsOneWidget);
    final point = service.searches.single;
    expect(point.$1, lessThan(36.4));
    expect(point.$2, greaterThan(137.3));
    await tap(t, find.byTooltip('お気に入りに追加'));
    final saved = (await FavoritePlaces.load()).single;
    expect((saved.lat, saved.lon), (point.$1, point.$2));
  });
  testWidgets('都道府県と市と種別を選び、施設から周辺検索できる', (t) async {
    final service = _LocalService();
    await t.runAsync(() async {
      await service.facilities('宮崎県');
    });
    await t.pumpWidget(MaterialApp(home: HomeScreen(service: service)));
    await t.pumpAndSettle();
    await tap(t, find.text('地域・施設'));
    for (final text in ['宮崎県', '宮崎市']) {
      await t.enterText(find.byType(TextField), text);
      await t.pumpAndSettle();
      await tap(t, find.widgetWithText(ListTile, text));
    }
    await tap(t, find.widgetWithText(ChoiceChip, '野球場'));
    await t.enterText(find.byType(TextField), 'アイビー');
    await t.pumpAndSettle();
    await tap(t, find.textContaining('アイビースタジアム').first);
    expect(service.searches.single.$1, closeTo(31.94335, 0.001));
    expect(find.text('会場を変更'), findsOneWidget);
  });
  test('端末内の部分一致・略称・県名を使い、学校と競技施設を提案する', () async {
    final service = BentoService();
    addTearDown(service.dispose);
    expect(await service.suggestPlaces('ア'), isEmpty);
    for (final query in [
      'アイビ',
      '宮崎市 球場',
      'ハマスタ',
      '深浦中　青森県西津軽郡',
      '帯山中 熊本',
      '市場中 神奈川'
    ]) {
      final result = await service.suggestPlaces(query);
      expect(result, isNotEmpty, reason: query);
      expect(result.length, lessThanOrEqualTo(5));
      if (query == 'アイビ') expect(result.first.title, contains('アイビースタジアム'));
      if (query.contains('深浦')) expect(result.first.title, contains('深浦中学校'));
      if (query.contains('宮崎市')) {
        expect(result.every((p) => p.address.contains('宮崎市')), isTrue);
      }
    }
  });

  test('47都道府県から市区町村・施設種別に絞り込める', () async {
    final service = BentoService();
    addTearDown(service.dispose);
    expect((await PlaceDirectory.load()).prefectures.toSet(), hasLength(47));
    for (final pref in (await PlaceDirectory.load()).prefectures) {
      final groups = await service.facilities(pref);
      expect(groups.keys.where((k) => k != 'その他の地域'), isNotEmpty, reason: pref);
      expect(
          groups.values
              .expand((list) => list)
              .every((e) => e.place.address.startsWith(pref)),
          isTrue,
          reason: pref);
    }
    final places = (await service.facilities('宮崎県'))['宮崎市']!;
    expect(
        places.any((e) =>
            e.type == Facility.baseball && e.place.title.contains('アイビースタジアム')),
        isTrue);
    expect(places.any((e) => e.type == Facility.school), isTrue);
    final towns = await service.facilities('青森県');
    expect(
        towns['西津軽郡深浦町']!.any((e) => e.place.title.contains('深浦中学校')), isTrue);
  });

  testWidgets('地図で同じ位置の店舗をまとめ、一覧から個別に選択できる', (t) async {
    Shop? selected;
    final shops = [
      for (var i = 0; i < 100; i++)
        Shop(
            name: 'お弁当店$i',
            category: ShopCategory.bentoDeli,
            lat: 35.1,
            lon: 139.1,
            distanceMeters: 150)
    ];
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: FlutterMap(
                options: const MapOptions(
                    initialCenter: LatLng(35.1, 139.1), initialZoom: 11),
                children: [
          ShopMarkers(shops: shops, onTap: (s) => selected = s)
        ]))));
    await t.pumpAndSettle();
    await tap(t, find.text('100'));
    await tap(t, find.text('お弁当店2'));
    expect(selected, shops[2]);
  });
  testWidgets('候補のタップで即検索し、0件なら5・10kmへ拡張、保存・再検索・削除できる', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(375, 812);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final service = _LocalService();
    await t.pumpWidget(MaterialApp(home: HomeScreen(service: service)));
    await t.pumpAndSettle();
    await tap(t, find.text('3km'));
    await t.enterText(find.byType(TextField), 'アイ');
    await t.pump(const Duration(milliseconds: 70));
    await t.enterText(find.byType(TextField), 'アイビ');
    await t.pump(const Duration(milliseconds: 240));
    await t.pumpAndSettle();
    expect(service.queries, ['アイビ']);
    expect(service.searches, isEmpty);
    await tap(t, find.text(venue.title));
    expect(find.text('会場周辺を検索'), findsNothing);
    expect(service.searches.single, (venue.lat, venue.lon, 3000));
    await tap(t, find.text('5kmに広げる'));
    await tap(t, find.text('10kmに広げる'));
    expect(service.searches.map((r) => r.$3), [3000, 5000, 10000]);
    expect(find.text('テストのお弁当屋さん'), findsOneWidget);
    await tap(t, find.byTooltip('お気に入りに追加'));
    expect((await FavoritePlaces.load()).single.locationKey, venue.locationKey);
    await tap(t, find.byTooltip('ホームに戻る'));
    expect(find.text('お気に入り'), findsOneWidget);
    await tap(t, find.text(venue.title).first);
    expect(service.searches.last, (venue.lat, venue.lon, 1000));
    await tap(t, find.byTooltip('お気に入りから削除'));
    expect(await FavoritePlaces.load(), isEmpty);
    await tap(t, find.text('会場を変更'));
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text,
        venue.title);
  });
}
