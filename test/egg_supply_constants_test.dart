import 'package:flutter_test/flutter_test.dart';
import 'package:moffy/core/constants/egg_supply.dart';
import 'package:moffy/core/constants/pricing.dart';
import 'package:moffy/core/iap/iap_models.dart';

/// 課金画面などに「文字として書いた数字」が、割合から計算した値と一致することを固定する。
///
/// 一致原則: 宣伝する値 ＝ 実装値。`EggSupply` の割合（サーバーの seed と同じ値）を変えたら、
/// 書いてある数字（SSR 7.4%・約7.6倍・4つの割合）もここで落ちて気づける。
void main() {
  const tables = EggSupply.dropTables;
  final standard = EggOdds.perEgg(EggSupply.standardEggRates, tables);
  final premium = EggOdds.perEgg(EggSupply.premiumEggRates, tables);

  group('割合の表は合計が 100% になる', () {
    test('たまごのレア度の割合（ふつう / プレミアム）', () {
      expect(EggSupply.standardEggRates.total, closeTo(1.0, 1e-9));
      expect(EggSupply.premiumEggRates.total, closeTo(1.0, 1e-9));
    });

    test('たまごのレア度ごとの Mofi の割合（4行）', () {
      for (final row in tables.values) {
        expect(row.total, closeTo(1.0, 1e-9));
      }
    });

    test('計算した「1個あたりの割合」も合計 100%', () {
      expect(standard.total, closeTo(1.0, 1e-9));
      expect(premium.total, closeTo(1.0, 1e-9));
    });
  });

  group('書いてある数字 ＝ 計算した値', () {
    test('プレミアムたまご1個あたりの Mofi の割合（34.0 / 39.5 / 19.1 / 7.4）', () {
      expect(
        EggOdds.mofiPercentLabels(premium),
        EggSupply.premiumMofiPercentLabels,
      );
      expect(EggSupply.premiumMofiPercentLabels, ['34.0', '39.5', '19.1', '7.4']);
    });

    test('ふつうのたまご1個あたりの Mofi の割合（73.2 / 21.3 / 4.5 / 0.97）', () {
      expect(
        EggOdds.mofiPercentLabels(standard),
        EggSupply.standardMofiPercentLabels,
      );
      expect(
        EggSupply.standardMofiPercentLabels,
        ['73.2', '21.3', '4.5', '0.97'],
      );
    });

    test('SSR の確率（プレミアム 7.4% / ふつう 0.97%）', () {
      expect(EggOdds.percentLabel(premium.ssr), EggSupply.premiumSsrPercentLabel);
      expect(
        EggOdds.percentLabel(standard.ssr),
        EggSupply.standardSsrPercentLabel,
      );
      expect(EggSupply.premiumSsrPercentLabel, '7.4');
      expect(EggSupply.standardSsrPercentLabel, '0.97');
    });

    test('倍率（約7.6倍）', () {
      final ratio = EggOdds.ssrRatio(
        premium: EggSupply.premiumEggRates,
        standard: EggSupply.standardEggRates,
        tables: tables,
      );
      expect(ratio, closeTo(7.5975, 0.001));
      expect(EggOdds.ratioLabel(ratio), EggSupply.premiumSsrRatioLabel);
      expect(EggSupply.premiumSsrRatioLabel, '7.6');
    });

    test('週クエストのレアのたまご / 補充のノーマルのたまご', () {
      expect(EggOdds.mofiPercentLabels(tables.rare), ['55.0', '35.0', '8.0', '2.0']);
      expect(
        EggOdds.mofiPercentLabels(tables.normal),
        ['80.0', '17.0', '2.7', '0.3'],
      );
    });

    test('色違い 2%', () {
      expect(EggOdds.percentLabel(EggSupply.shinyRate), '2.0');
    });
  });

  group('EggOdds.percentLabel（% の書き方）', () {
    test('1% 以上は小数1桁', () {
      expect(EggOdds.percentLabel(0.34), '34.0');
      expect(EggOdds.percentLabel(0.395), '39.5');
      expect(EggOdds.percentLabel(1.0), '100.0');
    });

    test('1% 未満は小数2桁まで（多く見せない）。末尾の 0 は書かない', () {
      expect(EggOdds.percentLabel(0.00974), '0.97');
      expect(EggOdds.percentLabel(0.003), '0.3');
      expect(EggOdds.percentLabel(0.005), '0.5');
    });

    test('0 や負の値は 0', () {
      expect(EggOdds.percentLabel(0), '0');
      expect(EggOdds.percentLabel(-0.1), '0');
    });
  });

  test('ふつうのたまごから SSR が出ない設定では、倍率は 0（割り算しない）', () {
    const noSsr = MofiRarityRates(common: 1, rare: 0, sr: 0, ssr: 0);
    const none = MofiDropTables(
      normal: noSsr,
      rare: noSsr,
      epic: noSsr,
      legend: noSsr,
    );
    expect(
      EggOdds.ssrRatio(
        premium: EggSupply.premiumEggRates,
        standard: EggSupply.standardEggRates,
        tables: none,
      ),
      0,
    );
  });

  group('サーバーの jsonb を読む', () {
    test('4つのキーがそろっていれば読める', () {
      final rates = MofiRarityRates.tryParse(
        <String, Object?>{'common': 0.8, 'rare': 0.17, 'sr': 0.027, 'ssr': 0.003},
      );
      expect(rates, isNotNull);
      expect(rates!.ssr, 0.003);

      final eggs = EggRarityRates.tryParse(
        <String, Object?>{'normal': 0, 'rare': 0.4, 'epic': 0.45, 'legend': 0.15},
      );
      expect(eggs, isNotNull);
      expect(eggs!.normal, 0);
    });

    test('欠けている・数値でない・範囲外は null（定数で代用しない）', () {
      expect(
        MofiRarityRates.tryParse(<String, Object?>{'common': 0.8, 'rare': 0.2}),
        isNull,
      );
      expect(
        MofiRarityRates.tryParse(
          <String, Object?>{'common': '0.8', 'rare': 0.1, 'sr': 0.05, 'ssr': 0.05},
        ),
        isNull,
      );
      expect(
        EggRarityRates.tryParse(
          <String, Object?>{'normal': 1.5, 'rare': 0, 'epic': 0, 'legend': 0},
        ),
        isNull,
      );
      expect(EggRarityRates.tryParse('normal'), isNull);
      expect(EggRarityRates.tryParse(null), isNull);
    });
  });

  group('数字の定数どうしの整合', () {
    test('たまご便の間隔は 72時間 ＝ 3日', () {
      expect(EggSupply.premiumEggIntervalHours, 72);
      expect(EggSupply.premiumEggIntervalDays, 3);
    });

    test('ジェムの交換の値段は1か所（pricing と egg_supply が同じ値）', () {
      expect(GemEconomy.premiumEggGemCost, EggSupply.gemEggCost);
      expect(EggSupply.gemEggCost, 120);
    });

    test('注意書きの「ためておける数」は定数と同じ', () {
      expect(
        EggSupply.premiumEggNotes.first,
        contains('${EggSupply.premiumEggMaxPending}個まで'),
      );
      expect(EggSupply.premiumEggNotes, hasLength(4));
    });
  });

  group('課金画面の特典（プレミアムたまご便）', () {
    final benefit = PremiumBenefits.active(showsAds: false).firstWhere(
      (b) => b.kind == PremiumBenefitKind.premiumEgg,
    );

    test('題名と説明に、定数の数字がそのまま入る', () {
      expect(benefit.title, 'プレミアムたまごが3日に1個届く');
      // 呼び方は提供割合のページ（「ふつうのたまご」の表）とそろえる。
      expect(benefit.description, 'SSR が出る確率 7.4%（ふつうのたまごの約7.6倍）');
    });

    test('「レア以上確定」とは書かない（プレミアムたまごからもコモンは生まれる）', () {
      for (final b in PremiumBenefits.active(showsAds: true)) {
        expect(b.title, isNot(contains('確定')));
        expect(b.description, isNot(contains('確定')));
      }
      // コモンが 0% でないことが、この書き方の根拠。
      expect(premium.common, greaterThan(0));
    });
  });
}
