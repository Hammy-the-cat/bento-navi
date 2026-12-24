# 会場検索用データの更新

アプリは assets/sports.json を端末内で検索する。運用中の店舗・学校の自動更新とは独立した同梱版。OSM の識別子は node / way / relation の先頭文字と ID で表す。aliases.json はその地点に対応する別名。新しい命名権や旧称を追加する際は、同じ場所か確認してから登録する。

更新時のみ、以下の Overpass QL をそれぞれ実行して作業用ディレクトリに venues-japan.json、venues-buildings.json として保存する。アプリからは実行しない。

```
[out:json][timeout:150];
(
  nwr[leisure~"^(stadium|pitch|sports_centre|sports_hall|park|track|baseball|sports_park)$"][name~"球場|スタジアム|体育館|運動公園|アリーナ|競技場|ドーム|野球|球技場|グラウンド|グランド|テニスコート|武道館|スポーツ公園|運動場|スポーツセンター"](24,122.9,45.6,146);
  nwr[leisure=stadium][name](24,122.9,45.6,146);
  nwr[sport=baseball][name](24,122.9,45.6,146);
);
out tags center;
```

```
[out:json][timeout:150];
(
  nwr[building~"^(stadium|sports_hall|sports_centre|gymnasium|grandstand|arena)$"][name](24,122.9,45.6,146);
  nwr[leisure~"^(park|sports_centre|pitch|track|sports_hall)$"][name~"サッカー場|ラグビー場|サッカーグラウンド|庭球場|運動広場|スポーツ広場|多目的広場|総合公園|陸上競技|ソフトボール場|フットボール|スタジアム|スタヂアム|スポーツランド"](24,122.9,45.6,146);
);
out tags center;
```

[行政区域データ](https://raw.githubusercontent.com/smartnews-smri/japan-topography/main/data/municipality/geojson/s0010/N03-21_210101.json)も同じ場所に municipalities.json として保存。リポジトリ直下で次を実行する。施設データと一緒に、地域別検索用の市区町村名一覧 assets/municipalities.json も生成する。アプリには行政区域の境界座標を含めない。

```
python tool/venue_data/build.py <作業用ディレクトリ>
flutter test test/venue_search_test.dart
```

所在地は簡略化した行政区域に中心点を重ねて推定する。境界外は除外し、同名で近接する建物と競技面等をまとめる。名称が「野球場」だけなど識別できない施設は除外する。球場の分類は競技タグ・名称に基づく推定。旧称、休廃止、合併に注意する。データベースは ODbL 1.0。出典と配布先は web/venue-data.html を参照。
