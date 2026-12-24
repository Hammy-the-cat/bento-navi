import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../models/shop.dart';

/// Build one marker per occupied screen cell, even for a 10 km city search.
/// The list inside each group retains distance order and co-located shops.
class ShopMarkers extends StatelessWidget {
  const ShopMarkers({super.key, required this.shops, required this.onTap});
  final List<Shop> shops;
  final ValueChanged<Shop> onTap;
  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.of(context);
    final groups = <(int, int), List<Shop>>{};
    final bounds = camera.visibleBounds;
    for (final shop in shops) {
      final point = LatLng(shop.lat, shop.lon);
      if (!bounds.contains(point)) continue;
      final pos = camera.latLngToScreenOffset(point);
      (groups[((pos.dx / 46).floor(), (pos.dy / 46).floor())] ??= []).add(shop);
    }
    return MarkerLayer(markers: [
      for (final group in groups.values)
        Marker(
            point: LatLng(group.first.lat, group.first.lon),
            width: 42,
            height: 42,
            child: Material(
                shape: const CircleBorder(
                    side: BorderSide(color: Color(0xFFCC4B16), width: 1.5)),
                color: Colors.white,
                elevation: 2,
                child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => _open(context, group),
                    child: Center(
                        child: Text(
                            group.length == 1
                                ? group.first.category.emoji
                                : '${group.length}',
                            semanticsLabel: group.length == 1
                                ? group.first.name
                                : '${group.length}件のお店',
                            style: TextStyle(
                                fontSize: group.length == 1 ? 20 : 14,
                                fontWeight: FontWeight.bold,
                                color: const Color(0xFFB33B0E)))))))
    ]);
  }

  Future<void> _open(BuildContext context, List<Shop> group) async {
    if (group.length == 1) {
      onTap(group.first);
      return;
    }
    final shop = await showModalBottomSheet<Shop>(
        context: context,
        builder: (context) => SafeArea(
            child: ListView.builder(
                shrinkWrap: true,
                itemCount: group.length,
                itemBuilder: (context, i) => ListTile(
                    title: Text(group[i].name),
                    leading: Text(group[i].category.emoji),
                    trailing: Text(group[i].distanceLabel),
                    onTap: () => Navigator.pop(context, group[i])))));
    if (context.mounted && shop != null) onTap(shop);
  }
}
