import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/egg_supply.dart';
import '../../../core/observability/analytics_events.dart';
import '../../../core/observability/observability_providers.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/common_widgets.dart';
import '../../../core/widgets/state_views.dart';
import '../data/egg_odds_repository.dart';
import '../domain/egg_odds_models.dart';

/// 提供割合のページを開いた場所（計測の `source` の値）。
abstract final class EggOddsSource {
  /// 課金画面。
  static const String paywall = 'paywall';

  /// 「たまごを手に入れる」シート。
  static const String eggSheet = 'egg_sheet';
}

/// 提供割合のページ（たまごのレア度の割合・Mofi の割合・色違い）。
///
/// 表示する数字は**サーバーの表**（`drop_tables` と `app_config`）から読む。読めないときは
/// エラーと再試行を出す（アプリ内の定数で黙って代用しない / [EggOddsRepository]）。
/// 「1個あたりの Mofi の割合」は、読んだ2つの表から計算する（[EggOdds.perEgg]）。
class EggOddsScreen extends ConsumerStatefulWidget {
  const EggOddsScreen({super.key, this.source});

  /// どこから開いたか（[EggOddsSource]）。null = 不明。
  final String? source;

  static const String routeName = 'eggOdds';
  static const String routePath = '/egg-odds';

  /// 開いた場所つきの遷移パス（`/egg-odds?source=paywall` など）。
  static String pathWithSource(String source) => '$routePath?source=$source';

  @override
  ConsumerState<EggOddsScreen> createState() => _EggOddsScreenState();
}

class _EggOddsScreenState extends ConsumerState<EggOddsScreen> {
  @override
  void initState() {
    super.initState();
    final source = widget.source;
    ref.read(analyticsProvider).capture(
          AnalyticsEvents.eggOddsViewed,
          properties: source == null ? null : {AnalyticsProps.source: source},
        );
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(eggOddsProvider);
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(title: const Text('提供割合')),
      body: SafeArea(
        top: false,
        child: async.when(
          loading: () =>
              const Center(child: NestSkeleton(label: '提供割合を読み込んでいます')),
          error: (e, _) => ErrorView(
            message: '提供割合を読み込めませんでした。通信環境を確認してもう一度お試しください。',
            onRetry: () => ref.invalidate(eggOddsProvider),
          ),
          data: (table) => _OddsBody(table: table),
        ),
      ),
    );
  }
}

class _OddsBody extends StatelessWidget {
  const _OddsBody({required this.table});

  final EggOddsTable table;

  @override
  Widget build(BuildContext context) {
    // ふつうのたまごから SSR が出ない設定（倍率 0）のときは、倍率の一文を出さない。
    final ssrRatio = table.premiumSsrRatio;
    final ratioNote = ssrRatio > 0
        ? 'プレミアムたまごから SSR が生まれる割合は、'
            'ふつうのたまごの約${EggOdds.ratioLabel(ssrRatio)}倍です。'
        : null;
    final shiny = EggOdds.percentLabel(table.shinyRate);
    final tables = table.dropTables.values;
    return ListView(
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        Text(
          'たまごから生まれる Mofi の割合です。抽選はすべてサーバーで行っています。',
          style: AppType.caption,
        ),
        const SizedBox(height: AppSpace.lg),

        // ① 利用者がいちばん知りたい数字（たまご1個から何が出るか）を先に置く。
        _OddsSection(
          title: 'たまご1個あたりの Mofi の割合',
          note: 'たまごのレア度の割合と、レア度ごとの Mofi の割合から計算した値です。',
          rows: [
            _RateRow(
              label: 'ふつうのたまご',
              note: '減らせた日スタンプや、はじめの補充で届くたまご',
              headers: EggOdds.mofiRarityLabels,
              values: EggOdds.mofiPercentLabels(table.standardPerEgg),
            ),
            _RateRow(
              label: 'プレミアムたまご',
              note: 'プレミアムたまご便や、ジェムの交換で届くたまご',
              headers: EggOdds.mofiRarityLabels,
              values: EggOdds.mofiPercentLabels(table.premiumPerEgg),
            ),
            _RateRow(
              label: '週クエストのレアのたまご',
              note: 'ウィークリークエストの報酬で届くたまご',
              headers: EggOdds.mofiRarityLabels,
              values: EggOdds.mofiPercentLabels(table.questRareEgg),
            ),
            _RateRow(
              label: 'ノーマルのたまご',
              note: 'たまごが1つも無くなったときに届くたまご',
              headers: EggOdds.mofiRarityLabels,
              values: EggOdds.mofiPercentLabels(table.refillNormalEgg),
            ),
          ],
          footer: ratioNote,
        ),
        const SizedBox(height: AppSpace.lg),

        _OddsSection(
          title: 'たまごのレア度の割合',
          note: 'たまごのレア度は、手に入れたときに決まります。',
          rows: [
            _RateRow(
              label: 'ふつうのたまご',
              headers: EggOdds.eggRarityLabels,
              values: EggOdds.eggPercentLabels(table.standardEggs),
            ),
            _RateRow(
              label: 'プレミアムたまご',
              headers: EggOdds.eggRarityLabels,
              values: EggOdds.eggPercentLabels(table.premiumEggs),
            ),
          ],
        ),
        const SizedBox(height: AppSpace.lg),

        _OddsSection(
          title: 'たまごのレア度ごとの Mofi の割合',
          note: '孵化したときに、たまごのレア度に応じて Mofi のレア度が決まります。',
          rows: [
            for (var i = 0; i < tables.length; i++)
              _RateRow(
                label: '${EggOdds.eggRarityLabels[i]}のたまご',
                headers: EggOdds.mofiRarityLabels,
                values: EggOdds.mofiPercentLabels(tables[i]),
              ),
          ],
        ),
        const SizedBox(height: AppSpace.lg),

        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('色違い', style: AppType.bodyStrong),
              const SizedBox(height: AppSpace.xs),
              Text(
                'どのたまごでも、生まれた Mofi は $shiny% の割合で色違いになります。',
                style: AppType.caption,
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpace.lg),

        Text(
          '割合は四捨五入して表示しているため、合計が100%にならないことがあります。',
          style: AppType.caption,
        ),
        const SizedBox(height: AppSpace.xl),
      ],
    );
  }
}

/// 表1つぶんのカード（題名・説明・行）。
class _OddsSection extends StatelessWidget {
  const _OddsSection({
    required this.title,
    required this.rows,
    this.note,
    this.footer,
  });

  final String title;
  final String? note;
  final List<Widget> rows;
  final String? footer;

  @override
  Widget build(BuildContext context) {
    final noteText = note;
    final footerText = footer;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: AppType.bodyStrong),
          if (noteText != null) ...[
            const SizedBox(height: AppSpace.xs),
            Text(noteText, style: AppType.caption),
          ],
          const SizedBox(height: AppSpace.md),
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0)
              const Divider(height: AppSpace.xl, color: AppColors.divider),
            rows[i],
          ],
          if (footerText != null) ...[
            const SizedBox(height: AppSpace.md),
            Text(footerText, style: AppType.caption),
          ],
        ],
      ),
    );
  }
}

/// 1行（たまごの種類）ぶんの割合。レア度の名前と % を4つ横に並べる。
///
/// 表の形（左に名前・右に数字4列）にすると、幅の狭い端末で名前が折れて読みにくい。
/// 名前を上の段に出し、数字は下の段に均等に並べる。
class _RateRow extends StatelessWidget {
  const _RateRow({
    required this.label,
    required this.headers,
    required this.values,
    this.note,
  });

  final String label;
  final String? note;

  /// レア度の名前（[values] と同じ並び）。
  final List<String> headers;

  /// % の数字（「%」は付いていない）。
  final List<String> values;

  @override
  Widget build(BuildContext context) {
    final noteText = note;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: AppType.body),
        if (noteText != null) Text(noteText, style: AppType.caption),
        const SizedBox(height: AppSpace.sm),
        Row(
          children: [
            for (var i = 0; i < values.length; i++)
              Expanded(
                child: Column(
                  children: [
                    Text(
                      i < headers.length ? headers[i] : '',
                      style: AppType.caption,
                    ),
                    Text('${values[i]}%', style: AppType.numLabel),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }
}
