/// 提供割合（たまごのレア度の割合・Mofi の割合）のモデル。
///
/// 抽選はサーバー（`fn_place_new_egg` / `fn_hatch_egg`）。ここはサーバーの表
/// （`drop_tables` と `app_config`）を読んで、利用者に見せる形へ計算するだけ。
library;

import '../../../core/constants/egg_supply.dart';

/// 提供割合のページに出す表の元データ。
class EggOddsTable {
  const EggOddsTable({
    required this.standardEggs,
    required this.premiumEggs,
    required this.dropTables,
    required this.shinyRate,
  });

  /// ふつうのたまご（スタンプ・はじめの補充）のレア度の割合。
  final EggRarityRates standardEggs;

  /// プレミアムたまご（たまご便・ジェム交換）のレア度の割合。
  final EggRarityRates premiumEggs;

  /// たまごのレア度ごとの Mofi の割合。
  final MofiDropTables dropTables;

  /// 色違いの割合。
  final double shinyRate;

  /// ふつうのたまご1個あたりの Mofi の割合（計算値）。
  MofiRarityRates get standardPerEgg =>
      EggOdds.perEgg(standardEggs, dropTables);

  /// プレミアムたまご1個あたりの Mofi の割合（計算値）。
  MofiRarityRates get premiumPerEgg => EggOdds.perEgg(premiumEggs, dropTables);

  /// 週クエストでもらえるレアのたまご（レア度が決まっているので、レアの表そのまま）。
  MofiRarityRates get questRareEgg => dropTables.rare;

  /// 卵が1つも無くなったときに届くノーマルのたまご（ノーマルの表そのまま）。
  MofiRarityRates get refillNormalEgg => dropTables.normal;

  /// プレミアムたまごの SSR の割合が、ふつうのたまごの何倍か。
  double get premiumSsrRatio => EggOdds.ssrRatio(
        premium: premiumEggs,
        standard: standardEggs,
        tables: dropTables,
      );

  /// 見本（モック・プレビュー用）。サーバーの seed と同じ値。
  static const EggOddsTable sample = EggOddsTable(
    standardEggs: EggSupply.standardEggRates,
    premiumEggs: EggSupply.premiumEggRates,
    dropTables: EggSupply.dropTables,
    shinyRate: EggSupply.shinyRate,
  );

  /// サーバーの行から組み立てる。
  ///
  /// [dropTableRows] は `drop_tables` の行（`egg_rarity` / `distribution`）、
  /// [config] は `app_config` の key → value。
  /// **1つでも欠けていたら null を返す**（定数で黙って代用しない。画面はエラーと再試行を出す）。
  static EggOddsTable? tryBuild({
    required List<Map<String, Object?>> dropTableRows,
    required Map<String, Object?> config,
  }) {
    final byRarity = <String, MofiRarityRates>{};
    for (final row in dropTableRows) {
      final rarity = row['egg_rarity'];
      final rates = MofiRarityRates.tryParse(row['distribution']);
      if (rarity is String && rates != null) byRarity[rarity] = rates;
    }
    final normal = byRarity['normal'];
    final rare = byRarity['rare'];
    final epic = byRarity['epic'];
    final legend = byRarity['legend'];
    if (normal == null || rare == null || epic == null || legend == null) {
      return null;
    }

    final distribution = config['egg_drop_distribution'];
    if (distribution is! Map) return null;
    final standard = EggRarityRates.tryParse(distribution['standard']);
    final premium = EggRarityRates.tryParse(distribution['premium']);
    if (standard == null || premium == null) return null;

    final shiny = _rate(config['shiny_rate']);
    if (shiny == null) return null;

    return EggOddsTable(
      standardEggs: standard,
      premiumEggs: premium,
      dropTables: MofiDropTables(
        normal: normal,
        rare: rare,
        epic: epic,
        legend: legend,
      ),
      shinyRate: shiny,
    );
  }

  static double? _rate(Object? v) {
    final d = v is num ? v.toDouble() : (v is String ? double.tryParse(v) : null);
    if (d == null || d.isNaN || d < 0 || d > 1) return null;
    return d;
  }
}
