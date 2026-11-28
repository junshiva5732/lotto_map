import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart';

/// 장소 종류
enum PlaceKind { station, sido, sigungu, dong }

/// 검색창에서 이동할 수 있는 장소 (지하철·기차역, 시·도, 시·군·구, 동·읍·면).
///
/// 데이터는 `assets/data/places.json` (tool/fetch_places.py 로 생성, OpenStreetMap + 판매점 주소).
/// 오프라인 내장 데이터라 검색에 네트워크·API 키가 필요 없다.
class Place {
  final String name;
  final PlaceKind kind;
  final double lat;
  final double lng;

  /// 상위 지역 (예: "서울 강남구"). 없으면 빈 문자열.
  final String parent;
  final List<String> aliases;

  /// 시·도 / 시·군·구 영역 [south, west, north, east]
  final List<double>? bounds;

  /// 검색용 정규화 키들 (공백 제거, 역은 '역' 제거)
  final List<String> keys;

  Place._(
    this.name,
    this.kind,
    this.lat,
    this.lng,
    this.parent,
    this.aliases,
    this.bounds,
    this.keys,
  );

  factory Place.fromRow(List<dynamic> r) {
    final kind = switch (r[1] as String) {
      'st' => PlaceKind.station,
      'si' => PlaceKind.sido,
      'gu' => PlaceKind.sigungu,
      _ => PlaceKind.dong,
    };
    final name = r[0] as String;
    final aliases = (r[5] as List).cast<String>();
    final b = r.length > 6 ? (r[6] as List).map((e) => (e as num).toDouble()).toList() : null;
    final keys = <String>{
      PlaceIndex.norm(name),
      for (final a in aliases) PlaceIndex.norm(a),
    }.where((k) => k.isNotEmpty).toList();
    return Place._(
      name,
      kind,
      (r[2] as num).toDouble(),
      (r[3] as num).toDouble(),
      r[4] as String,
      aliases,
      b,
      keys,
    );
  }

  LatLng get point => LatLng(lat, lng);

  /// 화면에 보여 줄 이름: 역은 "강남역"
  String get displayName =>
      kind == PlaceKind.station && !name.endsWith('역') ? '$name역' : name;

  String get kindLabel => switch (kind) {
        PlaceKind.station => '역',
        PlaceKind.sido => '시·도',
        PlaceKind.sigungu => '시·군·구',
        PlaceKind.dong => '동네',
      };

  /// 이동할 때 줌
  double get zoom => switch (kind) {
        PlaceKind.station => 15.5,
        PlaceKind.dong => 15.0,
        PlaceKind.sigungu => 13.0,
        PlaceKind.sido => 10.0,
      };
}

class PlaceIndex {
  PlaceIndex._(this.places);

  final List<Place> places;

  static Future<PlaceIndex>? _loading;

  /// 처음 한 번만 불러온다 (약 1~2MB JSON, isolate 에서 파싱).
  static Future<PlaceIndex> load() => _loading ??= () async {
        try {
          final raw = await rootBundle.loadString('assets/data/places.json');
          return PlaceIndex._(await compute(_parse, raw));
        } catch (e) {
          debugPrint('places load failed: $e');
          return PlaceIndex._(const []);
        }
      }();

  static List<Place> _parse(String raw) {
    final j = jsonDecode(raw) as Map<String, dynamic>;
    return [for (final r in j['places'] as List) Place.fromRow(r as List)];
  }

  /// 공백 제거 + 소문자. 끝의 '역'은 떼어 "강남역" = "강남" 으로 맞춘다.
  static String norm(String s) {
    var t = s.replaceAll(RegExp(r'\s+'), '').toLowerCase();
    if (t.length > 1 && t.endsWith('역')) t = t.substring(0, t.length - 1);
    return t;
  }

  /// 검색. 완전 일치 > 앞부분 일치 > 포함 순, 같은 등급에서는 역 > 시·군·구 > 시·도 > 동네.
  List<Place> search(String query, {int limit = 6}) {
    final raw = query.replaceAll(RegExp(r'\s+'), '');
    if (raw.isEmpty) return const [];
    final q = norm(raw);
    final wantsStation = raw.length > 1 && raw.endsWith('역');
    final scored = <(int, Place)>[];
    for (final p in places) {
      var best = 99;
      for (final k in p.keys) {
        final int sc;
        if (k == q) {
          sc = 0;
        } else if (k.startsWith(q)) {
          sc = 1;
        } else if (q.length >= 2 && k.contains(q)) {
          sc = 2;
        } else {
          continue;
        }
        if (sc < best) best = sc;
      }
      // "강남구" 처럼 전체 이름(구·동 접미사 포함) 입력도 완전 일치로
      if (best > 0 && norm(p.displayName) == q) best = 0;
      if (best == 99) continue;
      // 한 글자 검색은 완전 일치·앞부분만
      if (q.length < 2 && best > 1) continue;
      final kindRank = switch (p.kind) {
        PlaceKind.station => wantsStation ? 0 : 1,
        PlaceKind.sigungu => wantsStation ? 2 : 0,
        PlaceKind.sido => 2,
        PlaceKind.dong => 3,
      };
      // 역을 찾는데 다른 종류면 뒤로
      final penalty = wantsStation && p.kind != PlaceKind.station ? 10 : 0;
      scored.add((penalty + best * 4 + kindRank, p));
    }
    scored.sort((a, b) {
      final c = a.$1.compareTo(b.$1);
      if (c != 0) return c;
      return a.$2.name.length.compareTo(b.$2.name.length);
    });
    return [for (final s in scored.take(limit)) s.$2];
  }

  /// 엔터를 눌렀을 때 바로 이동할 장소 (입력이 장소 이름과 정확히 같을 때만).
  /// 예: "강남역", "강남구", "서울", "역삼동". "강남" 만 치면 기존처럼 판매점 검색 결과를 보여 준다.
  Place? exact(String query) {
    final raw = query.replaceAll(RegExp(r'\s+'), '');
    if (raw.isEmpty) return null;
    for (final p in search(query, limit: 3)) {
      if (p.kind == PlaceKind.station) {
        if (raw.endsWith('역') && norm(raw) == norm(p.name)) return p;
        if (p.aliases.any((a) => norm(a) == norm(raw)) && raw.endsWith('역')) return p;
      } else {
        if (norm(p.displayName) == norm(raw) || p.aliases.any((a) => norm(a) == norm(raw))) {
          return p;
        }
      }
    }
    return null;
  }
}
