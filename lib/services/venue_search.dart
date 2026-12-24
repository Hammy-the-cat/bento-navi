import 'dart:convert';

import '../models/shop.dart';
import 'place_directory.dart';

final _punctuation = RegExp(r'[\s　・･./()（）\-‐‑–—_]');
String venueKey(String text) => String.fromCharCodes(text.runes.map((c) {
      if (c >= 0xff01 && c <= 0xff5e) return c - 0xfee0;
      if (c >= 0x3041 && c <= 0x3096) return c + 0x60;
      return c;
    }))
        .toLowerCase()
        .replaceAll(_punctuation, '')
        .replaceAll('ヶ', 'ケ')
        .replaceAll('グランド', 'グラウンド');

final _kind = RegExp(
    r'野球場|庭球場|球場|スタジアム|ドーム|体育館|アリーナ|競技場|運動公園|スポーツ公園|球技場|運動場|グラウンド|テニスコート|武道館|スポーツセンター|サッカー場|ラグビー場|運動広場|総合公園|野球');
final _generic = RegExp(
    r'^(?:市民|県営|市営|県立|市立|総合|町民|町営|県|陸上|多目的)*(?:' + _kind.pattern + r')$');
final _pref = RegExp(r'^(北海道|東京都|大阪府|京都府|.{2,3}?県)');
final _areaSuffix = RegExp(r'[市区町村郡]$');
final _cityQuery = RegExp(
    r'^(.{1,8}?[市区町村郡])(?:野球場|球場|体育館|運動公園|アリーナ|スタジアム|陸上競技場|競技場|グラウンド|ドーム)$');

// 広島市 and 北広島市 are different cities. Match administrative boundaries,
// allowing both the full city name and the city + ward combination.
bool _inRegion(String region, String area) {
  if (!_areaSuffix.hasMatch(area)) return region.contains(area);
  final city = region.replaceFirst(_pref, '');
  return city.startsWith(area) ||
      region.startsWith(area) ||
      city.contains('市$area') ||
      city.contains('郡$area');
}

final _prefectures =
    '北海道 青森県 岩手県 宮城県 秋田県 山形県 福島県 茨城県 栃木県 群馬県 埼玉県 千葉県 東京都 神奈川県 新潟県 富山県 石川県 福井県 山梨県 長野県 岐阜県 静岡県 愛知県 三重県 滋賀県 京都府 大阪府 兵庫県 奈良県 和歌山県 鳥取県 島根県 岡山県 広島県 山口県 徳島県 香川県 愛媛県 高知県 福岡県 佐賀県 長崎県 熊本県 大分県 宮崎県 鹿児島県 沖縄県'
        .split(' ');

/// null rejects a mismatch. True asks the user to verify an indirect match.
bool? matchMapVenue(String query, String display, Iterable<String> aliases,
    List<String> keywords) {
  final tokens = query.split(' ').map(venueKey).toList();
  final full = venueKey(display);
  final primary = venueKey(display.split(',').first);
  final names = [primary, ...aliases.expand((s) => s.split(';')).map(venueKey)];
  var confirm = false;
  var scoped = false;
  for (final pref in _prefectures) {
    final short = pref == '北海道' ? pref : pref.substring(0, pref.length - 1);
    if (tokens.length > 1 &&
        (tokens.contains(pref) || tokens.contains(short))) {
      if (!full.contains(pref) &&
          !display.split(',').any((s) => s.trim() == short)) {
        return null;
      }
      scoped = true;
      tokens.removeWhere((s) => s == pref || s == short);
    }
    if (tokens.isNotEmpty &&
        tokens.first.startsWith(pref) &&
        full.contains(pref)) {
      tokens[0] = tokens[0].substring(pref.length);
      scoped = true;
    }
  }
  for (final token in tokens) {
    if (token.isEmpty) continue;
    if (_areaSuffix.hasMatch(token) &&
        tokens.length > 1 &&
        !display.split(',').any((part) => _inRegion(venueKey(part), token))) {
      return null;
    }
    if (!full.contains(token)) {
      if (names.any((n) => n.contains(token))) {
        confirm = true;
      } else if (scoped) {
        return null;
      }
    }
    if (!keywords.any(token.contains) && !_kind.hasMatch(token)) continue;
    if (primary.contains(token)) continue;
    if (!names.any((n) => n.contains(token))) return null;
    confirm = true;
  }
  return confirm;
}

class _Venue {
  _Venue(this.row)
      : region = venueKey(row['region'] as String),
        names = <String>{
          venueKey(row['name'] as String),
          for (final alias in row['aliases'] as List) venueKey(alias as String),
        }..remove('');
  final Map<String, dynamic> row;
  final String region;
  final Set<String> names;

  Place place(bool confirm) => Place(
        displayName: '${row['name']}（${row['region']}）',
        lat: (row['lat'] as num).toDouble(),
        lon: (row['lon'] as num).toDouble(),
        requiresConfirmation: confirm,
        isSportsVenue: true,
      );
}

class VenueSearch {
  VenueSearch(String json) {
    for (final row in (jsonDecode(json) as List).cast<Map<String, dynamic>>()) {
      final v = _Venue(row);
      final pref = _pref.firstMatch(v.region)![0]!;
      (_regions[pref] ??= []).add(v);
      _prefNames.addAll(
          [pref, pref == '北海道' ? pref : pref.substring(0, pref.length - 1)]);
      for (final name in v.names) {
        (_exact[name] ??= []).add(v);
      }
    }
  }

  final _regions = <String, List<_Venue>>{};
  final _prefNames = <String>{};
  final _exact = <String, List<_Venue>>{};

  Iterable<FacilityEntry> inArea(String pref) sync* {
    for (final v in _regions[pref] ?? const <_Venue>[]) {
      final name = v.names.join(' ');
      final type = v.row['baseball'] == true
          ? Facility.baseball
          : RegExp('体育館|アリーナ|スポーツセンター|武道館').hasMatch(name)
              ? Facility.gym
              : RegExp('運動公園|スポーツ公園|総合公園|運動広場').hasMatch(name)
                  ? Facility.park
                  : RegExp('競技場|球技場|サッカー場|ラグビー場|スタジアム|グラウンド|ドーム').hasMatch(name)
                      ? Facility.stadium
                      : Facility.other;
      yield (place: v.place(false), type: type);
    }
  }

  List<Place> suggest(String query, int limit) {
    final key = venueKey(query);
    if (key.length < 2) return [];
    if (key.length > 2 || query.contains(' ')) {
      return search(query).take(limit).toList();
    }
    if (_prefNames.contains(key) || _generic.hasMatch(key)) return [];
    final matches = <Place>[];
    for (final v in _regions.values.expand((group) => group)) {
      if (v.names.any((name) => name.startsWith(key))) {
        matches.add(v.place(true));
      }
      if (matches.length == limit) break;
    }
    return matches;
  }

  List<Place> search(String query) {
    final text = venueKey(query);
    if (text.length < 2 ||
        text.length > 100 ||
        _generic.hasMatch(text) ||
        _prefNames.contains(text)) {
      return [];
    }
    final tokens = query.split(RegExp(r'[\s　]+')).map(venueKey).toList();
    final direct = _exact[text];
    final areaSearch = tokens.any(_generic.hasMatch) &&
        tokens.any((t) => _areaSuffix.hasMatch(t) || _prefNames.contains(t));
    if (direct != null && !areaSearch) {
      return [for (final v in direct) v.place(text != v.names.first)];
    }
    // Do not prefix-match an ordinary destination to a nearby sports complex.
    if (!_kind.hasMatch(text) &&
        (RegExp(r'駅$|学校|高校|大学|幼稚園|[0-9]丁目|^[a-z0-9]+$').hasMatch(text))) {
      return [];
    }
    final candidates = <({int score, _Venue venue})>[];
    for (final entry in _regions.entries) {
      final pref = entry.key;
      final short = pref == '北海道' ? pref : pref.substring(0, pref.length - 1);
      var term = text;
      if (text.startsWith(pref) || text.endsWith(pref)) {
        term = text.startsWith(pref)
            ? text.substring(pref.length)
            : text.substring(0, text.length - pref.length);
      } else if (tokens.contains(short)) {
        term = tokens.where((t) => t != short).join();
      } else if (tokens.any(_prefNames.contains)) {
        continue;
      }
      if (term.isEmpty) continue;
      final scoped = term != text;
      final hasKind = _kind.hasMatch(term);
      final city = _cityQuery.firstMatch(term)?[1];
      final areas = tokens
          .where((t) =>
              _areaSuffix.hasMatch(t) && t.length > 1 && !_kind.hasMatch(t))
          .toList();
      if (!scoped &&
          !hasKind &&
          tokens.length == 1 &&
          (term.length < 3 || _areaSuffix.hasMatch(term))) {
        continue;
      }
      for (final v in entry.value) {
        if (city != null && !_inRegion(v.region, city)) continue;
        if (tokens.length > 1 &&
            areas.any((area) => !_inRegion(v.region, area))) {
          continue;
        }
        var needle = term;
        var local = scoped;
        for (final token in tokens) {
          if (token.length >= 2 &&
              token != needle &&
              (needle.startsWith(token) || needle.endsWith(token)) &&
              _inRegion(v.region, token)) {
            needle = needle.startsWith(token)
                ? needle.substring(token.length)
                : needle.substring(0, needle.length - token.length);
            local = true;
          }
        }
        if (needle.length < 2 || (!hasKind && v.region.contains(needle))) {
          continue;
        }
        final score = _score(v, needle, local, hasKind);
        if (score > 0) candidates.add((score: score, venue: v));
      }
    }
    candidates.sort((a, b) {
      final rank = b.score.compareTo(a.score);
      if (rank != 0) return rank;
      final area = a.venue.region.compareTo(b.venue.region);
      return area != 0
          ? area
          : a.venue.names.first.compareTo(b.venue.names.first);
    });
    return [
      for (final c in candidates)
        if (candidates.first.score < 95 || c.score >= 95)
          c.venue.place(c.score != 100)
    ];
  }

  int _score(_Venue v, String needle, bool local, bool hasKind) {
    if (v.names.contains(needle) && !_generic.hasMatch(needle)) {
      return needle == v.names.first ? 100 : 95;
    }
    if (!local && !hasKind && needle.length < 3) {
      return 0;
    }
    final kind = hasKind ? _kind.firstMatch(needle)?.group(0) : null;
    final ball = kind == '球場' || kind == '野球場' || kind == '野球';
    if (ball && v.row['baseball'] != true) return 0;
    for (final name in v.names) {
      if (name.contains(needle)) return 80;
      if (needle.contains(name) &&
          name.length >= 3 &&
          v.region.contains(needle.replaceFirst(name, ''))) {
        return 90;
      }
    }
    if (kind == null || (!ball && !v.names.any((n) => n.contains(kind)))) {
      return 0;
    }
    final base = needle.replaceFirst(kind, '');
    if (base.isEmpty) return local ? 50 : 0;
    if (base.length < 2) return 0;
    if (_inRegion(v.region, base)) return 50;
    if (_areaSuffix.hasMatch(base)) return 0;
    if (v.names.any((n) => n.contains(base))) return 70;
    return 0;
  }
}
