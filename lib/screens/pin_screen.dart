import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../models/shop.dart';

class PinScreen extends StatefulWidget {
  const PinScreen({super.key, this.initial, required this.radius});
  final Place? initial;
  final int radius;

  @override
  State<PinScreen> createState() => _PinScreenState();
}

class _PinScreenState extends State<PinScreen> {
  final _map = MapController();
  late LatLng? _pin = widget.initial == null
      ? null
      : LatLng(widget.initial!.lat, widget.initial!.lon);
  final _name = TextEditingController();
  @override
  void dispose() {
    _name.dispose();
    _map.dispose();
    super.dispose();
  }

  void _choose(LatLng point) {
    if (point.latitude < 20 ||
        point.latitude > 46 ||
        point.longitude < 122 ||
        point.longitude > 154) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('日本国内の地点を選んでください')));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _pin = point);
    _map.move(
        point, _map.camera.zoom < 11 ? _map.camera.zoom + 3 : _map.camera.zoom);
  }

  @override
  Widget build(BuildContext context) {
    final point = _pin;
    return Scaffold(
      appBar: AppBar(title: const Text('地図で指定')),
      body: SafeArea(
          child: Column(children: [
        const Padding(
            padding: EdgeInsets.all(10),
            child: Text('地図を拡大して、会場や入口をタップしてください')),
        Expanded(
            child: Stack(children: [
          FlutterMap(
              mapController: _map,
              options: MapOptions(
                initialCenter: point ?? const LatLng(36.4, 137.3),
                initialZoom: point == null ? 5 : 15,
                minZoom: 4,
                maxZoom: 18,
                interactionOptions: const InteractionOptions(
                    flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
                onTap: (_, p) => _choose(p),
              ),
              children: [
                TileLayer(
                    urlTemplate:
                        'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    userAgentPackageName: 'com.bentonavi.app'),
                if (point != null) ...[
                  CircleLayer(circles: [
                    CircleMarker(
                        point: point,
                        radius: widget.radius.toDouble(),
                        useRadiusInMeter: true,
                        color: const Color(0x14E65100),
                        borderColor: const Color(0xAAE65100),
                        borderStrokeWidth: 1.5)
                  ]),
                  MarkerLayer(markers: [
                    Marker(
                        point: point,
                        width: 48,
                        height: 48,
                        alignment: Alignment.topCenter,
                        child: const IgnorePointer(
                            child: Icon(Icons.location_on,
                                color: Color(0xFFD93621), size: 48)))
                  ])
                ],
                const SimpleAttributionWidget(
                    source: Text('OpenStreetMap contributors')),
              ]),
          Positioned(
              right: 12,
              top: 12,
              child: Material(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  child: Column(children: [
                    for (final step in [1, -1])
                      IconButton(
                          tooltip: step == 1 ? '拡大' : '縮小',
                          icon: Icon(step == 1 ? Icons.add : Icons.remove),
                          onPressed: () => _map.move(
                              _map.camera.center, _map.camera.zoom + step)),
                  ]))),
        ])),
        Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (point != null)
                    TextField(
                        controller: _name,
                        maxLength: 40,
                        textInputAction: TextInputAction.done,
                        decoration: const InputDecoration(
                            hintText: '地点名（任意） 例：球場の正面入口', counterText: '')),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                      onPressed: point == null
                          ? null
                          : () {
                              final name = _name.text.trim();
                              Navigator.pop(
                                  context,
                                  Place(
                                      displayName: name.isEmpty
                                          ? '地図のピン（${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}）'
                                          : name,
                                      lat: point.latitude,
                                      lon: point.longitude));
                            },
                      icon: const Icon(Icons.search),
                      label: const Text('この地点の周辺を検索')),
                ])),
      ])),
    );
  }
}
