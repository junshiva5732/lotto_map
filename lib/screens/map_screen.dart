import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../main.dart';
import '../models/store.dart';
import '../services/map_config.dart';
import '../services/navigation_apps.dart';
import '../services/place_index.dart';
import '../services/share_store.dart';
import '../widgets/store_widgets.dart';
import 'store_detail_screen.dart';

class MapScreen extends StatefulWidget {
  final AppServices services;
  const MapScreen({super.key, required this.services});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  final _map = MapController();
  List<Store> _filtered = const [];
  List<Marker> _markers = const [];
  LatLng? _myLocation;
  bool _locating = false;
  Timer? _debounce;
  bool _mapReady = false;

  // 검색
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  Timer? _searchDebounce;
  List<Store> _hits = const [];
  String _query = '';

  // 역·지역 검색 (내장 데이터, 첫 실행 때 한 번 로드)
  PlaceIndex? _places;
  List<Place> _placeHits = const [];

  /// 검색으로 이동한 역·지역. 지도에 표시한다.
  Place? _place;

  /// "모두 지도에 보기" 로 적용된 검색 결과. null 이면 필터 전체를 그린다.
  List<Store>? _applied;

  /// 마지막으로 탭한 판매점. 핀을 키우고 테두리를 바꿔 어느 점포를 보고 있는지 표시한다.
  String? _selectedId;

  AppServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    s.state.addListener(_onStateChanged);
    s.repo.addListener(_recompute);
    s.memos.addListener(_rebuildMarkers);
    _search.addListener(_onSearchChanged);
    _searchFocus.addListener(() => setState(() {}));
    _recompute();
    PlaceIndex.load().then((p) {
      if (!mounted) return;
      _places = p;
      if (_query.isNotEmpty) {
        setState(() => _placeHits = p.search(_query));
      }
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchDebounce?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    s.state.removeListener(_onStateChanged);
    s.repo.removeListener(_recompute);
    s.memos.removeListener(_rebuildMarkers);
    _map.dispose();
    super.dispose();
  }

  void _onStateChanged() {
    _recompute();
    _consumeFocus();
    if (_applied != null) {
      _clearSearch(); // 필터가 바뀌면 검색 결과 표시 해제
    } else if (_query.isNotEmpty) {
      _query = '';
      _runSearch();
    }
  }

  /// 다른 탭에서 "지도에서 보기" 를 눌렀을 때
  void _consumeFocus() {
    final p = s.state.takeFocus();
    if (p == null || !_mapReady) return;
    _map.move(p, 16.5);
  }

  /// 필터 통과 판매점 목록 갱신 (필터·데이터가 바뀔 때만)
  void _recompute() {
    final last = s.repo.lastRound;
    _filtered = s.repo.stores
        .where((st) => s.state.passes(st, last))
        .toList(growable: false);
    _rebuildMarkers();
  }

  void _scheduleRebuild() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 80), _rebuildMarkers);
  }

  void _rebuildMarkers() {
    if (!mounted || !_mapReady) return;
    final camera = _map.camera;
    final zoom = camera.zoom;
    final b = camera.visibleBounds;
    // 화면 밖 20% 여유
    final dLat = (b.north - b.south) * .2, dLng = (b.east - b.west) * .2;
    final n = b.north + dLat,
        so = b.south - dLat,
        e = b.east + dLng,
        w = b.west - dLng;
    final source = _applied ?? _filtered;
    final visible = source.where(
      (st) => st.lat <= n && st.lat >= so && st.lng <= e && st.lng >= w,
    );
    final last = s.repo.lastRound;
    final minRound = s.state.minRound(last);

    final markers = <Marker>[];
    if (zoom >= MapConfig.clusterUntilZoom) {
      for (final st in visible) {
        markers.add(_storeMarker(st, minRound));
      }
    } else {
      // 화면 픽셀 기준 격자 클러스터링 (Web Mercator)
      final scale = 256 * math.pow(2, zoom).toDouble();
      const cell = 64.0;
      final buckets = <int, _Cluster>{};
      for (final st in visible) {
        final x = (st.lng + 180) / 360 * scale;
        final latR = st.lat * math.pi / 180;
        final y =
            (1 - math.log(math.tan(latR) + 1 / math.cos(latR)) / math.pi) /
            2 *
            scale;
        final key = (x ~/ cell) * 1000003 + (y ~/ cell);
        final (f, sec) = st.countsSince(minRound);
        (buckets[key] ??= _Cluster()).add(
          st,
          f + (s.state.firstOnly ? 0 : sec),
        );
      }
      for (final c in buckets.values) {
        if (c.stores.length == 1) {
          markers.add(_storeMarker(c.stores.first, minRound));
        } else {
          markers.add(_clusterMarker(c, zoom));
        }
      }
    }
    // 선택된 핀이 다른 핀에 가려지지 않게 맨 뒤(위)로
    if (_selectedId != null) {
      final i = markers.indexWhere((m) => m.key == ValueKey(_selectedId));
      if (i >= 0) markers.add(markers.removeAt(i));
    }
    setState(() => _markers = markers);
  }

  Marker _storeMarker(Store st, int minRound) {
    final (first, second) = st.countsSince(minRound);
    final isFav = s.memos.isFavorite(st.id);
    final selected = st.id == _selectedId;
    final big = first >= 3;
    var size = big ? 44.0 : 36.0;
    if (selected) size += 14;
    return Marker(
      key: ValueKey(st.id),
      point: LatLng(st.lat, st.lng),
      width: size,
      height: size + 6,
      alignment: Alignment.topCenter,
      child: GestureDetector(
        onTap: () => _selectStore(st),
        child: _Pin(
          label: first > 0 ? '$first' : '2',
          color: first > 0 ? kGold : kSilver,
          size: size,
          favorite: isFav,
          closed: st.isClosed,
          secondOnly: first == 0 && second > 0,
          selected: selected,
        ),
      ),
    );
  }

  /// 핀 탭: 선택 표시 + 바텀시트
  void _selectStore(Store st) {
    _selectedId = st.id;
    _rebuildMarkers();
    _showStoreSheet(st);
  }

  Marker _clusterMarker(_Cluster c, double zoom) {
    final count = c.stores.length;
    final size = count >= 100 ? 52.0 : (count >= 20 ? 46.0 : 40.0);
    final scheme = Theme.of(context).colorScheme;
    return Marker(
      point: c.center,
      width: size,
      height: size,
      child: GestureDetector(
        onTap:
            () => _map.move(c.center, math.min(zoom + 2.5, MapConfig.maxZoom)),
        child: Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: scheme.primary.withValues(alpha: .88),
            border: Border.all(color: Colors.white, width: 2.5),
            boxShadow: const [
              BoxShadow(
                blurRadius: 6,
                color: Colors.black38,
                offset: Offset(0, 2),
              ),
            ],
          ),
          alignment: Alignment.center,
          child: Text(
            '$count',
            style: TextStyle(
              color: scheme.onPrimary,
              fontWeight: FontWeight.w800,
              fontSize: count >= 1000 ? 12 : 14,
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- 내 위치

  Future<void> _goMyLocation() async {
    if (_locating) return;
    setState(() => _locating = true);
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _toast('기기의 위치 서비스가 꺼져 있습니다');
        return;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        _toast('위치 권한이 없어 내 주변을 찾을 수 없습니다');
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
        ),
      ).timeout(const Duration(seconds: 12));
      _myLocation = LatLng(pos.latitude, pos.longitude);
      _map.move(_myLocation!, 14.5);
    } catch (e) {
      _toast('현재 위치를 가져오지 못했습니다');
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  // ---------------------------------------------------------------- 검색

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 150), _runSearch);
  }

  void _runSearch() {
    final q = _search.text.trim();
    if (q == _query) return;
    _query = q;
    if (q.isEmpty) {
      setState(() {
        _hits = const [];
        _placeHits = const [];
      });
      return;
    }
    final placeHits = _places?.search(q) ?? const <Place>[];
    // 현재 필터(1등만·기간 등)를 통과한 판매점 중 상호/주소 일치. 없으면 전체에서.
    var hits =
        _filtered
            .where((st) => st.name.contains(q) || st.addr.contains(q))
            .toList();
    if (hits.isEmpty) {
      hits =
          s.repo.stores
              .where((st) => st.name.contains(q) || st.addr.contains(q))
              .toList();
    }
    hits.sort((a, b) {
      // 상호 일치 우선, 그다음 1등 횟수
      final an = a.name.contains(q) ? 0 : 1, bn = b.name.contains(q) ? 0 : 1;
      if (an != bn) return an - bn;
      return b.firstCount.compareTo(a.firstCount);
    });
    setState(() {
      _hits = hits;
      _placeHits = placeHits;
    });
  }

  void _clearSearch() {
    _search.clear();
    _searchFocus.unfocus();
    setState(() {
      _hits = const [];
      _placeHits = const [];
      _query = '';
      _applied = null;
      _place = null;
    });
    _rebuildMarkers();
  }

  /// 검색 결과 전체가 보이도록 지도를 맞춘다 (지역 검색용).
  void _fitHits() {
    if (_hits.isEmpty) return;
    _searchFocus.unfocus();
    _applied = _hits; // 검색 결과만 지도에 표시
    if (_hits.length == 1) {
      _map.move(LatLng(_hits.first.lat, _hits.first.lng), 16.5);
    } else {
      final pts = _hits.take(2000).map((st) => LatLng(st.lat, st.lng)).toList();
      _map.fitCamera(
        CameraFit.bounds(
          bounds: LatLngBounds.fromPoints(pts),
          padding: const EdgeInsets.fromLTRB(40, 200, 40, 80),
          maxZoom: 16,
        ),
      );
    }
    _rebuildMarkers(); // 포커스 해제로 결과 목록 숨김 + 마커 갱신
  }

  /// 엔터: 역·지역 이름과 정확히 같으면 그곳으로, 아니면 기존처럼 판매점 결과를 지도에.
  void _onSubmit() {
    final exact = _places?.exact(_query);
    if (exact != null) {
      _goToPlace(exact);
    } else if (_hits.isNotEmpty) {
      _fitHits();
    } else if (_placeHits.isNotEmpty) {
      _goToPlace(_placeHits.first);
    } else {
      _searchFocus.unfocus();
    }
  }

  /// 역·지역으로 지도 이동. 판매점은 필터 전체를 그대로 보여 준다.
  void _goToPlace(Place p) {
    _searchFocus.unfocus();
    final label = p.displayName;
    _query = label; // 아래 text 변경이 다시 검색을 돌리지 않게
    _search.text = label;
    _search.selection = TextSelection.collapsed(offset: label.length);
    setState(() {
      _applied = null;
      _place = p;
      _hits = const [];
      _placeHits = const [];
    });
    final b = p.bounds;
    if (b != null && p.kind != PlaceKind.station) {
      _map.fitCamera(
        CameraFit.bounds(
          bounds: LatLngBounds(LatLng(b[0], b[1]), LatLng(b[2], b[3])),
          padding: const EdgeInsets.fromLTRB(30, 170, 30, 60),
          maxZoom: p.kind == PlaceKind.sido ? 11 : 14,
        ),
      );
    } else {
      _map.move(p.point, p.zoom);
    }
    _rebuildMarkers();
  }

  void _goToHit(Store st) {
    _searchFocus.unfocus();
    _applied = null;
    _map.move(LatLng(st.lat, st.lng), 16.5);
    _selectStore(st);
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  // ---------------------------------------------------------------- 마커 탭

  void _showStoreSheet(Store st) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder:
          (ctx) => ListenableBuilder(
            listenable: s.memos,
            builder: (ctx, _) {
              final memo = s.memos.of(st.id);
              return SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              st.name,
                              style: Theme.of(ctx).textTheme.titleLarge
                                  ?.copyWith(fontWeight: FontWeight.w800),
                            ),
                          ),
                          Builder(
                            builder:
                                (bctx) => IconButton(
                                  tooltip: '공유하기',
                                  icon: const Icon(Icons.share_outlined),
                                  onPressed: () => shareStore(bctx, st),
                                ),
                          ),
                          IconButton(
                            icon: Icon(
                              (memo?.favorite ?? false)
                                  ? Icons.star
                                  : Icons.star_border,
                              color: (memo?.favorite ?? false) ? kGold : null,
                            ),
                            onPressed: () => s.memos.toggleFavorite(st.id),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        st.addr,
                        style: TextStyle(
                          color: Theme.of(ctx).colorScheme.outline,
                        ),
                      ),
                      const SizedBox(height: 10),
                      WinBadges(first: st.firstCount, second: st.secondCount),
                      if (st.lastFirstRound != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            '최근 1등: ${st.lastFirstRound}회',
                            style: Theme.of(ctx).textTheme.bodySmall,
                          ),
                        ),
                      if (memo != null && memo.text.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color:
                                Theme.of(
                                  ctx,
                                ).colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '📝 ${memo.text}',
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: () {
                                Navigator.of(ctx).pop();
                                StoreDetailScreen.open(context, s, st);
                              },
                              icon: const Icon(Icons.edit_note),
                              label: Text(
                                memo == null || memo.text.isEmpty
                                    ? '상세 · 메모 쓰기'
                                    : '상세 · 메모 수정',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: () {
                              Navigator.of(ctx).pop();
                              openDirections(context, st);
                            },
                            onLongPress: () {
                              Navigator.of(ctx).pop();
                              openDirections(context, st, forcePicker: true);
                            },
                            icon: const Icon(Icons.directions),
                            label: const Text('길찾기'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
    );
  }

  // ---------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      children: [
        FlutterMap(
          mapController: _map,
          options: MapOptions(
            initialCenter: MapConfig.initialCenter,
            initialZoom: MapConfig.initialZoom,
            minZoom: MapConfig.minZoom,
            maxZoom: MapConfig.maxZoom,
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
            ),
            onMapReady: () {
              _mapReady = true;
              _rebuildMarkers();
              _consumeFocus();
            },
            onPositionChanged: (_, _) => _scheduleRebuild(),
            onTap: (_, _) {
              _searchFocus.unfocus();
              if (_selectedId != null) {
                _selectedId = null;
                _rebuildMarkers();
              }
            },
          ),
          children: [
            TileLayer(
              urlTemplate: MapConfig.tileUrl,
              userAgentPackageName: MapConfig.userAgentPackage,
              maxNativeZoom: 19,
            ),
            if (_myLocation != null)
              MarkerLayer(
                markers: [
                  Marker(
                    point: _myLocation!,
                    width: 22,
                    height: 22,
                    child: Container(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.blueAccent,
                        border: Border.all(color: Colors.white, width: 3),
                        boxShadow: const [
                          BoxShadow(blurRadius: 6, color: Colors.black38),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            if (_place != null)
              MarkerLayer(
                markers: [
                  Marker(
                    point: _place!.point,
                    width: 140,
                    height: 56,
                    alignment: Alignment.topCenter,
                    child: IgnorePointer(child: _PlaceFlag(place: _place!)),
                  ),
                ],
              ),
            MarkerLayer(markers: _markers),
            // 지도 출처 표기 (브이월드 약관상 필수). flutter_map 기본 위젯 대신 작게.
            if (MapConfig.attribution.isNotEmpty)
              Align(
                alignment: Alignment.bottomLeft,
                child: Container(
                  margin: const EdgeInsets.only(left: 6, bottom: 4),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: .7),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    '© ${MapConfig.attribution}',
                    style: const TextStyle(fontSize: 10, color: Colors.black87),
                  ),
                ),
              ),
          ],
        ),

        // 상단 필터
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: SafeArea(
            bottom: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Material(
                    elevation: 3,
                    borderRadius: BorderRadius.circular(999),
                    color: scheme.surface,
                    child: ListenableBuilder(
                      listenable: s.repo,
                      builder:
                          (_, _) => TextField(
                            controller: _search,
                            focusNode: _searchFocus,
                            textInputAction: TextInputAction.search,
                            onSubmitted: (_) => _onSubmit(),
                            decoration: InputDecoration(
                              hintText:
                                  '역·지역·상호 검색  (명당 ${_filtered.length}곳 · ${s.repo.lastRound}회)',
                              hintStyle: const TextStyle(fontSize: 14),
                              prefixIcon: const Icon(Icons.search),
                              suffixIcon:
                                  _query.isNotEmpty || _searchFocus.hasFocus
                                      ? IconButton(
                                        icon: const Icon(Icons.close),
                                        onPressed: _clearSearch,
                                      )
                                      : (s.repo.refreshing
                                          ? const Padding(
                                            padding: EdgeInsets.all(14),
                                            child: SizedBox(
                                              width: 14,
                                              height: 14,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            ),
                                          )
                                          : null),
                              border: InputBorder.none,
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 12,
                              ),
                            ),
                          ),
                    ),
                  ),
                ),
                Material(
                  color: Colors.transparent,
                  child: FilterBar(state: s.state),
                ),
                if (_applied != null && !_searchFocus.hasFocus)
                  Padding(
                    padding: const EdgeInsets.only(left: 12, top: 2),
                    child: Chip(
                      avatar: const Icon(Icons.search, size: 16),
                      label: Text("'$_query' 결과 ${_applied!.length}곳만 표시 중"),
                      onDeleted: _clearSearch,
                      deleteIcon: const Icon(Icons.close, size: 16),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                if (_query.isNotEmpty && _searchFocus.hasFocus)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Material(
                      elevation: 4,
                      borderRadius: BorderRadius.circular(16),
                      color: scheme.surface,
                      clipBehavior: Clip.antiAlias,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: MediaQuery.sizeOf(context).height * .45,
                        ),
                        child:
                            _hits.isEmpty && _placeHits.isEmpty
                                ? const Padding(
                                  padding: EdgeInsets.all(20),
                                  child: Text('일치하는 역·지역·판매점이 없습니다'),
                                )
                                : ListView(
                                  shrinkWrap: true,
                                  padding: EdgeInsets.zero,
                                  children: [
                                    for (final p in _placeHits)
                                      ListTile(
                                        dense: true,
                                        leading: CircleAvatar(
                                          radius: 14,
                                          backgroundColor:
                                              scheme.primaryContainer,
                                          child: Icon(
                                            p.kind == PlaceKind.station
                                                ? Icons.train
                                                : Icons.place,
                                            size: 16,
                                            color: scheme.onPrimaryContainer,
                                          ),
                                        ),
                                        title: Text(
                                          p.displayName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        subtitle: Text(
                                          [
                                            p.kindLabel,
                                            if (p.parent.isNotEmpty) p.parent,
                                          ].join(' · '),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        trailing: Icon(
                                          Icons.near_me_outlined,
                                          size: 18,
                                          color: scheme.primary,
                                        ),
                                        onTap: () => _goToPlace(p),
                                      ),
                                    if (_placeHits.isNotEmpty &&
                                        _hits.isNotEmpty)
                                      const Divider(height: 1),
                                    if (_hits.length > 1)
                                      ListTile(
                                        dense: true,
                                        leading: Icon(
                                          Icons.zoom_out_map,
                                          color: scheme.primary,
                                        ),
                                        title: Text(
                                          "'$_query' 일치 ${_hits.length}곳 모두 지도에 보기",
                                          style: TextStyle(
                                            color: scheme.primary,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        onTap: _fitHits,
                                      ),
                                    for (final st in _hits.take(30))
                                      ListTile(
                                        dense: true,
                                        leading: CircleAvatar(
                                          radius: 14,
                                          backgroundColor:
                                              st.firstCount > 0
                                                  ? kGold
                                                  : kSilver,
                                          child: Text(
                                            '${st.firstCount}',
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w800,
                                              color: Colors.black87,
                                            ),
                                          ),
                                        ),
                                        title: Text(
                                          st.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        subtitle: Text(
                                          st.addr,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        onTap: () => _goToHit(st),
                                      ),
                                    if (_hits.length > 30)
                                      Padding(
                                        padding: const EdgeInsets.all(10),
                                        child: Text(
                                          '외 ${_hits.length - 30}곳 — 더 구체적으로 검색하거나 "모두 지도에 보기"',
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: scheme.outline,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),

        // 내 위치
        Positioned(
          right: 12,
          bottom: 24,
          child: FloatingActionButton.small(
            heroTag: 'myloc',
            onPressed: _goMyLocation,
            child:
                _locating
                    ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                    : const Icon(Icons.my_location),
          ),
        ),
      ],
    );
  }
}

class _Cluster {
  final stores = <Store>[];
  double _lat = 0, _lng = 0;
  int weight = 0;

  void add(Store s, int w) {
    stores.add(s);
    _lat += s.lat;
    _lng += s.lng;
    weight += w;
  }

  LatLng get center => LatLng(_lat / stores.length, _lng / stores.length);
}

/// 판매점 핀: 원 안에 1등 횟수
class _Pin extends StatelessWidget {
  final String label;
  final Color color;
  final double size;
  final bool favorite;
  final bool closed;
  final bool secondOnly;
  final bool selected;
  const _Pin({
    required this.label,
    required this.color,
    required this.size,
    required this.favorite,
    required this.closed,
    required this.secondOnly,
    this.selected = false,
  });

  @override
  Widget build(BuildContext context) {
    final fill = closed ? color.withValues(alpha: .45) : color;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: fill,
                border: Border.all(
                  color: selected ? const Color(0xFFD32F2F) : Colors.white,
                  width: selected ? 4 : 2,
                ),
                boxShadow:
                    selected
                        ? [
                          BoxShadow(
                            blurRadius: 14,
                            spreadRadius: 3,
                            color: const Color(
                              0xFFD32F2F,
                            ).withValues(alpha: .55),
                          ),
                        ]
                        : const [
                          BoxShadow(
                            blurRadius: 5,
                            color: Colors.black38,
                            offset: Offset(0, 2),
                          ),
                        ],
              ),
              alignment: Alignment.center,
              child:
                  secondOnly
                      ? const Text(
                        '2등',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          color: Colors.black87,
                        ),
                      )
                      : Padding(
                        // 두 자리 이상(52 등)도 잘리지 않게 원 안에 맞춰 축소
                        padding: const EdgeInsets.symmetric(horizontal: 5),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            label,
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              fontSize: size * .42,
                              fontWeight: FontWeight.w900,
                              color: Colors.black87,
                            ),
                          ),
                        ),
                      ),
            ),
            // 즐겨찾기 별 배지
            if (favorite)
              Positioned(
                right: -4,
                top: -4,
                child: Container(
                  padding: const EdgeInsets.all(2),
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white,
                  ),
                  child: const Icon(
                    Icons.star,
                    size: 12,
                    color: Colors.redAccent,
                  ),
                ),
              ),
          ],
        ),
        // 아래쪽 꼬리
        CustomPaint(size: const Size(10, 6), painter: _TailPainter(fill)),
      ],
    );
  }
}

class _TailPainter extends CustomPainter {
  final Color color;
  _TailPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final p =
        ui.Path()
          ..moveTo(0, 0)
          ..lineTo(size.width, 0)
          ..lineTo(size.width / 2, size.height)
          ..close();
    canvas.drawPath(p, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_TailPainter old) => old.color != color;
}

/// 검색으로 이동한 역·지역 표시 (이름표 + 아래 점)
class _PlaceFlag extends StatelessWidget {
  final Place place;
  const _PlaceFlag({required this.place});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: scheme.primary,
            borderRadius: BorderRadius.circular(8),
            boxShadow: const [BoxShadow(blurRadius: 4, color: Colors.black38)],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                place.kind == PlaceKind.station ? Icons.train : Icons.place,
                size: 14,
                color: scheme.onPrimary,
              ),
              const SizedBox(width: 3),
              Flexible(
                child: Text(
                  place.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: scheme.onPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
        ),
        CustomPaint(size: const Size(10, 6), painter: _TailPainter(scheme.primary)),
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: scheme.primary,
            border: Border.all(color: Colors.white, width: 2),
          ),
        ),
      ],
    );
  }
}
