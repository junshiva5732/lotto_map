import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import '../ads/ad_manager.dart';
import '../main.dart';
import '../models/store.dart';
import '../services/memo_service.dart';
import '../services/navigation_apps.dart';
import '../services/share_store.dart';
import '../widgets/banner_ad_widget.dart';
import '../widgets/store_widgets.dart';

/// 판매점 상세: 정보 + 당첨 이력 + 내 메모.
/// [open] 으로 열면 N번째마다 전면 광고가 먼저 나온다.
class StoreDetailScreen extends StatefulWidget {
  final AppServices services;
  final Store store;
  const StoreDetailScreen({
    super.key,
    required this.services,
    required this.store,
  });

  static void open(BuildContext context, AppServices services, Store store) {
    AdManager.instance.onOpenDetailThen(() {
      if (!context.mounted) return;
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => StoreDetailScreen(services: services, store: store),
        ),
      );
    });
  }

  @override
  State<StoreDetailScreen> createState() => _StoreDetailScreenState();
}

class _StoreDetailScreenState extends State<StoreDetailScreen> {
  late final TextEditingController _text;
  late final TextEditingController _spent;
  late final TextEditingController _won;
  Timer? _debounce;
  Timer? _moneyDebounce;

  MemoService get _memos => widget.services.memos;
  Store get store => widget.store;
  StoreMemo get memo =>
      _memos.of(store.id) ??
      StoreMemo(storeId: store.id, updatedAt: DateTime.now());

  @override
  void initState() {
    super.initState();
    _text = TextEditingController(text: memo.text);
    _text.addListener(_onTextChanged);
    _spent = TextEditingController(
      text: memo.spent == 0 ? '' : '${memo.spent}',
    );
    _won = TextEditingController(text: memo.won == 0 ? '' : '${memo.won}');
    _spent.addListener(_onMoneyChanged);
    _won.addListener(_onMoneyChanged);
    _memos.addListener(_onMemos);
  }

  void _onMoneyChanged() {
    _moneyDebounce?.cancel();
    _moneyDebounce = Timer(const Duration(milliseconds: 600), _saveMoney);
  }

  /// 평점·방문일처럼 즉시 저장하는 변경 전에, 입력 중인 텍스트/금액을 먼저 반영한다.
  void _flushPending() {
    _debounce?.cancel();
    _moneyDebounce?.cancel();
    _saveText();
    _saveMoney();
  }

  void _saveMoney() {
    final spent =
        int.tryParse(_spent.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
    final won = int.tryParse(_won.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
    final m = memo;
    if (spent == m.spent && won == m.won) return;
    _memos.save(m.copyWith(spent: spent, won: won));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _moneyDebounce?.cancel();
    _saveText();
    _saveMoney();
    _memos.removeListener(_onMemos);
    _text.dispose();
    _spent.dispose();
    _won.dispose();
    super.dispose();
  }

  void _onMemos() {
    if (mounted) setState(() {});
  }

  void _onTextChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 600), _saveText);
  }

  void _saveText() {
    if (_text.text == memo.text) return;
    _memos.save(memo.copyWith(text: _text.text));
  }

  Future<void> _openMap({bool pick = false}) =>
      openDirections(context, store, forcePicker: pick);

  Future<void> _call() async {
    final tel = store.tel;
    if (tel == null) return;
    await launchUrl(Uri.parse('tel:${tel.replaceAll(RegExp(r'[^0-9+]'), '')}'));
  }

  /// 방문일 지우기 = 방문 기록(날짜·구매/당첨 금액) 삭제. 확인 후 진행.
  Future<void> _clearVisit() async {
    _flushPending();
    final m = memo;
    final hasMoney = m.spent > 0 || m.won > 0;
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: const Text('방문 기록 삭제'),
            content: Text(
              hasMoney
                  ? '방문일과 구매·당첨 금액(${formatWon(m.spent)} / ${formatWon(m.won)})을 지울까요?'
                  : '방문일을 지울까요?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('취소'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('삭제'),
              ),
            ],
          ),
    );
    if (ok != true) return;
    _spent.clear();
    _won.clear();
    await _memos.save(memo.copyWith(clearVisited: true, spent: 0, won: 0));
  }

  Future<void> _pickVisited() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: memo.visitedAt ?? DateTime.now(),
      firstDate: DateTime(2002, 12, 7),
      lastDate: DateTime.now(),
    );
    if (picked != null) {
      _flushPending();
      _memos.save(memo.copyWith(visitedAt: picked));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final m = memo;
    final df = DateFormat('yyyy.MM.dd');
    final wins = store.wins;

    return Scaffold(
      appBar: AppBar(
        title: Text(store.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          Builder(
            builder: (ctx) => IconButton(
              tooltip: '공유하기',
              icon: const Icon(Icons.share_outlined),
              onPressed: () => shareStore(ctx, store),
            ),
          ),
          IconButton(
            tooltip: m.favorite ? '즐겨찾기 해제' : '즐겨찾기',
            icon: Icon(
              m.favorite ? Icons.star : Icons.star_border,
              color: m.favorite ? kGold : null,
            ),
            onPressed: () => _memos.toggleFavorite(store.id),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                // ── 기본 정보
                WinBadges(first: store.firstCount, second: store.secondCount),
                const SizedBox(height: 12),
                _InfoRow(icon: Icons.place_outlined, text: store.addr),
                if (store.tel != null)
                  _InfoRow(icon: Icons.phone_outlined, text: store.tel!),
                if (store.isClosed)
                  _InfoRow(
                    icon: Icons.storefront_outlined,
                    text: '현재 ${store.status} 상태입니다',
                    color: scheme.error,
                  ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        style: _tight,
                        onPressed: _openMap,
                        onLongPress: () => _openMap(pick: true),
                        icon: const Icon(Icons.directions),
                        label: const Text('길찾기'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: _tight,
                        onPressed: store.tel == null ? null : _call,
                        icon: const Icon(Icons.call),
                        label: const Text('전화'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: _tight,
                        onPressed: () {
                          widget.services.state.focusOnMap(
                            LatLng(store.lat, store.lng),
                          );
                          Navigator.of(context).popUntil((r) => r.isFirst);
                        },
                        icon: const Icon(Icons.map_outlined),
                        label: const Text('지도'),
                      ),
                    ),
                  ],
                ),

                // ── 명당 행운 번호 (보상형 광고)
                const SizedBox(height: 16),
                _StoreLuckyCard(services: widget.services, store: store),

                // ── 내 메모
                const SizedBox(height: 24),
                Text('내 메모', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Text('내 평점  '),
                            for (var i = 1; i <= 5; i++)
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 32,
                                  minHeight: 32,
                                ),
                                icon: Icon(
                                  i <= m.rating
                                      ? Icons.star
                                      : Icons.star_border,
                                  color: i <= m.rating ? kGold : scheme.outline,
                                ),
                                onPressed: () {
                                  _flushPending();
                                  _memos.save(
                                    memo.copyWith(
                                      rating: m.rating == i ? 0 : i,
                                    ),
                                  );
                                },
                              ),
                          ],
                        ),
                        Row(
                          children: [
                            const Text('방문일  '),
                            TextButton.icon(
                              onPressed: _pickVisited,
                              icon: const Icon(Icons.event, size: 18),
                              label: Text(
                                m.visitedAt == null
                                    ? '날짜 선택'
                                    : df.format(m.visitedAt!),
                              ),
                            ),
                            if (m.visitedAt == null)
                              FilledButton.tonal(
                                style: _tight,
                                onPressed: () {
                                  _flushPending();
                                  _memos.save(
                                    memo.copyWith(visitedAt: DateTime.now()),
                                  );
                                },
                                child: const Text('오늘 방문'),
                              ),
                            if (m.visitedAt != null)
                              IconButton(
                                tooltip: '방문일 지우기',
                                icon: const Icon(Icons.close, size: 18),
                                onPressed: _clearVisit,
                              ),
                          ],
                        ),
                        // 금액은 방문 기록의 일부: 방문일이 있을 때만 입력
                        if (m.visitedAt != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: _spent,
                                    keyboardType: TextInputType.number,
                                    decoration: const InputDecoration(
                                      labelText: '구매 금액',
                                      suffixText: '원',
                                      hintText: '예) 5000',
                                      isDense: true,
                                      border: OutlineInputBorder(),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TextField(
                                    controller: _won,
                                    keyboardType: TextInputType.number,
                                    decoration: const InputDecoration(
                                      labelText: '당첨 금액',
                                      suffixText: '원',
                                      hintText: '예) 50000',
                                      isDense: true,
                                      border: OutlineInputBorder(),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        TextField(
                          controller: _text,
                          maxLines: null,
                          minLines: 3,
                          textInputAction: TextInputAction.newline,
                          decoration: const InputDecoration(
                            hintText:
                                '예) 주차 가능, 사장님 친절, 토요일 오후 줄 김…\n(자동 저장, 이 기기에만 저장됩니다)',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // ── 당첨 이력
                const SizedBox(height: 24),
                Text(
                  '당첨 이력 (${wins.length}건)',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                for (final w in wins)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      radius: 14,
                      backgroundColor: w.rank == 1 ? kGold : kSilver,
                      child: Text(
                        '${w.rank}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          color: Colors.black87,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    title: Text('${w.round}회  ${w.rank}등'),
                    subtitle: Text(df.format(w.date)),
                    trailing:
                        w.modeLabel.isEmpty
                            ? null
                            : Text(
                              w.modeLabel,
                              style: TextStyle(color: scheme.outline),
                            ),
                  ),
                const SizedBox(height: 8),
                Text(
                  '출처: 동행복권 당첨 판매점 조회 (262회 이후). 상호·주소는 최근 당첨 시점 기준이며 실제와 다를 수 있습니다.',
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: scheme.outline),
                ),
              ],
            ),
          ),
          const BannerAdWidget(),
        ],
      ),
    );
  }
}

/// 이 판매점의 오늘 행운 번호. 광고를 끝까지 보면 받고, 그날은 계속 보인다.
class _StoreLuckyCard extends StatelessWidget {
  final AppServices services;
  final Store store;
  const _StoreLuckyCard({required this.services, required this.store});

  void _watch(BuildContext context) {
    final ok = AdManager.instance.showRewarded(
      onReward: () => services.lucky.drawForStore(store.id),
    );
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('광고를 아직 불러오지 못했어요. 잠시 후 다시 시도해 주세요.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: services.lucky,
      builder: (context, _) {
        final set = services.lucky.storeSet(store.id);
        return Card(
          color: scheme.primaryContainer,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.auto_awesome, color: kGold, size: 20),
                    const SizedBox(width: 6),
                    Text('이 명당의 오늘 행운 번호', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                  ],
                ),
                const SizedBox(height: 10),
                if (set == null)
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () => _watch(context),
                      icon: const Icon(Icons.play_circle_outline),
                      label: const Text('광고 보고 행운 번호 받기'),
                    ),
                  )
                else
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [for (final n in set) LottoBall(n, size: 36)],
                  ),
                const SizedBox(height: 6),
                Text(
                  set == null ? '재미로 보는 무작위 번호예요. 받은 번호는 행운 번호 탭에도 남아요.' : '재미로 보는 무작위 번호예요. 행운 번호 탭에서도 볼 수 있어요.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.outline),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 작은 화면에서 버튼 3개가 한 줄에 들어가도록 좌우 패딩을 줄인다.
final _tight = ButtonStyle(
  padding: WidgetStateProperty.all(const EdgeInsets.symmetric(horizontal: 8)),
);

class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color? color;
  const _InfoRow({required this.icon, required this.text, this.color});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            icon,
            size: 18,
            color: color ?? Theme.of(context).colorScheme.outline,
          ),
          const SizedBox(width: 8),
          Expanded(child: SelectableText(text, style: TextStyle(color: color))),
        ],
      ),
    );
  }
}
