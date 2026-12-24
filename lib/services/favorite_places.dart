import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import '../models/shop.dart';

class FavoritePlaces {
  static const _key = 'favorite_places_v1';
  static Future<List<Place>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final result = <Place>[];
    for (final value in prefs.getStringList(_key) ?? const <String>[]) {
      try {
        final data = jsonDecode(value);
        final p = Place(
            displayName: data['name'] as String,
            lat: (data['lat'] as num).toDouble(),
            lon: (data['lon'] as num).toDouble(),
            isSportsVenue: data['sports'] == true);
        if (p.lat >= 20 &&
            p.lat <= 46 &&
            p.lon >= 122 &&
            p.lon <= 154 &&
            p.title.isNotEmpty) {
          result.add(p);
        }
      } catch (_) {
        // One damaged entry must not hide the other saved places.
      }
    }
    return result;
  }

  static Future<void> save(List<Place> places) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setStringList(_key, [
      for (final p in places)
        jsonEncode({
          'name': p.displayName,
          'lat': p.lat,
          'lon': p.lon,
          'sports': p.isSportsVenue
        })
    ]);
    if (!saved) throw StateError('お気に入りを保存できませんでした');
  }
}
