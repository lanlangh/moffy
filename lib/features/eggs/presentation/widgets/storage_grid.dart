import 'package:flutter/material.dart';

import '../../../../core/constants/economy.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../core/widgets/nest_panel.dart';
import '../../domain/egg_models.dart';
import '../egg_visuals.dart';
import 'egg_supply_widgets.dart';

/// 保管タイルの固定高さ(px)。中身は固定サイズ（巣リング64＋レアチップ＋pt行＋余白）で
/// 縮まないため、幅で高さが決まる childAspectRatio だと狭い端末で下端が数px溢れる。
/// 幅非依存の mainAxisExtent で「中身が必ず収まる高さ」に固定する（実測 約127px＋余白）。
const double _kStorageTileExtent = 134;

/// 保管枠（無制限）グリッド（SCREEN_FLOWS §3）。
/// 各卵にレアリティ RarityChip 相当の色と成長ptを表示。空なら空状態文言。
/// プレミアムたまごには入手元の目印を付ける（白い卵のあいだもレア度は隠したまま）。
class StorageGrid extends StatelessWidget {
  const StorageGrid({super.key, required this.state, required this.onSelect});

  final EggsState state;
  final ValueChanged<Egg> onSelect;

  @override
  Widget build(BuildContext context) {
    if (state.storage.isEmpty) {
      // 保管庫が空（育成中はある）→ 素っ気なくしない短い誘導。
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(AppSpace.lg),
        decoration: const BoxDecoration(
          color: AppColors.sectionFill,
          borderRadius: AppRadius.lgR,
        ),
        child: Text(
          '保管庫は空っぽです。育成枠がいっぱいのときに届いたたまごは、ここに入ります。',
          style: AppType.caption,
          textAlign: TextAlign.center,
        ),
      );
    }

    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: AppSpace.md,
        crossAxisSpacing: AppSpace.md,
        mainAxisExtent: _kStorageTileExtent,
      ),
      itemCount: state.storage.length,
      itemBuilder: (context, i) {
        final egg = state.storage[i];
        return _StorageEggTile(
          egg: egg,
          params: state.params,
          onTap: () => onSelect(egg),
        );
      },
    );
  }
}

class _StorageEggTile extends StatelessWidget {
  const _StorageEggTile({
    required this.egg,
    required this.params,
    required this.onTap,
  });

  final Egg egg;
  final EconomyParams params;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final rarity = RarityVisuals.ofEgg(egg.rarity);
    final stage = egg.stage(params);
    // 0018 §4-4: S1（しろいたまご）はレア度を隠す（チップは「？」と白）。
    final hidden = stage.hidesRarity;
    return Semantics(
      button: true,
      label: '${hidden ? '謎の卵' : '${egg.rarity.label}の卵'} '
          '${egg.isPremiumEgg ? 'プレミアムたまご ' : ''}'
          '${egg.growthPoints}ポイント',
      child: GestureDetector(
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 目印は巣リングの角に重ねる（タイルの高さは変えない）。
            Stack(
              clipBehavior: Clip.none,
              children: [
                NestRing(
                  diameter: 64,
                  child: EggSubject(
                    rarity: egg.rarity,
                    stage: stage,
                    strong: egg.isStrongGlow(params),
                  ),
                ),
                if (egg.isPremiumEgg)
                  const Positioned(
                    top: -2,
                    left: -2,
                    child: PremiumEggBadge(size: 20),
                  ),
              ],
            ),
            const SizedBox(height: AppSpace.xs),
            // レアリティチップ（色は §2-3 厳密統一）。S1 は「？」。
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.sm,
                vertical: 2,
              ),
              decoration: BoxDecoration(
                color: hidden ? AppColors.surface : rarity.glow,
                borderRadius: AppRadius.pillR,
                border: hidden ? Border.all(color: AppColors.divider) : null,
              ),
              child: Text(
                hidden ? '？' : egg.rarity.label,
                style: AppType.caption.copyWith(color: AppColors.textPrimary),
              ),
            ),
            const SizedBox(height: 2),
            Text('${egg.growthPoints}pt', style: AppType.numLabel),
          ],
        ),
      ),
    );
  }
}
