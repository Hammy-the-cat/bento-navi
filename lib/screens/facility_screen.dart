import 'package:flutter/material.dart';
import '../models/shop.dart';
import '../services/bento_service.dart';
import '../services/place_directory.dart';
import '../services/venue_search.dart';

class FacilityScreen extends StatefulWidget {
  const FacilityScreen({super.key, required this.service});
  final BentoService service;
  @override
  State<FacilityScreen> createState() => _FacilityScreenState();
}

class _FacilityScreenState extends State<FacilityScreen> {
  final _filter = TextEditingController();
  String? _pref, _city;
  Facility _type = Facility.all;
  List<String> _prefs = [];
  Map<String, List<FacilityEntry>> _groups = {};
  bool _busy = false, _error = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _load(null);
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  Future<void> _load(String? pref) async {
    final generation = ++_generation;
    _filter.clear();
    setState(() {
      _pref = pref;
      _city = null;
      _type = Facility.all;
      _busy = true;
      _error = false;
      _groups = {};
    });
    try {
      final directory = await PlaceDirectory.load();
      final groups = pref == null
          ? <String, List<FacilityEntry>>{}
          : await widget.service.facilities(pref);
      if (!mounted || generation != _generation) return;
      setState(() {
        _prefs = directory.prefectures;
        _groups = groups;
        _busy = false;
      });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() {
          _busy = false;
          _error = true;
        });
      }
    }
  }

  void _back() {
    if (_city != null) {
      _filter.clear();
      setState(() {
        _city = null;
        _type = Facility.all;
      });
    } else {
      _load(null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final key = venueKey(_filter.text);
    final areas = (_pref == null ? _prefs : (_groups.keys.toList()..sort()))
        .where((a) => venueKey(a).contains(key))
        .toList();
    final all = _groups[_city] ?? [];
    final entries = all
        .where((e) =>
            (_type == Facility.all || e.type == _type) &&
            (key.isEmpty || venueKey(e.place.displayName).contains(key)))
        .toList();
    return PopScope(
        canPop: _pref == null,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) _back();
        },
        child: Scaffold(
          appBar: AppBar(
            leading: BackButton(
                onPressed: () =>
                    _pref == null ? Navigator.pop(context) : _back()),
            title: Text(_city ?? _pref ?? '地域から会場を探す'),
            actions: [
              IconButton(
                  tooltip: '検索画面に戻る',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close))
            ],
          ),
          body: SafeArea(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                if (_busy)
                  const LinearProgressIndicator()
                else if (_error)
                  TextButton(
                      onPressed: () => _load(_pref),
                      child: const Text('読み込みに失敗しました。再試行'))
                else ...[
                  Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                      child: TextField(
                          controller: _filter,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            prefixIcon: const Icon(Icons.search),
                            hintText: _city != null
                                ? '会場名・住所で絞り込む'
                                : _pref != null
                                    ? '市区町村を探す'
                                    : '都道府県を探す',
                            filled: true,
                            border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(16),
                                borderSide: BorderSide.none),
                            suffixIcon: key.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: '入力を消す',
                                    icon: const Icon(Icons.clear),
                                    onPressed: () => setState(_filter.clear)),
                          ))),
                  if (_city != null)
                    Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Wrap(spacing: 6, children: [
                          for (final type in Facility.values)
                            if (type == Facility.all ||
                                all.any((e) => e.type == type))
                              ChoiceChip(
                                  label: Text(type.label),
                                  selected: type == _type,
                                  onSelected: (_) =>
                                      setState(() => _type = type))
                        ])),
                  if (_city != null)
                    Padding(
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
                        child: Text('${entries.length}件の会場')),
                  if ((_city == null ? areas : entries).isEmpty)
                    const Padding(
                        padding: EdgeInsets.all(20),
                        child: Text('一致する候補がありません。絞り込みを変更してください。')),
                  Expanded(
                      child: ListView.builder(
                          key: ValueKey((_pref, _city, _type, key)),
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          itemCount:
                              _city == null ? areas.length : entries.length,
                          itemBuilder: (context, i) {
                            if (_city == null) {
                              final area = areas[i];
                              return ListTile(
                                  title: Text(area),
                                  trailing: const Icon(Icons.chevron_right),
                                  onTap: () {
                                    FocusScope.of(context).unfocus();
                                    if (_pref == null) {
                                      _load(area);
                                      return;
                                    }
                                    _filter.clear();
                                    setState(() => _city = area);
                                  });
                            }
                            final e = entries[i];
                            return PlaceTile(
                                place: e.place,
                                onTap: () => Navigator.pop(context, e.place));
                          })),
                ],
              ])),
        ));
  }
}

class PlaceTile extends StatelessWidget {
  const PlaceTile(
      {super.key, required this.place, required this.onTap, this.trailing});
  final Place place;
  final VoidCallback onTap;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14),
      leading: Icon(
          place.isSportsVenue ? Icons.stadium_outlined : Icons.place_outlined,
          color: const Color(0xFFD8551F)),
      title: Text(place.title,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
      subtitle: place.address.isEmpty
          ? null
          : Text(place.address, style: const TextStyle(fontSize: 12)),
      trailing: trailing ?? const Icon(Icons.chevron_right, size: 20),
      onTap: onTap);
}
