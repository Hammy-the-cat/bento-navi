import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/ad_config.dart';
import '../models/shop.dart';
import '../services/bento_service.dart';
import '../widgets/ad_banner.dart';
import '../widgets/mobile_banner.dart';
import 'catalog_screen.dart';
import 'facility_screen.dart';
import 'pin_screen.dart';
import '../services/favorite_places.dart';
import '../widgets/shop_markers.dart';

/// カテゴリごとのテーマカラー
Color categoryColor(ShopCategory c) {
  switch (c) {
    case ShopCategory.convenience:
      return const Color(0xFF1E88E5);
    case ShopCategory.supermarket:
      return const Color(0xFF43A047);
    case ShopCategory.bentoDeli:
      return const Color(0xFFE53935);
    case ShopCategory.bakery:
      return const Color(0xFF8D6E63);
    case ShopCategory.fastFood:
      return const Color(0xFFFB8C00);
    case ShopCategory.restaurant:
      return const Color(0xFF00897B);
    case ShopCategory.other:
      return const Color(0xFF757575);
  }
}

Color deliveryColor(DeliveryAvailability availability) {
  switch (availability) {
    case DeliveryAvailability.available:
      return const Color(0xFF2E7D32);
    case DeliveryAvailability.conditional:
      return const Color(0xFFEF6C00);
    case DeliveryAvailability.unavailable:
      return const Color(0xFFC62828);
    case DeliveryAvailability.unknown:
      return const Color(0xFF616161);
  }
}

class HomeScreen extends StatefulWidget {
  final String? initialQuery;
  final int? initialRadius;
  final double? initialLat;
  final double? initialLon;
  final String? initialName;
  final BentoService? service;

  const HomeScreen({
    super.key,
    this.initialQuery,
    this.initialRadius,
    this.initialLat,
    this.initialLon,
    this.initialName,
    this.service,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  late final _service = widget.service ?? BentoService();
  final _queryController = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  Timer? _debounce;
  int _suggestionId = 0;
  List<Place> _suggestions = [];
  List<Place> _favorites = [];
  bool _saving = false;
  Place? _lastCenter;
  bool _locating = false;

  bool _loading = false;
  bool _refreshingShops = false;
  int _searchGeneration = 0;
  String? _error;
  String? _searchNotice;
  Place? _selectedPlace;
  List<Shop> _shops = [];
  bool _searched = false;
  int _listLimit = 40;
  bool _showMap = false;
  int _radius = 1000;
  final Set<ShopCategory> _activeFilters = {};
  List<String> _history = [];

  static const _radiusOptions = [500, 1000, 2000, 3000, 5000, 10000];
  static const _historyKey = 'search_history';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _service.catalogChanges.addListener(_onCatalogChanged);
    unawaited(_service.warmUp().catchError((Object _) {}));
    _loadHistory();
    _loadFavorites();
    if (mobileAdsEnabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(mobileAdConsent.start());
      });
    }
    // Web版: ?q=会場名&r=3000 で開くと自動検索する
    final r = widget.initialRadius;
    if (r != null && _radiusOptions.contains(r)) {
      _radius = r;
    }
    final q = widget.initialQuery;
    if (q != null && q.trim().isNotEmpty) {
      _queryController.text = q;
    }
    final lat = widget.initialLat;
    final lon = widget.initialLon;
    if (lat != null && lon != null) {
      // 共有リンクに座標が入っていれば、ジオコーディングを介さず正確な地点で検索
      final place = Place(
        displayName: widget.initialName ?? q ?? '共有された場所',
        lat: lat,
        lon: lon,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) => _searchAround(place));
    } else if (q != null && q.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _searchByQuery(),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _service.catalogChanges.removeListener(_onCatalogChanged);
    _searchGeneration++;
    _service.dispose();
    _debounce?.cancel();
    _scroll.dispose();
    _focus.dispose();
    _queryController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_service.refreshCatalog());
    }
  }

  void _onCatalogChanged() {
    final place = _selectedPlace;
    if (mounted && place != null && (_searched || _loading)) {
      unawaited(_searchAround(place));
    }
  }

  Future<void> _loadFavorites() async {
    try {
      final places = await FavoritePlaces.load();
      if (mounted) setState(() => _favorites = places);
    } catch (_) {
      // In private browsing, search remains available without storage.
    }
  }

  bool _isFavorite(Place p) =>
      _favorites.any((f) => f.locationKey == p.locationKey);

  Future<void> _toggleFavorite(Place p) async {
    if (_saving) return;
    final removing = _isFavorite(p);
    final next = [
      if (!removing) p,
      ..._favorites.where((f) => f.locationKey != p.locationKey)
    ];
    setState(() => _saving = true);
    try {
      await FavoritePlaces.save(next);
      if (mounted) setState(() => _favorites = next);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('お気に入りを保存できませんでした')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _stopSuggesting() {
    _debounce?.cancel();
    _suggestionId++;
    _suggestions = [];
    _focus.unfocus();
  }

  void _changed(String text) {
    _debounce?.cancel();
    final id = ++_suggestionId;
    if (_loading) {
      _service.cancelPendingSearch();
      _searchGeneration++;
    }
    setState(() {
      _suggestions = [];
      _error = null;
      _loading = false;
      _locating = false;
    });
    if (text.trim().length < 2) return;
    _debounce = Timer(const Duration(milliseconds: 180), () async {
      try {
        final places = await _service.suggestPlaces(text);
        if (mounted && id == _suggestionId && text == _queryController.text) {
          setState(() => _suggestions = places);
        }
      } catch (_) {
        // Full search and pin selection remain available if local assets fail.
      }
    });
  }

  void _goTo(Place p, {bool history = true}) {
    _stopSuggesting();
    _queryController.text = p.title;
    if (history) unawaited(_addHistory(p.title));
    _showMap = false;
    unawaited(_searchAround(p));
  }

  Future<void> _choosePlace({required bool map}) async {
    _stopSuggesting();
    setState(() {});
    final place = await Navigator.push<Place>(
        context,
        MaterialPageRoute(
            builder: (_) => map
                ? PinScreen(
                    initial: _selectedPlace ?? _lastCenter, radius: _radius)
                : FacilityScreen(service: _service)));
    if (mounted && place != null) _goTo(place, history: !map);
  }

  void _changePlace() {
    _resetSearch(keepQuery: true);
    _queryController.selection = TextSelection(
        baseOffset: 0, extentOffset: _queryController.text.length);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  Future<void> _loadHistory() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final list = sp.getStringList(_historyKey) ?? [];
      if (mounted) setState(() => _history = list);
    } catch (e) {
      // 保存領域が使えない環境では履歴なしで動かす
      debugPrint('history load failed: $e');
    }
  }

  Future<void> _addHistory(String query) async {
    try {
      final list = List<String>.from(_history)
        ..remove(query)
        ..insert(0, query);
      final trimmed = list.take(6).toList();
      setState(() => _history = trimmed);
      final sp = await SharedPreferences.getInstance();
      await sp.setStringList(_historyKey, trimmed);
    } catch (e) {
      debugPrint('history save failed: $e');
    }
  }

  Future<void> _copyShareLink() async {
    final query = _queryController.text.trim();
    final place = _selectedPlace;
    if (query.isEmpty && place == null) return;
    // 座標を埋め込むことで、開いた側でジオコーディングの揺れが起きないようにする
    var params = 'q=${Uri.encodeComponent(query)}&r=$_radius';
    if (place != null) {
      params += '&lat=${place.lat.toStringAsFixed(6)}'
          '&lon=${place.lon.toStringAsFixed(6)}'
          '&name=${Uri.encodeComponent(place.displayName)}';
    }
    final link = kIsWeb
        ? '${Uri.base.origin}${Uri.base.path}?$params'
        : 'https://bento.hammythecat.com/?$params';
    await Clipboard.setData(ClipboardData(text: link));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('共有リンクをコピーしました。チームに送ろう！'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _searchByQuery({bool mapOnly = false}) async {
    _stopSuggesting();
    _locating = false;
    _service.cancelPendingSearch();
    final generation = ++_searchGeneration;
    final query = _queryController.text.trim();
    if (query.isEmpty) {
      setState(() {
        _loading = false;
        _error = '会場名や住所を入力するか、地図・地域から選んでください。';
      });
      return;
    }
    setState(() {
      _loading = true;
      _refreshingShops = false;
      _error = null;
      _searchNotice = null;
      _searched = false;
      _selectedPlace = null;
      _shops = [];
    });
    try {
      final places = await _service.geocode(query, mapOnly: mapOnly);
      if (!mounted || generation != _searchGeneration) return;
      if (places.isEmpty) {
        setState(() {
          _loading = false;
          _error = '場所が見つかりませんでした。「宮崎市 球場」のように市区町村名と施設の種類を入力するか、住所で検索してください。';
        });
        return;
      }
      Place? place = places.first;
      if ((places.length > 1 || places.any((p) => p.requiresConfirmation)) &&
          mounted) {
        var searchMap = false;
        place = await _pickPlace(places, () => searchMap = true);
        if (!mounted || generation != _searchGeneration) return;
        if (searchMap) {
          await _searchByQuery(mapOnly: true);
          return;
        }
        if (place == null) {
          setState(() => _loading = false);
          return;
        }
      }
      unawaited(_addHistory(query));
      await _searchAround(place);
    } catch (e) {
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _loading = false;
        _error = '検索中にエラーが発生しました: $e';
      });
    }
  }

  Future<void> _searchByCurrentLocation() async {
    _stopSuggesting();
    _locating = true;
    _queryController.clear();
    _service.cancelPendingSearch();
    final generation = ++_searchGeneration;
    setState(() {
      _loading = true;
      _refreshingShops = false;
      _error = null;
      _searchNotice = null;
      _searched = false;
      _selectedPlace = null;
      _shops = [];
    });
    try {
      var permission = await Geolocator.checkPermission();
      if (!mounted || generation != _searchGeneration) return;
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
        if (!mounted || generation != _searchGeneration) return;
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (!mounted || generation != _searchGeneration) return;
        setState(() {
          _loading = false;
          _error = '現在地を使うには位置情報の許可が必要です。地図からも会場を指定できます。';
        });
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 12),
        ),
      );
      if (!mounted || generation != _searchGeneration) return;
      await _searchAround(
        Place(displayName: '現在地', lat: pos.latitude, lon: pos.longitude),
      );
    } on TimeoutException {
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _loading = false;
        _error = '現在地の取得がタイムアウトしました。電波状況の良い場所で再試行するか、会場名で検索してください。';
      });
    } catch (e) {
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _loading = false;
        _error = '現在地を取得できませんでした。位置情報の設定を確認するか、地図から会場を指定してください。';
      });
    }
  }

  Future<Place?> _pickPlace(List<Place> places, VoidCallback searchMap) {
    return showModalBottomSheet<Place>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: Container(
                margin: const EdgeInsets.only(top: 10),
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                places.first.isSportsVenue
                    ? '会場を選んでください（${places.length}件）'
                    : 'お探しの場所を選んでください',
                style:
                    const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
              ),
            ),
            Flexible(
                child: ListView.builder(
              shrinkWrap: true,
              itemCount: places.length,
              itemBuilder: (context, index) {
                final p = places[index];
                return ListTile(
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFFFF3E0),
                    child: Icon(Icons.place_outlined, color: Color(0xFFE65100)),
                  ),
                  title: Text(
                    p.displayName,
                  ),
                  onTap: () => Navigator.pop(context, p),
                );
              },
            )),
            if (places.first.isSportsVenue)
              TextButton.icon(
                icon: const Icon(Icons.travel_explore),
                label: const Text('候補にない場合は地図データで再検索'),
                onPressed: () {
                  searchMap();
                  Navigator.pop(context);
                },
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  Future<void> _searchAround(Place place) async {
    _stopSuggesting();
    _locating = false;
    _lastCenter = place;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _service.cancelPendingSearch();
    final generation = ++_searchGeneration;
    setState(() {
      _loading = true;
      _refreshingShops = false;
      _error = null;
      _searchNotice = null;
      _shops = [];
      _searched = false;
      _listLimit = 40;
      if (_selectedPlace?.locationKey != place.locationKey) {
        _activeFilters.clear();
      }
      _selectedPlace = place;
    });
    try {
      final shops = await _service.searchShops(
        place.lat,
        place.lon,
        radiusMeters: _radius,
        onNotice: (notice) {
          if (!mounted || generation != _searchGeneration) return;
          setState(() => _searchNotice = notice);
        },
        onInitialResults: (shops) {
          if (!mounted || generation != _searchGeneration) return;
          setState(() {
            _shops = shops;
            _searched = true;
            _loading = false;
            _refreshingShops = true;
          });
        },
      );
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _loading = false;
        _refreshingShops = false;
        _shops = shops;
        _searched = true;
      });
    } catch (e) {
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _loading = false;
        _refreshingShops = false;
        _error = '店舗の検索に失敗しました: $e';
      });
    }
  }

  Future<void> _openMap(Shop shop) async {
    final uri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1&destination=${shop.lat},${shop.lon}&travelmode=walking',
    );
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _callShop(Shop shop) async {
    final phone = shop.phone;
    if (phone == null) return;

    final dialNumber = phone.replaceAll(RegExp(r'[^0-9+]'), '');
    var launched = false;
    try {
      launched = await launchUrl(
        Uri(scheme: 'tel', path: dialNumber),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      launched = false;
    }

    if (!launched && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('電話アプリを開けませんでした。電話番号: $phone')));
    }
  }

  void _resetSearch({bool keepQuery = false}) {
    _stopSuggesting();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _service.cancelPendingSearch();
    _searchGeneration++;
    FocusManager.instance.primaryFocus?.unfocus();
    if (!keepQuery) _queryController.clear();
    setState(() {
      _loading = false;
      _refreshingShops = false;
      _error = null;
      _searchNotice = null;
      _selectedPlace = null;
      _shops = [];
      _searched = false;
      _showMap = false;
      if (!keepQuery) _radius = 1000;
      _activeFilters.clear();
    });
  }

  List<Shop> get _visibleShops {
    if (_activeFilters.isEmpty) return _shops;
    return _shops.where((s) => _activeFilters.contains(s.category)).toList();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
        canPop: _selectedPlace == null,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && _selectedPlace != null) _resetSearch();
        },
        child: Scaffold(
          backgroundColor: const Color(0xFFFFF8F2),
          bottomNavigationBar: _searched && !_loading && _shops.isNotEmpty
              ? const MobileSearchBanner()
              : null,
          body: SafeArea(
              top: _selectedPlace != null,
              child: ListView(
                  controller: _scroll,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: EdgeInsets.zero,
                  children: [
                    if (_selectedPlace == null) _buildHero(theme),
                    Center(
                        child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 760),
                            child: Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(14, 12, 14, 24),
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      if (_selectedPlace == null)
                                        _buildSearchCard(theme)
                                      else
                                        _resultBar(_selectedPlace!),
                                      const SizedBox(height: 10),
                                      if (_error != null) ...[
                                        _buildError(theme),
                                        if (_selectedPlace != null)
                                          OutlinedButton.icon(
                                              onPressed: () => _searchAround(
                                                  _selectedPlace!),
                                              icon: const Icon(Icons.refresh),
                                              label: const Text('店舗を再検索')),
                                        TextButton.icon(
                                            onPressed: () =>
                                                _choosePlace(map: true),
                                            icon: const Icon(
                                                Icons.pin_drop_outlined),
                                            label: const Text('地図で地点を指定')),
                                      ],
                                      if (_searchNotice != null)
                                        Padding(
                                            padding: const EdgeInsets.all(12),
                                            child: Text(_searchNotice!)),
                                      if (_loading) _buildLoading(theme),
                                      if (_refreshingShops)
                                        const Padding(
                                            padding: EdgeInsets.all(8),
                                            child: Text('周辺の店舗を追加で確認しています…')),
                                      if (!_loading && _searched)
                                        ..._buildResults(theme),
                                      if (!_loading &&
                                          _selectedPlace == null) ...[
                                        if (_favorites.isNotEmpty) ...[
                                          const Padding(
                                              padding: EdgeInsets.fromLTRB(
                                                  4, 10, 4, 6),
                                              child: Text('お気に入り',
                                                  style: TextStyle(
                                                      fontWeight:
                                                          FontWeight.bold))),
                                          Material(
                                              color: Colors.white,
                                              borderRadius:
                                                  BorderRadius.circular(18),
                                              child: Column(children: [
                                                for (final p in _favorites)
                                                  PlaceTile(
                                                      place: p,
                                                      onTap: () => _goTo(p,
                                                          history: false),
                                                      trailing: _star(p))
                                              ])),
                                          const SizedBox(height: 16),
                                        ],
                                        if (_history.isNotEmpty)
                                          _buildHistory(theme),
                                      ],
                                      TextButton.icon(
                                          onPressed: () => Navigator.of(context)
                                              .push(MaterialPageRoute<void>(
                                                  builder: (_) => CatalogScreen(
                                                      loadCatalog:
                                                          _service.loadCatalog,
                                                      changes: _service
                                                          .catalogChanges))),
                                          icon: const Icon(
                                              Icons.storefront_outlined),
                                          label: const Text('地域別の掲載店から探す')),
                                      if (!_loading && _selectedPlace == null)
                                        _buildTipsCard(theme),
                                      _buildFooterLinks(theme),
                                    ])))),
                  ])),
        ));
  }

  Widget _star(Place p) => IconButton(
      tooltip: _isFavorite(p) ? 'お気に入りから削除' : 'お気に入りに追加',
      onPressed: _saving ? null : () => _toggleFavorite(p),
      color: const Color(0xFFCF6200),
      icon: Icon(
          _isFavorite(p) ? Icons.star_rounded : Icons.star_outline_rounded));

  Widget _resultBar(Place p) => Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(20),
      child: Column(children: [
        Row(children: [
          IconButton(
              tooltip: 'ホームに戻る',
              onPressed: () => _resetSearch(),
              icon: const Icon(Icons.arrow_back)),
          Expanded(
              child: InkWell(
                  onTap: _changePlace,
                  child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(p.title,
                                style: const TextStyle(
                                    fontSize: 16, fontWeight: FontWeight.bold)),
                            if (p.address.isNotEmpty)
                              Text(p.address,
                                  style: TextStyle(
                                      color: Colors.grey.shade700,
                                      fontSize: 12)),
                          ])))),
          if (p.displayName != '現在地') ...[
            _star(p),
            IconButton(
                tooltip: 'チームに共有リンクをコピー',
                onPressed: _copyShareLink,
                icon: const Icon(Icons.share_outlined, size: 21)),
          ]
        ]),
        Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          TextButton.icon(
              onPressed: _changePlace,
              icon: const Icon(Icons.search, size: 18),
              label: const Text('会場を変更')),
          TextButton.icon(
              onPressed: () => _choosePlace(map: true),
              icon: const Icon(Icons.pin_drop_outlined, size: 18),
              label: const Text('ピンを調整')),
        ]),
        Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 8), child: _radii()),
      ]));

  String _distance(int r) => r < 1000 ? '${r}m' : '${r ~/ 1000}km';
  void _setRadius(int r) {
    if (r == _radius) return;
    setState(() => _radius = r);
    if (_selectedPlace != null) unawaited(_searchAround(_selectedPlace!));
  }

  Widget _radii() => LayoutBuilder(builder: (context, box) {
        final columns =
            box.maxWidth >= 288 * MediaQuery.textScalerOf(context).scale(1)
                ? 6
                : 3;
        return Wrap(runSpacing: 4, children: [
          for (final r in _radiusOptions)
            SizedBox(
                width: box.maxWidth / columns,
                child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Semantics(
                        selected: _radius == r,
                        button: true,
                        child: Material(
                            color: _radius == r
                                ? const Color(0xFFCB470F)
                                : const Color(0xFFF7F3EE),
                            borderRadius: BorderRadius.circular(12),
                            child: InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: () => _setRadius(r),
                                child: Container(
                                    alignment: Alignment.center,
                                    constraints:
                                        const BoxConstraints(minHeight: 44),
                                    child: Text(_distance(r),
                                        style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                            color: _radius == r
                                                ? Colors.white
                                                : const Color(
                                                    0xFF534539)))))))))
        ]);
      });

  Widget _buildHero(ThemeData theme) => Container(
      decoration: const BoxDecoration(
          gradient:
              LinearGradient(colors: [Color(0xFFFF7043), Color(0xFFCB4006)]),
          borderRadius: BorderRadius.vertical(bottom: Radius.circular(28))),
      child: SafeArea(
          bottom: false,
          child: Center(
              child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: const Padding(
                      padding: EdgeInsets.fromLTRB(22, 18, 22, 18),
                      child: Row(children: [
                        Expanded(
                            child: Text('べんとうナビ',
                                style: TextStyle(
                                    fontSize: 27,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                    letterSpacing: 1))),
                        Text('🍱', style: TextStyle(fontSize: 34)),
                      ]))))));

  Widget _buildSearchCard(ThemeData theme) => Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(22),
      child: Padding(
          padding: const EdgeInsets.all(16),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('どこで試合がありますか？',
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            TextField(
                controller: _queryController,
                focusNode: _focus,
                scrollPadding: const EdgeInsets.only(bottom: 170),
                decoration: InputDecoration(
                    hintText: '会場の愛称・学校名・住所',
                    hintStyle: const TextStyle(fontSize: 14),
                    prefixIcon:
                        const Icon(Icons.search, color: Color(0xFFCC490B)),
                    suffixIcon: ValueListenableBuilder(
                        valueListenable: _queryController,
                        builder: (_, value, child) => value.text.isEmpty
                            ? const SizedBox.shrink()
                            : IconButton(
                                tooltip: '入力を消す',
                                icon: const Icon(Icons.cancel_outlined),
                                onPressed: () {
                                  _queryController.clear();
                                  _changed('');
                                  _focus.requestFocus();
                                })),
                    filled: true,
                    fillColor: const Color(0xFFF7F3EE),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide.none)),
                textInputAction: TextInputAction.search,
                onChanged: _changed,
                onSubmitted: (_) => _searchByQuery()),
            if (_suggestions.isNotEmpty) ...[
              for (final place in _suggestions)
                PlaceTile(place: place, onTap: () => _goTo(place)),
              const Divider(),
            ] else
              const Padding(
                  padding: EdgeInsets.fromLTRB(4, 8, 0, 0),
                  child: Text('例  ハマスタ、深浦中 青森、宮崎市 球場',
                      style:
                          TextStyle(fontSize: 12, color: Color(0xFF74635B)))),
            const SizedBox(height: 14),
            const Text('検索範囲',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            _radii(),
            const SizedBox(height: 14),
            FilledButton.icon(
                style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFD84C10),
                    minimumSize: const Size(0, 50),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14))),
                onPressed: _loading ? null : _searchByQuery,
                icon: const Icon(Icons.search),
                label: const Text('会場周辺を検索',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
            const SizedBox(height: 10),
            Row(children: [
              _shortcut(Icons.my_location, '現在地', _searchByCurrentLocation),
              _shortcut(Icons.pin_drop_outlined, '地図で指定',
                  () => _choosePlace(map: true)),
              _shortcut(Icons.stadium_outlined, '地域・施設',
                  () => _choosePlace(map: false)),
            ]),
          ])));

  Widget _shortcut(IconData icon, String text, VoidCallback action) => Expanded(
      child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _loading ? null : action,
          child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(children: [
                Icon(icon, color: const Color(0xFFBC430E)),
                const SizedBox(height: 4),
                Text(text,
                    style: const TextStyle(
                        fontWeight: FontWeight.w600, fontSize: 13)),
              ]))));

  Widget _buildLoading(ThemeData theme) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 20),
      child: Column(children: [
        const LinearProgressIndicator(),
        const SizedBox(height: 14),
        Text(_selectedPlace != null
            ? '近くのお店を探しています…'
            : _locating
                ? '現在地を確認しています…'
                : '会場を探しています…'),
        TextButton(
            onPressed: () => _resetSearch(keepQuery: true),
            child: const Text('検索を中止')),
        const AdBanner(slot: AdConfig.slotLoading, height: 250),
      ]));

  // ── エラー表示 ──────────────────────────────
  Widget _buildError(ThemeData theme) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFFEBEE),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFFFCDD2)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: Color(0xFFC62828)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _error!,
              style: const TextStyle(color: Color(0xFFC62828), fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  // ── 検索結果 ──────────────────────────────
  List<Widget> _buildResults(ThemeData theme) {
    final shops = _visibleShops;
    final categories = _shops.map((s) => s.category).toSet().toList()
      ..sort((a, b) => a.index.compareTo(b.index));
    final nearest = shops.firstOrNull;
    return [
      if (_shops.isNotEmpty)
        Padding(
            padding: const EdgeInsets.fromLTRB(6, 2, 6, 10),
            child: Wrap(spacing: 12, runSpacing: 4, children: [
              Text('${shops.length}件のお店',
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.bold)),
              if (nearest != null)
                Text('最寄り ${nearest.distanceLabel}',
                    style: const TextStyle(
                        color: Color(0xFF297844), fontWeight: FontWeight.w600)),
            ])),
      // リスト / 地図 切り替え
      if (_shops.isNotEmpty)
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Row(
            children: [
              _segButton(
                'リスト',
                Icons.format_list_bulleted,
                !_showMap,
                () => setState(() => _showMap = false),
              ),
              _segButton(
                '地図',
                Icons.map_outlined,
                _showMap,
                () => setState(() => _showMap = true),
              ),
            ],
          ),
        ),

      // カテゴリフィルタ
      if (categories.length > 1)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: SizedBox(
            height: 38,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: categories.map((c) {
                final selected = _activeFilters.contains(c);
                final color = categoryColor(c);
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: FilterChip(
                    label: Text('${c.emoji} ${c.label}'),
                    selected: selected,
                    checkmarkColor: Colors.white,
                    labelStyle: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: selected ? Colors.white : color,
                    ),
                    selectedColor: color,
                    backgroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                      side: BorderSide(color: color.withValues(alpha: 0.4)),
                    ),
                    onSelected: (sel) => setState(() {
                      _listLimit = 40;
                      sel ? _activeFilters.add(c) : _activeFilters.remove(c);
                    }),
                  ),
                );
              }).toList(),
            ),
          ),
        ),

      // 空の場合
      if (_shops.isEmpty)
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(28),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            children: [
              const Text('😢', style: TextStyle(fontSize: 40)),
              const SizedBox(height: 8),
              Text(
                'この範囲では見つかりませんでした',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _radius < 10000
                    ? '検索範囲を広げてみてください'
                    : '会場の位置を確認するか、地域別の掲載店をお試しください',
                style: theme.textTheme.bodySmall,
              ),
              Wrap(alignment: WrapAlignment.center, spacing: 8, children: [
                for (final r in [3000, 5000, 10000])
                  if (_radius < r)
                    OutlinedButton(
                        onPressed: () => _setRadius(r),
                        child: Text('${_distance(r)}に広げる')),
                if (_radius == 10000)
                  TextButton(
                      onPressed: () => _choosePlace(map: true),
                      child: const Text('地図で位置を変更')),
              ]),
            ],
          ),
        ),
      if (shops.isEmpty && _shops.isNotEmpty)
        TextButton(
            onPressed: () => setState(_activeFilters.clear),
            child: const Text('絞り込みを解除')),
      if (_showMap && _shops.isNotEmpty)
        _buildMapView(shops)
      else
        ..._buildShopListWithAds(shops),
    ];
  }

  /// 店舗リストに一定間隔で広告を挟む
  List<Widget> _buildShopListWithAds(List<Shop> shops) {
    final widgets = <Widget>[];
    final visibleCount = shops.length < _listLimit ? shops.length : _listLimit;
    for (var i = 0; i < visibleCount; i++) {
      widgets.add(
        _ShopCard(
          shop: shops[i],
          onOpenMap: () => _openMap(shops[i]),
          onCall: () => _callShop(shops[i]),
        ),
      );
      final isInterval = (i + 1) % AdConfig.inFeedInterval == 0;
      if (isInterval && i != shops.length - 1) {
        widgets.add(const AdBanner(slot: AdConfig.slotInFeed, height: 90));
      }
    }
    if (visibleCount < shops.length) {
      widgets.add(TextButton(
        onPressed: () => setState(() => _listLimit += 40),
        child: Text('さらに表示（残り${shops.length - visibleCount}件）'),
      ));
    }
    return widgets;
  }

  Widget _segButton(
    String label,
    IconData icon,
    bool selected,
    VoidCallback onTap,
  ) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            gradient: selected
                ? const LinearGradient(
                    colors: [Color(0xFFFF7043), Color(0xFFE65100)],
                  )
                : null,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 17,
                color: selected ? Colors.white : Colors.grey.shade600,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: selected ? Colors.white : Colors.grey.shade600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  double _zoomForRadius(int radius) => switch (radius) {
        500 => 14.5,
        1000 => 13.5,
        2000 => 12.5,
        3000 => 11.9,
        5000 => 11.2,
        _ => 10.2,
      };

  Widget _buildMapView(List<Shop> shops) {
    final place = _selectedPlace;
    if (place == null) return const SizedBox.shrink();
    final center = LatLng(place.lat, place.lon);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: SizedBox(
          height: 420,
          child: FlutterMap(
            options: MapOptions(
              initialCenter: center,
              initialZoom: _zoomForRadius(_radius),
              maxZoom: 18,
              interactionOptions: const InteractionOptions(
                flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
              ),
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.bentonavi.app',
              ),
              CircleLayer(
                circles: [
                  CircleMarker(
                    point: center,
                    radius: _radius.toDouble(),
                    useRadiusInMeter: true,
                    color: const Color(0xFFE65100).withValues(alpha: 0.06),
                    borderColor: const Color(
                      0xFFE65100,
                    ).withValues(alpha: 0.45),
                    borderStrokeWidth: 1.5,
                  ),
                ],
              ),
              MarkerLayer(
                markers: [
                  // 会場マーカー
                  Marker(
                    point: center,
                    width: 46,
                    height: 46,
                    child: const Icon(
                      Icons.place,
                      color: Color(0xFFD32F2F),
                      size: 46,
                    ),
                  ),
                ],
              ),
              ShopMarkers(shops: shops, onTap: _showShopSheet),
              const SimpleAttributionWidget(
                source: Text('OpenStreetMap contributors'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showShopSheet(Shop shop) {
    final color = categoryColor(shop.category);
    showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Center(
                      child: Text(
                        shop.category.emoji,
                        style: const TextStyle(fontSize: 26),
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          shop.name,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${shop.category.label} ・ ${shop.distanceLabel} ・ ${shop.walkLabel}',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (shop.isCurated) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE8F5E9),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    shop.verificationStatus == '要営業確認'
                        ? '調査データ・営業内容は要確認'
                        : '調査済み店舗データ',
                    style: const TextStyle(
                      color: Color(0xFF2E7D32),
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
              if (shop.address != null) ...[
                const SizedBox(height: 10),
                _shopDetailRow(Icons.location_on_outlined, shop.address!),
              ],
              if (shop.phone != null) ...[
                const SizedBox(height: 8),
                _shopDetailRow(Icons.phone_outlined, shop.phone!),
              ],
              const SizedBox(height: 8),
              _DeliveryBadge(availability: shop.deliveryAvailability),
              if (shop.openingHours != null) ...[
                const SizedBox(height: 10),
                _shopDetailRow(Icons.schedule, '営業時間: ${shop.openingHours}'),
              ],
              if (shop.notes != null) ...[
                const SizedBox(height: 8),
                _shopDetailRow(Icons.info_outline, shop.notes!),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  if (shop.phone != null) ...[
                    Expanded(
                      child: SizedBox(
                        height: 48,
                        child: OutlinedButton.icon(
                          onPressed: () => _callShop(shop),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF2E7D32),
                            side: const BorderSide(color: Color(0xFF2E7D32)),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          icon: const Icon(Icons.phone),
                          label: const Text(
                            '電話する',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: SizedBox(
                      height: 48,
                      child: ElevatedButton.icon(
                        onPressed: () {
                          Navigator.pop(context);
                          _openMap(shop);
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFFE65100),
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        icon: const Icon(Icons.directions_walk),
                        label: const Text(
                          '経路を見る',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  ),
                  if (shop.sourceUrl != null) ...[
                    const SizedBox(width: 8),
                    IconButton.filledTonal(
                      onPressed: () => launchUrl(Uri.parse(shop.sourceUrl!)),
                      tooltip: '情報源を開く',
                      icon: const Icon(Icons.open_in_new),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _shopDetailRow(IconData icon, String text) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 14, color: Colors.grey.shade500),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
          ),
        ),
      ],
    );
  }

  // ── フッターリンク ──────────────────────────
  /// 記事などの静的ページの公開先。
  /// Webでは同じサイト内にあるため相対解決でよいが、ネイティブでは
  /// Uri.base が端末内のパス(file://)を指すため絶対URLが必要。
  static const _siteBaseUrl = 'https://hammy-the-cat.github.io/bento-navi/';

  Future<void> _openPage(String page) async {
    // ネイティブからは ?app=1 を付ける。ページ側(app-view.js)がこれを見て
    // 「アプリを開く」等のWeb版へのリンクを隠し、戻り方を案内する。
    final uri =
        kIsWeb ? Uri.base.resolve(page) : Uri.parse('$_siteBaseUrl$page?app=1');
    var opened = false;
    try {
      // アプリ内ブラウザで開く(アプリから離脱させない)
      opened = await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
      if (!opened) {
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    } catch (_) {
      opened = false;
    }
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('ページを開けませんでした（$uri）'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Widget _buildFooterLinks(ThemeData theme) {
    final linkStyle = TextStyle(
      fontSize: 12,
      color: Colors.grey.shade600,
      decoration: TextDecoration.underline,
      decorationColor: Colors.grey.shade400,
    );
    Widget link(String label, String page) => InkWell(
          onTap: () => _openPage(page),
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Text(label, style: linkStyle),
          ),
        );
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        children: [
          Wrap(
            alignment: WrapAlignment.center,
            children: [
              link('記事一覧', 'articles.html'),
              link('使い方', 'guide.html'),
              link('よくある質問', 'faq.html'),
              link('運営者について', 'about.html'),
              link('プライバシーポリシー', 'privacy.html'),
              link('学校データの出典', 'school-data.html'),
              link('会場データの出典', 'venue-data.html'),
              const MobileAdPrivacyButton(),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '地図データ © OpenStreetMap contributors',
            style: TextStyle(fontSize: 10, color: Colors.grey.shade400),
          ),
        ],
      ),
    );
  }

  // ── 検索履歴 ──────────────────────────────
  Widget _buildHistory(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Row(
              children: [
                Icon(Icons.history, size: 16, color: Colors.grey.shade600),
                const SizedBox(width: 6),
                Text(
                  '最近の検索',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: Colors.grey.shade600,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _history.map((q) {
              return ActionChip(
                avatar: const Icon(
                  Icons.replay,
                  size: 14,
                  color: Color(0xFFE65100),
                ),
                label: Text(
                  q,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                backgroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                  side: BorderSide(color: Colors.orange.shade200),
                ),
                onPressed: () {
                  _queryController.text = q;
                  _searchByQuery();
                },
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  // ── Tips カード ──────────────────────────────
  Widget _buildTipsCard(ThemeData theme) {
    const tips = [
      ['🕖', '試合当日の朝は会場近くのコンビニが売り切れがち。少し離れた店も候補に。'],
      ['🍙', 'スーパーの弁当・惣菜コーナーは朝9〜10時頃から並び始めることが多い。'],
      ['🥶', '夏場は保冷バッグ持参が安心。傷みにくいおにぎり系がおすすめ。'],
      ['🚌', 'チームでまとめ買いするなら、前日にスーパーへ予約の電話をしておくと確実。'],
    ];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF8E1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text('💡', style: TextStyle(fontSize: 18)),
              ),
              const SizedBox(width: 10),
              Text(
                '遠征弁当のコツ',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          ...tips.asMap().entries.map((entry) {
            final t = entry.value;
            final isLast = entry.key == tips.length - 1;
            return Container(
              margin: EdgeInsets.only(bottom: isLast ? 0 : 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFFAF6F1),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(t[0], style: const TextStyle(fontSize: 20)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      t[1],
                      style: theme.textTheme.bodySmall?.copyWith(
                        height: 1.5,
                        color: const Color(0xFF5D4037),
                      ),
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }
}

class _DeliveryBadge extends StatelessWidget {
  final DeliveryAvailability availability;

  const _DeliveryBadge({required this.availability});

  @override
  Widget build(BuildContext context) {
    final color = deliveryColor(availability);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.local_shipping_outlined, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            availability.label,
            style: TextStyle(
              color: color,
              fontSize: 10,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

// ── 店舗カード ──────────────────────────────
class _ShopCard extends StatelessWidget {
  final Shop shop;
  final VoidCallback onOpenMap;
  final VoidCallback onCall;

  const _ShopCard({
    required this.shop,
    required this.onOpenMap,
    required this.onCall,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = categoryColor(shop.category);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onOpenMap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                // カテゴリアイコン
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Center(
                    child: Text(
                      shop.category.emoji,
                      style: const TextStyle(fontSize: 26),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                // 店舗情報
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        shop.name,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              shop.category.label,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: color,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Icon(
                            Icons.directions_walk,
                            size: 13,
                            color: Colors.grey.shade500,
                          ),
                          Text(
                            shop.walkLabel.replaceAll('徒歩 ', ''),
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        ],
                      ),
                      if (shop.openingHours != null) ...[
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Icon(
                              Icons.schedule,
                              size: 12,
                              color: Colors.grey.shade500,
                            ),
                            const SizedBox(width: 3),
                            Expanded(
                              child: Text(
                                shop.openingHours!,
                                style: TextStyle(
                                  fontSize: 10,
                                  color: Colors.grey.shade600,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 4),
                      _DeliveryBadge(availability: shop.deliveryAvailability),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                // 距離バッジ + 経路
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      shop.distanceLabel,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: color,
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (shop.phone != null) ...[
                      SizedBox(
                        height: 30,
                        child: OutlinedButton.icon(
                          onPressed: onCall,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF2E7D32),
                            side: const BorderSide(color: Color(0xFF81C784)),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 30),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          icon: const Icon(Icons.phone, size: 13),
                          label: const Text(
                            '電話',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                    ],
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [Color(0xFFFF7043), Color(0xFFE65100)],
                        ),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: const [
                          Icon(Icons.near_me, size: 12, color: Colors.white),
                          SizedBox(width: 3),
                          Text(
                            '経路',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
