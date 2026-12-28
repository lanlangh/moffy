import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/error/failure.dart';
import '../../../../core/sync/connectivity_provider.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../core/widgets/common_widgets.dart';
import '../../../eggs/domain/egg_supply_models.dart';
import '../../../eggs/presentation/egg_supply_controller.dart';
import '../../../eggs/presentation/widgets/egg_supply_widgets.dart';

/// たまごスタンプのカード（クエストタブの上 / migration 0020）。
///
/// ◎か○の日にスタンプが1個たまり、そろうとたまごが1個、自動で届く。数えるのも、
/// たまごを渡すのもサーバー（`fn_finalize_day`）。ここは数を表示するだけ。
/// そろっているのに置き場所が無くて届いていないときだけ、［受け取る］を出す。
///
/// 数が読めないあいだ（読み込み中・失敗）は、説明だけを出す（見本の数で埋めない）。
class EggStampCard extends ConsumerStatefulWidget {
  const EggStampCard({super.key});

  @override
  ConsumerState<EggStampCard> createState() => _EggStampCardState();
}

class _EggStampCardState extends ConsumerState<EggStampCard> {
  bool _busy = false;

  Future<void> _claim() async {
    if (_busy) return;
    // 結果は画面の下に出す。待っている間に画面が作り直されても出せるよう、先に取っておく。
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    String message;
    try {
      final result =
          await ref.read(eggSupplyControllerProvider.notifier).claimStampEgg();
      message = result.granted
          ? eggsArrivedMessage(1)
          : result.reason.failureMessage;
    } on Failure catch (f) {
      message = f.message;
    } catch (_) {
      message = 'うまくいきませんでした。もう一度お試しください。';
    }
    messenger.showSnackBar(SnackBar(content: Text(message)));
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final stamps = ref.watch(eggSupplyControllerProvider).valueOrNull?.stamps;
    final isOnline = ref.watch(isOnlineProvider);

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.verified_outlined,
                color: AppColors.primary,
                size: 22,
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Text('たまごスタンプ', style: AppType.bodyStrong),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.md),
          if (stamps != null) ...[
            Row(
              children: [
                StampDots(count: stamps.count, needed: stamps.needed),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Text(
                    stampProgressLabel(stamps),
                    style: AppType.body,
                  ),
                ),
                if (stamps.claimable) ...[
                  const SizedBox(width: AppSpace.sm),
                  SupplyActionButton(
                    label: '受け取る',
                    busy: _busy,
                    onPressed: isOnline ? _claim : null,
                  ),
                ],
              ],
            ),
            const SizedBox(height: AppSpace.md),
          ],
          Text(eggStampExplanation(stamps?.needed), style: AppType.caption),
        ],
      ),
    );
  }
}
