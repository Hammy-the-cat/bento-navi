import 'dart:convert';
import 'package:flutter/services.dart';
import '../models/shop.dart';

enum Facility {
  all('すべて'),
  baseball('野球場'),
  school('学校'),
  stadium('競技場'),
  gym('体育館'),
  park('運動公園'),
  other('その他');

  const Facility(this.label);
  final String label;
}

typedef FacilityEntry = ({Place place, Facility type});

String _cityKey(String s) => s
    .replaceAll('塚', '塚')
    .replaceAll('都', '都')
    .replaceAll('檮', '梼')
    .replaceAll('ヶ', 'ケ')
    .replaceFirst(RegExp(r'^東京都(?:.+?支庁|三宅島|八丈島)'), '東京都');

class PlaceDirectory {
  PlaceDirectory(String municipalities) {
    final areas = jsonDecode(municipalities) as Map<String, dynamic>;
    for (final area in areas.entries) {
      final names = <String, String>{};
      for (final city in (area.value as List).cast<String>()) {
        names[_cityKey(area.key + city)] =
            city.replaceFirst(RegExp(r'^.+?支庁'), '');
      }
      _cities[area.key] = names;
    }
  }
  static Future<PlaceDirectory> load() => rootBundle.loadStructuredData(
      'assets/municipalities.json', (s) async => PlaceDirectory(s));
  final _cities = <String, Map<String, String>>{};
  List<String> get prefectures => _cities.keys.toList();

  Map<String, List<FacilityEntry>> group(
      String pref, Iterable<FacilityEntry> entries) {
    final cities = _cities[pref]!;
    final groups = <String, List<FacilityEntry>>{};
    for (final entry in entries) {
      final address = _cityKey(entry.place.address);
      if (!address.startsWith(pref)) continue;
      String? city;
      for (var end = pref.length + 1;
          end <= address.length && end <= pref.length + 18;
          end++) {
        city = cities[address.substring(0, end)];
        if (city != null) break;
      }
      (groups[city ?? 'その他の地域'] ??= []).add(entry);
    }
    for (final list in groups.values) {
      list.sort((a, b) => a.place.displayName.compareTo(b.place.displayName));
    }
    return groups;
  }
}
