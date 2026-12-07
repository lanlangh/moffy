import 'package:flutter/material.dart';

import '../../../../core/constants/economy.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../core/widgets/common_widgets.dart';
import '../../../../core/widgets/nest_panel.dart';
import '../../domain/egg_models.dart';
import '../egg_visuals.dart';
import 'egg_supply_widgets.dart';

/// 卵詳細シート（SCREEN_FLOWS §3）。
/// 成長進捗（0018: 0/100/200/300/500pt の5段階）+ ホームに出す卵の切替 + 枠入替 + 孵化CTA。
/// S1（しろいたまご）はレア度を隠す（「なぞのたまご」 / §4-4）。
///
/// 0020: 育成枠の卵はどれも毎日育つ。切り替えるのは「ホームに表示する卵」（メインの卵）だけ。
/// プレミアムたまごには札を出す（入手元の表示。白い卵のあいだもレア度は隠したまま）。
class EggDetailSheet extends StatelessWidget {
  const EggDetailSheet({
    super.key,
    required this.egg,
    required this.state,
    required this.onSetActive,
    required this.onMoveToStorage,
    required this.onMoveToIncubator,
    required this.onHatch,
  });

  final Egg egg;
  final EggsState state;
  final VoidCallback onSetActive;
  final VoidCallback onMoveToStorage;
  final ValueChanged<int> onMoveToIncubator;
  final VoidCallback onHatch;

  @override
  Widget build(BuildContext context) {
    final params = state.params;
    final stage = egg.stage(params);
    final inIncubator = egg.location == EggLocation.incubating;
    final canHatch = egg.canHatch(params);

    // 空いている育成枠（保管→育成の入替先）。
    final emptySlot = state.firstEmptySlotIndex;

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
              AppSpace.xl,
              AppSpace.xl,
              AppSpace.xl,
              AppSpace.xl + MediaQuery.paddingOf(context).bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // つまみ
                const _SheetGrip(),
                const SizedBox(height: AppSpace.lg),
                NestPanel(
                  diameter: 160,
                  // S4 以降は暖色の光（レア度の色は使わない / 0018 §4-1）。
                  glow: egg.isNearHatch(params) || canHatch
                      ? AppColors.eggLight
                      : null,
                  subject: EggSubject(
                    rarity: egg.rarity,
                    stage: stage,
                    strong: egg.isStrongGlow(params),
                  ),
                  caption: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        stage.hidesRarity ? '謎の卵' : '${egg.rarity.label}の卵',
                        style: AppType.title,
                      ),
                      if (egg.isPremiumEgg) ...[
                        const SizedBox(height: AppSpace.xs),
                        const PremiumEggChip(),
                      ],
                    ],
                  ),
                  footer: Column(
                    children: [
                      GrowthProgressBar(value: egg.stageProgress(params)),
                      const SizedBox(height: AppSpace.sm),
                      Text(
                        canHatch
                            ? '孵化できます'
                            : '次の変化まで あと '
                                '${egg.remainingToNextStage(params)}pt',
                        style: AppType.numLabel,
                      ),
                      const SizedBox(height: AppSpace.xs),
                      Text(
                        '${egg.growthPoints} / ${params.eggThresholds.hatch}pt',
                        style: AppType.caption,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpace.md),
                // この卵がいま育っているか（育成枠なら毎日育つ / 保管庫では育たない）。
                Text(
                  _growthNote(inIncubator: inIncubator, isMain: egg.isActive),
                  style: AppType.caption,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpace.xl),

                // 段階ラダー（0/100/200/300/500）。
                _StageLadder(egg: egg, params: params),
                const SizedBox(height: AppSpace.xl),

                // アクション群。
                if (canHatch)
                  SizedBox(
                    width: double.infinity,
                    child: PrimaryButton(
                      label: '孵化させる',
                      icon: Icons.auto_awesome_rounded,
                      // オフライン: 孵化確定不可（グレーアウト / S8）。
                      onPressed: state.isOffline ? null : onHatch,
                    ),
                  )
                else if (inIncubator && !egg.isActive)
                  SizedBox(
                    width: double.infinity,
                    child: PrimaryButton(
                      label: 'ホームに表示する',
                      icon: Icons.home_rounded,
                      onPressed: onSetActive,
                    ),
                  ),

                if (state.isOffline && canHatch) ...[
                  const SizedBox(height: AppSpace.sm),
                  Text(
                    '孵化準備完了・接続したら確定します',
                    style: AppType.caption.copyWith(color: AppColors.offline),
                    textAlign: TextAlign.center,
                  ),
                ],

                const SizedBox(height: AppSpace.sm),

                // 枠移動（育成中→保管 / 保管→育成）。
                if (inIncubator)
                  _SecondaryAction(
                    label: '保管庫に戻す',
                    onTap: onMoveToStorage,
                  )
                else if (emptySlot != null)
                  _SecondaryAction(
                    label: '育成枠にセット（枠$emptySlot）',
                    onTap: () => onMoveToIncubator(emptySlot),
                  )
                else
                  Text(
                    '育成枠が満杯です。どれかを保管庫に戻すとセットできます。',
                    style: AppType.caption,
                    textAlign: TextAlign.center,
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
}

/// 卵がいま育っているかのひとこと。
String _growthNote({required bool inIncubator, required bool isMain}) {
  if (!inIncubator) return '保管庫のたまごは育ちません。育成枠に入れると毎日育ちます。';
  if (isMain) return 'ホームに表示しているたまごです。育成枠のたまごは、どれも毎日育ちます。';
  return '育成枠のたまごは、どれも毎日育ちます。';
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

/// 成長段階ラダー: 5段階（0018 / egg_thresholds.stages）の到達を可視化（§4-5）。
class _StageLadder extends StatelessWidget {
  const _StageLadder({required this.egg, required this.params});
  final Egg egg;
  final EconomyParams params;

  @override
  Widget build(BuildContext context) {
    final t = params.eggThresholds;
    // 区切りは SSOT（stages）。段階名は EggGrowthStage の並びに合わせる（先頭=白、末尾=孵化）。
    final steps = <(String, int)>[
      for (var i = 0; i < t.stages.length; i++)
        (
          EggGrowthStage.fromThresholds(t.stages[i], t).label,
          t.stages[i],
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('成長のしるし', style: AppType.bodyStrong),
        const SizedBox(height: AppSpace.md),
        for (final s in steps)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpace.sm),
            child: Row(
              children: [
                Icon(
                  egg.growthPoints >= s.$2
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 20,
                  color: egg.growthPoints >= s.$2
                      ? AppColors.success
                      : AppColors.textDisabled,
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(child: Text(s.$1, style: AppType.body)),
                Text('${s.$2}pt', style: AppType.numLabel),
              ],
            ),
          ),
      ],
    );
  }
}

class _SecondaryAction extends StatelessWidget {
  const _SecondaryAction({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.primary,
          side: const BorderSide(color: AppColors.primary),
          minimumSize: const Size.fromHeight(52),
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.pillR),
        ),
        child: Text(label),
      ),
    );
  }
}
