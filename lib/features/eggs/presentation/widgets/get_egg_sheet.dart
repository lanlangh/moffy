import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/economy.dart';
import '../../../../core/error/failure.dart';
import '../../../../core/iap/iap_providers.dart';
import '../../../../core/observability/analytics_events.dart';
import '../../../../core/observability/observability_providers.dart';
import '../../../../core/sync/connectivity_provider.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../core/widgets/common_widgets.dart';
import '../../../../core/widgets/nest_panel.dart';
import '../../domain/egg_models.dart';
import '../../domain/egg_supply_models.dart';
import '../egg_supply_controller.dart';
import '../egg_visuals.dart';
import '../eggs_controller.dart';
import 'egg_supply_widgets.dart';

/// 「たまごを手に入れる」シート（docs/design/EGG_ECONOMY_DESIGN.md / 1.4.0）。
///
/// 並べるのは**いま使える行だけ**（使えない行を「準備中」として出さない）:
///   1. 保管庫から入れる（保管庫に卵があり、育成枠が空いているときだけ）
///   2. 減らせた日スタンプ（◎か○の日に1個。そろうとたまごが自動で届く）
///   3. プレミアムたまご便（加入中 / 未加入 / 加入を確認中で出し方が変わる）
///   4. ジェムで交換
///   5. 提供割合を見る
///
/// 受け取り・交換はサーバーの RPC が確定する（[EggSupplyController]）。結果はシートの上に
/// 出す（下の画面のスナックバーはシートに隠れて見えないため）。
class GetEggSheet extends ConsumerStatefulWidget {
  const GetEggSheet({
    super.key,
    required this.onOpenPaywall,
    required this.onOpenOdds,
  });

  /// 課金画面を開く（未加入の行）。シートを閉じてから開くのは呼び出し側。
  final VoidCallback onOpenPaywall;

  /// 提供割合のページを開く。
  final VoidCallback onOpenOdds;

  @override
  ConsumerState<GetEggSheet> createState() => _GetEggSheetState();
}

class _GetEggSheetState extends ConsumerState<GetEggSheet> {
  /// 通信中の行（[EggSupplyRow] の値）。null = 何もしていない。
  String? _busyRow;

  /// 直前の操作の結果。
  EggNotice? _notice;

  void _track(String row) {
    ref.read(analyticsProvider).capture(
      AnalyticsEvents.eggSupplyRowTapped,
      properties: {AnalyticsProps.row: row},
    );
  }

  /// 受け取り・交換を1つ実行する。通信中はほかのボタンを止め、結果をシートの上に出す。
  Future<void> _run(String row, Future<EggNotice> Function() action) async {
    if (_busyRow != null) return;
    setState(() {
      _busyRow = row;
      _notice = null;
    });
    final notice = await _guard(action);
    if (!mounted) return;
    setState(() {
      _busyRow = null;
      _notice = notice;
    });
  }

  Future<EggNotice> _guard(Future<EggNotice> Function() action) async {
    try {
      return await action();
    } on Failure catch (f) {
      return (message: f.message, isSuccess: false);
    } catch (_) {
      return (message: 'うまくいきませんでした。もう一度お試しください。', isSuccess: false);
    }
  }

  Future<EggNotice> _claimStamp() async {
    final result =
        await ref.read(eggSupplyControllerProvider.notifier).claimStampEgg();
    if (result.granted) return (message: eggsArrivedMessage(1), isSuccess: true);
    return (message: result.reason.failureMessage, isSuccess: false);
  }

  Future<EggNotice> _claimPremium() async {
    final result = await ref
        .read(eggSupplyControllerProvider.notifier)
        .claimPremiumEggs(source: PremiumEggClaimSource.eggSheet);
    return premiumEggClaimNotice(result);
  }

  Future<EggNotice> _buyWithGems() async {
    final result =
        await ref.read(eggSupplyControllerProvider.notifier).buyPremiumEgg();
    if (result.granted) {
      return (message: gemEggPurchaseSuccessMessage(result), isSuccess: true);
    }
    return (message: result.reason.failureMessage, isSuccess: false);
  }

  Future<EggNotice> _setFromStorage(Egg egg) async {
    // 入れる枠はコントローラが「いま空いている枠」に決め直す（引数は目安）。
    await ref.read(eggsControllerProvider.notifier).moveToIncubator(egg.id, 1);
    return (message: '育成枠にセットしました', isSuccess: true);
  }

  /// ジェムは減ると戻せないので、交換の前に確かめる。
  Future<void> _confirmExchange(GemEggStatus gems) async {
    if (_busyRow != null) return;
    _track(EggSupplyRow.gem);
    final ok = await showDialog<bool>(
      context: context,
      useRootNavigator: true,
      builder: (dialogContext) => AlertDialog(
        title: const Text('ジェムで交換'),
        content: Text('ジェム${gems.eggCost}個を、プレミアムたまご1個と交換します。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('やめる'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('交換する'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run(EggSupplyRow.gem, _buyWithGems);
  }

  @override
  Widget build(BuildContext context) {
    final eggs = ref.watch(eggsControllerProvider).valueOrNull;
    final supplyAsync = ref.watch(eggSupplyControllerProvider);
    final supply = supplyAsync.valueOrNull;
    final clientPremium = ref.watch(isPremiumProvider);
    final isOnline = ref.watch(isOnlineProvider);

    final storage = eggs?.storage ?? const <Egg>[];
    // 置き場所（空いている育成枠も、保管庫の空きも）が無いと、受け取りも交換もできない。
    // 保管庫の数は卵の一覧から数える（枠を動かすたびに読み直されるほう）。上限はサーバーの返事。
    final noRoom = eggs != null &&
        supply != null &&
        !eggs.hasEmptySlot &&
        supply.storageLimit > 0 &&
        storage.length >= supply.storageLimit;
    final busy = _busyRow != null;
    final canAct = isOnline && !busy && !noRoom;
    final notice = _notice;

    return Container(
      decoration: const BoxDecoration(
        color: AppColors.bg,
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.lg)),
      ),
      // 閉じるボタンはスクロールの外に置き、中身を動かしても右上に残す。
      child: Stack(
        children: [
          SingleChildScrollView(
            // 下端はホームバーの分だけ余白を足す（シートは画面全体に重ねて出すため）。
            padding: EdgeInsets.fromLTRB(
              AppSpace.lg,
              AppSpace.xl,
              AppSpace.lg,
              AppSpace.xl + MediaQuery.paddingOf(context).bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Center(child: _SheetGrip()),
                const SizedBox(height: AppSpace.lg),
                Text(
                  'たまごを手に入れる',
                  style: AppType.title,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpace.lg),

                if (notice != null) ...[
                  _NoticeBox(notice: notice),
                  const SizedBox(height: AppSpace.md),
                ],
                if (!isOnline) ...[
                  Text(
                    'オフラインです。受け取りと交換は、接続するとできます。',
                    style: AppType.caption.copyWith(color: AppColors.offline),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: AppSpace.md),
                ],
                if (noRoom) ...[
                  const _NoticeBox(
                    notice: (message: kEggStorageFullMessage, isSuccess: false),
                  ),
                  const SizedBox(height: AppSpace.md),
                ],

                // ① 保管庫から入れる（保管庫に卵があり、育成枠が空いているときだけ）。
                if (eggs != null && storage.isNotEmpty && eggs.hasEmptySlot) ...[
                  _SupplyRowCard(
                    icon: Icons.inventory_2_outlined,
                    title: '保管庫から入れる',
                    body: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '入れたいたまごを選ぶと、空いている育成枠に入ります。',
                          style: AppType.caption,
                        ),
                        const SizedBox(height: AppSpace.md),
                        _StoragePicker(
                          eggs: storage,
                          params: eggs.params,
                          onPick: (isOnline && !busy)
                              ? (egg) {
                                  _track(EggSupplyRow.storage);
                                  _run(
                                    EggSupplyRow.storage,
                                    () => _setFromStorage(egg),
                                  );
                                }
                              : null,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpace.md),
                ],

                if (supply == null)
                  _SupplyUnavailable(
                    isLoading: supplyAsync.isLoading,
                    onRetry: () => ref
                        .read(eggSupplyControllerProvider.notifier)
                        .refresh(),
                  )
                else ...[
                  // ② 減らせた日スタンプ。
                  _SupplyRowCard(
                    icon: Icons.verified_outlined,
                    title: '減らせた日スタンプ',
                    body: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        StampDots(
                          count: supply.stamps.count,
                          needed: supply.stamps.needed,
                        ),
                        const SizedBox(height: AppSpace.xs),
                        Text(
                          stampProgressLabel(supply.stamps),
                          style: AppType.caption,
                        ),
                      ],
                    ),
                    trailing: supply.stamps.claimable
                        ? SupplyActionButton(
                            label: '受け取る',
                            busy: _busyRow == EggSupplyRow.stamp,
                            onPressed: canAct
                                ? () {
                                    _track(EggSupplyRow.stamp);
                                    _run(EggSupplyRow.stamp, _claimStamp);
                                  }
                                : null,
                          )
                        : null,
                  ),
                  const SizedBox(height: AppSpace.md),

                  // ③ プレミアムたまご便。
                  _premiumRow(
                    supply.premium,
                    clientPremium: clientPremium,
                    canAct: canAct,
                    canRetry: isOnline && !busy,
                  ),
                  const SizedBox(height: AppSpace.md),

                  // ④ ジェムで交換。
                  _SupplyRowCard(
                    icon: Icons.diamond_outlined,
                    title: 'ジェムで交換',
                    body: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 数字だけ Baloo 2（DESIGN_SYSTEM §3）。読み上げと検索は1つの文になる。
                        Text.rich(
                          TextSpan(
                            style: AppType.caption,
                            children: [
                              const TextSpan(text: '所持 '),
                              TextSpan(
                                text: '${supply.gems.balance}',
                                style: AppType.numLabel,
                              ),
                              const TextSpan(text: ' / 必要 '),
                              TextSpan(
                                text: '${supply.gems.eggCost}',
                                style: AppType.numLabel,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: AppSpace.xs),
                        Text(
                          supply.gems.canAfford
                              ? 'プレミアムたまご1個と交換できます。'
                              : '週クエストでジェムがもらえます',
                          style: AppType.caption,
                        ),
                      ],
                    ),
                    trailing: SupplyActionButton(
                      label: '交換する',
                      busy: _busyRow == EggSupplyRow.gem,
                      onPressed: (canAct && supply.gems.canAfford)
                          ? () => _confirmExchange(supply.gems)
                          : null,
                    ),
                  ),
                  const SizedBox(height: AppSpace.md),
                ],

                // ⑤ 提供割合。
                Center(
                  child: TextButton(
                    onPressed: () {
                      _track(EggSupplyRow.odds);
                      widget.onOpenOdds();
                    },
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.primaryDeep,
                    ),
                    child: const Text('提供割合を見る'),
                  ),
                ),
              ],
            ),
          ),
          const Positioned(
            top: AppSpace.sm,
            right: AppSpace.sm,
            child: SheetCloseButton(),
          ),
        ],
      ),
    );
  }

  Widget _premiumRow(
    PremiumEggStatus premium, {
    required bool clientPremium,
    required bool canAct,
    required bool canRetry,
  }) {
    const icon = Icons.workspace_premium_outlined;
    const title = 'プレミアムたまご便';
    final kind = premiumRowKindOf(
      premium: premium,
      clientPremium: clientPremium,
    );
    final interval = premiumEggIntervalLabel(premium.intervalHours);
    switch (kind) {
      case PremiumRowKind.claimable:
        return _SupplyRowCard(
          icon: icon,
          title: title,
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${premium.pending}個届いています', style: AppType.caption),
              if (premium.firstPending)
                Text('はじめての1個は少し育った状態で届きます', style: AppType.caption),
              if (premium.isFull)
                Text(
                  'ためておけるのは${premium.maxPending}個までです。受け取ると、また届きはじめます。',
                  style: AppType.caption,
                ),
            ],
          ),
          trailing: SupplyActionButton(
            label: '受け取る',
            busy: _busyRow == EggSupplyRow.premiumClaim,
            onPressed: canAct
                ? () {
                    _track(EggSupplyRow.premiumClaim);
                    _run(EggSupplyRow.premiumClaim, _claimPremium);
                  }
                : null,
          ),
        );
      case PremiumRowKind.waiting:
        final nextAt = premium.nextAt;
        return _SupplyRowCard(
          icon: icon,
          title: title,
          body: Text(
            nextAt == null
                ? 'まもなく届きます'
                : premiumEggNextLabel(nextAt, DateTime.now()),
            style: AppType.caption,
          ),
        );
      case PremiumRowKind.confirming:
        return _SupplyRowCard(
          icon: icon,
          title: title,
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('加入を確認中です。少し時間をおいてお試しください', style: AppType.caption),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: canRetry
                      ? () => ref
                          .read(eggSupplyControllerProvider.notifier)
                          .refresh()
                      : null,
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.primaryDeep,
                    padding: EdgeInsets.zero,
                  ),
                  child: const Text('もう一度確かめる'),
                ),
              ),
            ],
          ),
        );
      case PremiumRowKind.upsell:
        return _SupplyRowCard(
          icon: icon,
          title: title,
          body: Text('プレミアムなら$intervalに1個届きます', style: AppType.caption),
          trailing: const Icon(
            Icons.chevron_right_rounded,
            color: AppColors.textSecondary,
          ),
          onTap: () {
            _track(EggSupplyRow.premiumUpsell);
            widget.onOpenPaywall();
          },
        );
    }
  }
}

/// シートの1行（カード）。左にアイコン、中央に題名と中身、右にボタンや矢印。
class _SupplyRowCard extends StatelessWidget {
  const _SupplyRowCard({
    required this.icon,
    required this.title,
    required this.body,
    this.trailing,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final Widget body;
  final Widget? trailing;

  /// 行ぜんたいを押せるようにする（課金画面への案内など）。null なら押せない。
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final trailingWidget = trailing;
    final card = Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpace.lg),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: AppRadius.lgR,
        boxShadow: AppElevation.card,
      ),
      child: Row(
        children: [
          Icon(icon, color: AppColors.primary, size: 24),
          const SizedBox(width: AppSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title, style: AppType.bodyStrong),
                const SizedBox(height: AppSpace.xs),
                body,
              ],
            ),
          ),
          if (trailingWidget != null) ...[
            const SizedBox(width: AppSpace.sm),
            trailingWidget,
          ],
        ],
      ),
    );
    final tap = onTap;
    if (tap == null) return card;
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: tap,
        child: card,
      ),
    );
  }
}

/// 保管庫のたまごを横に並べて選ぶ（押すと空いている育成枠に入る）。
class _StoragePicker extends StatelessWidget {
  const _StoragePicker({
    required this.eggs,
    required this.params,
    required this.onPick,
  });

  final List<Egg> eggs;
  final EconomyParams params;

  /// null で押せない（通信中・オフライン）。
  final ValueChanged<Egg>? onPick;

  @override
  Widget build(BuildContext context) {
    final pick = onPick;
    return SizedBox(
      height: 100,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: eggs.length,
        separatorBuilder: (context, index) =>
            const SizedBox(width: AppSpace.md),
        itemBuilder: (context, index) {
          final egg = eggs[index];
          final stage = egg.stage(params);
          final name = stage.hidesRarity ? '謎の卵' : '${egg.rarity.label}の卵';
          return Semantics(
            button: true,
            label: '$nameを育成枠に入れる',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: pick == null ? null : () => pick(egg),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      NestRing(
                        diameter: 56,
                        child: EggSubject(
                          rarity: egg.rarity,
                          stage: stage,
                          strong: egg.isStrongGlow(params),
                        ),
                      ),
                      if (egg.isPremiumEgg)
                        const Positioned(
                          top: -4,
                          left: -4,
                          child: PremiumEggBadge(size: 20),
                        ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text('${egg.growthPoints}pt', style: AppType.numLabel),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// スタンプ・たまご便・ジェムの状況が読めていないときの表示（読み込み中 / 失敗）。
class _SupplyUnavailable extends StatelessWidget {
  const _SupplyUnavailable({required this.isLoading, required this.onRetry});

  final bool isLoading;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpace.lg),
      child: isLoading
          ? const Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          : Column(
              children: [
                Text(
                  'たまごの状況を読み込めませんでした。通信環境を確認してください。',
                  style: AppType.caption,
                  textAlign: TextAlign.center,
                ),
                TextButton(
                  onPressed: onRetry,
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.primaryDeep,
                  ),
                  child: const Text('もう一度読み込む'),
                ),
              ],
            ),
    );
  }
}

/// 操作の結果・注意をシートの上に出す箱。
class _NoticeBox extends StatelessWidget {
  const _NoticeBox({required this.notice});

  final EggNotice notice;

  @override
  Widget build(BuildContext context) {
    final ok = notice.isSuccess;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: ok ? AppColors.successSoft : AppColors.primarySoft,
        borderRadius: AppRadius.smR,
      ),
      child: Row(
        children: [
          Icon(
            ok ? Icons.check_circle_rounded : Icons.info_outline_rounded,
            size: 20,
            color: ok ? AppColors.successDeep : AppColors.primaryDeep,
          ),
          const SizedBox(width: AppSpace.sm),
          Expanded(
            child: Text(
              notice.message,
              style: AppType.caption.copyWith(color: AppColors.textPrimary),
            ),
          ),
        ],
      ),
    );
  }
}

/// ボトムシート上端のつまみ。
class _SheetGrip extends StatelessWidget {
  const _SheetGrip();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 4,
      decoration: const BoxDecoration(
        color: AppColors.divider,
        borderRadius: AppRadius.pillR,
      ),
    );
  }
}
