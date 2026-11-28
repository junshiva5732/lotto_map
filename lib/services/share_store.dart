import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../models/store.dart';

/// 판매점 공유 (카카오톡·문자 등 기기 공유 시트).
///
/// 받는 사람이 앱이 없어도 볼 수 있게 카카오맵 웹 링크를 넣고,
/// 끝에 앱 설치 링크를 붙여 자연스럽게 설치를 유도한다.
const kPlayStoreUrl =
    'https://play.google.com/store/apps/details?id=com.jun5731.lotto_map';

String storeShareText(Store st) {
  final first = st.firstCount, second = st.secondCount;
  final wins = [
    if (first > 0) '1등 $first회',
    if (second > 0) '2등 $second회',
  ].join(' · ');
  final mapUrl =
      'https://map.kakao.com/link/map/${Uri.encodeComponent(st.name)},${st.lat},${st.lng}';
  final b = StringBuffer()
    ..writeln('🍀 로또 명당 공유')
    ..writeln()
    ..writeln('【${st.name}】${wins.isEmpty ? '' : ' $wins'}');
  if (st.isClosed) b.writeln('⚠️ 현재 폐점한 판매점이에요 (당첨 기록만 참고)');
  if (st.lastFirstRound != null) b.writeln('최근 1등: ${st.lastFirstRound}회');
  b
    ..writeln('📍 ${st.addr}')
    ..writeln('🗺 위치 보기: $mapUrl')
    ..writeln()
    ..writeln('내 주변 1등 명당은 어디일까? 전국 명당 지도·행운 번호는')
    ..writeln('「로또 명당 지도」 앱에서 무료로 👉 $kPlayStoreUrl');
  return b.toString();
}

Future<void> shareStore(BuildContext context, Store st) async {
  final box = context.findRenderObject() as RenderBox?;
  await SharePlus.instance.share(
    ShareParams(
      text: storeShareText(st),
      subject: '로또 명당 ${st.name}',
      sharePositionOrigin:
          box == null ? null : box.localToGlobal(Offset.zero) & box.size,
    ),
  );
}
