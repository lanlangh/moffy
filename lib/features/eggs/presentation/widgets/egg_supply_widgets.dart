import 'package:flutter/material.dart';

import '../../../../core/theme/tokens.dart';

/// メインの卵（ホームに出ている卵）の小さな目印。巣リングの右上に重ねる。
class MainEggBadge extends StatelessWidget {
  const MainEggBadge({super.key, this.size = 22});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: AppColors.primary,
        border: Border.all(color: AppColors.bg, width: 2),
      ),
      child: Icon(
        Icons.home_rounded,
        size: size * 0.6,
        color: AppColors.onPrimary,
      ),
    );
  }
}

/// プレミアムたまごの小さな目印。巣リングの左上に重ねる。
///
/// 目印は「どこから来た卵か」だけを示す。白い卵（S1）のあいだもレア度は隠したままにする。
class PremiumEggBadge extends StatelessWidget {
  const PremiumEggBadge({super.key, this.size = 22});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: AppColors.surface,
        border: Border.all(color: AppColors.primaryDeep, width: 1.5),
      ),
      child: Icon(
        Icons.workspace_premium_rounded,
        size: size * 0.66,
        color: AppColors.primaryDeep,
      ),
    );
  }
}

/// 「プレミアムたまご」の札（卵の詳細シートで名前の下に出す）。
class PremiumEggChip extends StatelessWidget {
  const PremiumEggChip({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.md,
        vertical: AppSpace.xs,
      ),
      decoration: const BoxDecoration(
        color: AppColors.primarySoft,
        borderRadius: AppRadius.pillR,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.workspace_premium_rounded,
            size: 16,
            color: AppColors.primaryDeep,
          ),
          const SizedBox(width: AppSpace.xs),
          Text(
            'プレミアムたまご',
            style: AppType.caption.copyWith(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

/// 丸で描くスタンプの上限。必要な数はサーバーの設定で変わるので、これより多いときは
/// 数字（「2 / 7」）で出す（幅の狭い行でも横にはみ出さないように）。
const int _kMaxStampDots = 5;

/// 減らせた日スタンプの丸（●●○）。たまった分を塗る。
class StampDots extends StatelessWidget {
  const StampDots({
    super.key,
    required this.count,
    required this.needed,
    this.size = 20,
  });

  /// たまっている数。
  final int count;

  /// たまご1個に必要な数。
  final int needed;
  final double size;

  @override
  Widget build(BuildContext context) {
    final total = needed < 1 ? 1 : needed;
    final filled = count < 0 ? 0 : (count > total ? total : count);
    final label = 'スタンプ $total個のうち $filled個';
    if (total > _kMaxStampDots) {
      return Semantics(
        label: label,
        excludeSemantics: true,
        child: Text('$filled / $total', style: AppType.numLabel),
      );
    }
    return Semantics(
      label: label,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < total; i++)
            Padding(
              padding: const EdgeInsets.only(right: AppSpace.xs),
              child: Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i < filled ? AppColors.success : Colors.transparent,
                  border: Border.all(
                    color:
                        i < filled ? AppColors.success : AppColors.textDisabled,
                    width: 2,
                  ),
                ),
                child: i < filled
                    ? Icon(
                        Icons.check_rounded,
                        size: size * 0.7,
                        color: AppColors.surface,
                      )
                    : null,
              ),
            ),
        ],
      ),
    );
  }
}

/// 行の右に置く小さなボタン（受け取る・交換する）。
///
/// アプリのテーマは ElevatedButton の最小幅を「横いっぱい」にしている。横並び（Row）の中に
/// そのまま置くと幅が決まらないので、ここで最小サイズを決め直す。
class SupplyActionButton extends StatelessWidget {
  const SupplyActionButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.busy = false,
  });

  final String label;

  /// null で押せない（通信中・オフライン・条件を満たしていない）。
  final VoidCallback? onPressed;

  /// 通信中（ラベルの代わりに進行中の印を出し、押せなくする）。
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return ElevatedButton(
      onPressed: busy ? null : onPressed,
      style: ElevatedButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.lg,
          vertical: AppSpace.sm,
        ),
      ),
      child: busy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: AppColors.onPrimary,
              ),
            )
          : Text(label),
    );
  }
}
