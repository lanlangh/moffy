import 'package:flutter/material.dart';

import '../../../../core/constants/economy.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../core/widgets/nest_panel.dart';
import '../../domain/egg_models.dart';
import '../egg_visuals.dart';
import 'egg_supply_widgets.dart';

/// 育成枠3スロット（横並び / SCREEN_FLOWS §3）。
///
/// 育成枠に入っている卵は**どれも毎日育つ**（migration 0020）。だから札は3枠とも「育成中」。
/// メインの卵（ホームに出ている卵）だけ、縁を orange にして家の目印を付ける。
/// プレミアムたまごには、入手元の目印を付ける。空きは「空の巣」で、押すと
/// 「たまごを手に入れる」を開く。
class IncubatorSlots extends StatelessWidget {
  const IncubatorSlots({
    super.key,
    required this.state,
    required this.onSelectSlot,
    this.onTapEmptySlot,
  });

  final EggsState state;

  /// 卵入りスロットのタップ（詳細を開く）。
  final ValueChanged<Egg> onSelectSlot;

  /// 空きスロットのタップ（「たまごを手に入れる」を開く）。null なら押しても何も起きない。
  final VoidCallback? onTapEmptySlot;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var i = 0; i < state.slotCount; i++) ...[
          Expanded(
            child: _Slot(
              egg: state.incubatorSlots[i],
              params: state.params,
              onTap: () {
                final egg = state.incubatorSlots[i];
                if (egg != null) {
                  onSelectSlot(egg);
                } else {
                  onTapEmptySlot?.call();
                }
              },
            ),
          ),
          if (i < state.slotCount - 1) const SizedBox(width: AppSpace.md),
        ],
      ],
    );
  }
}

class _Slot extends StatelessWidget {
  const _Slot({required this.egg, required this.params, required this.onTap});

  final Egg? egg;
  final EconomyParams params;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final e = egg;
    if (e == null) {
      // 空きスロット（押すと「たまごを手に入れる」が開く）。
      return Semantics(
        button: true,
        label: '空きの育成枠・たまごを手に入れる',
        excludeSemantics: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Column(
            children: [
              // 空きは「暗く沈める(dimmed=グレー)」のをやめ、温かい砂色の巣リング＋薄い + に
              // ＝「ここに卵を入れられる」誘導（グレーの四角に見える問題の修正 / ユーザーFB）。
              const NestRing(
                diameter: 72,
                child: Icon(Icons.add_rounded, color: AppColors.textDisabled),
              ),
              const SizedBox(height: AppSpace.xs),
              Text('空き', style: AppType.caption),
            ],
          ),
        ),
      );
    }

    final rarity = RarityVisuals.ofEgg(e.rarity);
    final isMain = e.isActive;
    final isPremium = e.isPremiumEgg;
    final stage = e.stage(params);
    // 0018 §4-4: S1（しろいたまご）はレア度を隠す。読み上げも「なぞのたまご」、
    // 発光もレア度の色ではなく暖色にする（色で正体が割れないように）。
    final name = stage.hidesRarity ? '謎の卵' : '${e.rarity.label}の卵';
    final marks = [
      if (isPremium) 'プレミアムたまご',
      '育成中',
      if (isMain) 'ホームに表示中',
    ].join('・');
    return Semantics(
      button: true,
      label: '$name・$marks',
      child: GestureDetector(
        onTap: onTap,
        child: Column(
          children: [
            // 目印は巣リングの角に重ねる（リングの大きさ・位置は変えない）。
            Stack(
              clipBehavior: Clip.none,
              children: [
                // メインの卵は NestRing 自身の縁を orange 化して同心強調（外側に別円を
                // 重ねると地面影ぶん中心がズレるため）。
                NestRing(
                  diameter: 72,
                  glow: isMain
                      ? (stage.hidesRarity
                          ? AppColors.primarySoft
                          : rarity.glow)
                      : null,
                  borderColor: isMain ? AppColors.primary : null,
                  child: EggSubject(
                    rarity: e.rarity,
                    stage: stage,
                    strong: e.isStrongGlow(params),
                  ),
                ),
                if (isPremium)
                  const Positioned(
                    top: -2,
                    left: -2,
                    child: PremiumEggBadge(),
                  ),
                if (isMain)
                  const Positioned(
                    top: -2,
                    right: -2,
                    child: MainEggBadge(),
                  ),
              ],
            ),
            const SizedBox(height: AppSpace.xs),
            Text('育成中', style: AppType.caption),
          ],
        ),
      ),
    );
  }
}
