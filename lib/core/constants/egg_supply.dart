/// たまごの入手（スタンプ・プレミアムたまご便・ジェム交換）の数字と、提供割合の計算。
///
/// 位置づけ（一致原則 / docs/design/EGG_ECONOMY_DESIGN.md）:
///   * 真の値はサーバー（`app_config` と `drop_tables` / migration 0020）。残り日数・所持数・
///     提供割合のページは**サーバーの返事**を表示する。
///   * ここは「課金画面などに文字として書く数字」の置き場。サーバーの seed と同じ値で、
///     割合から計算した値（SSR 7.4%・約7.6倍）と、書いた値が一致することをテストで固定する
///     （`test/egg_supply_constants_test.dart`）。値を変えるときは migration と一緒に直す。
///   * Flutter に依存しない（単体テストできる純粋ロジック）。
library;

/// たまごの入手元（`eggs.acquired_source` の値 / 計測の `egg_source` にも使う）。
abstract final class EggSources {
  static const String starter = 'starter';
  static const String quest = 'quest';
  static const String stamp = 'stamp';
  static const String welcome = 'welcome';

  /// プレミアムたまご（たまご便もジェム交換もこの値）。
  static const String premium = 'premium';

  /// 0020 より前に作られた行。
  static const String standard = 'standard';

  /// 計測だけで使う区分（ジェム交換。卵の行は [premium]）。
  static const String gem = 'gem';
}

/// 置き場所が無くて たまごを受け取れないときの案内。
/// スタンプ・たまご便・ジェム交換・クエストの受取で、同じ文言を使う。
const String kEggStorageFullMessage = '育成枠か保管庫を空けてから受け取れます';

/// Mofi のレア度ごとの割合（合計 1.0 / `drop_tables.distribution` と同じキー）。
class MofiRarityRates {
  const MofiRarityRates({
    required this.common,
    required this.rare,
    required this.sr,
    required this.ssr,
  });

  final double common;
  final double rare;
  final double sr;
  final double ssr;

  /// 表示順（コモン → レア → SR → SSR）。
  List<double> get values => [common, rare, sr, ssr];

  double get total => common + rare + sr + ssr;

  /// サーバーの jsonb（`{"common":0.8,"rare":0.17,"sr":0.027,"ssr":0.003}`）を読む。
  /// 4つのキーが 0〜1 の数値でそろっていなければ null（定数で黙って代用しない）。
  static MofiRarityRates? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final common = _rateOrNull(raw['common']);
    final rare = _rateOrNull(raw['rare']);
    final sr = _rateOrNull(raw['sr']);
    final ssr = _rateOrNull(raw['ssr']);
    if (common == null || rare == null || sr == null || ssr == null) {
      return null;
    }
    return MofiRarityRates(common: common, rare: rare, sr: sr, ssr: ssr);
  }
}

/// たまごのレア度ごとの割合（合計 1.0 / `app_config.egg_drop_distribution` の1行）。
class EggRarityRates {
  const EggRarityRates({
    required this.normal,
    required this.rare,
    required this.epic,
    required this.legend,
  });

  final double normal;
  final double rare;
  final double epic;
  final double legend;

  /// 表示順（ノーマル → レア → エピック → レジェンド）。
  List<double> get values => [normal, rare, epic, legend];

  double get total => normal + rare + epic + legend;

  /// サーバーの jsonb（`{"normal":0.78,"rare":0.18,"epic":0.035,"legend":0.005}`）を読む。
  /// 4つのキーが 0〜1 の数値でそろっていなければ null。
  static EggRarityRates? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final normal = _rateOrNull(raw['normal']);
    final rare = _rateOrNull(raw['rare']);
    final epic = _rateOrNull(raw['epic']);
    final legend = _rateOrNull(raw['legend']);
    if (normal == null || rare == null || epic == null || legend == null) {
      return null;
    }
    return EggRarityRates(
      normal: normal,
      rare: rare,
      epic: epic,
      legend: legend,
    );
  }
}

/// たまごのレア度ごとの「Mofi の割合」4行（`drop_tables` 全体）。
class MofiDropTables {
  const MofiDropTables({
    required this.normal,
    required this.rare,
    required this.epic,
    required this.legend,
  });

  final MofiRarityRates normal;
  final MofiRarityRates rare;
  final MofiRarityRates epic;
  final MofiRarityRates legend;

  /// 表示順（ノーマル → レア → エピック → レジェンド）。
  List<MofiRarityRates> get values => [normal, rare, epic, legend];
}

double? _rateOrNull(Object? v) {
  if (v is! num) return null;
  final d = v.toDouble();
  if (d.isNaN || d < 0 || d > 1) return null;
  return d;
}

/// たまごの入手まわりの数字（サーバーの seed と同じ値）。
abstract final class EggSupply {
  /// スタンプ何個でたまご1個か（`app_config.egg_stamp.required`）。
  static const int stampsRequired = 3;

  /// プレミアムたまご便の間隔（時間 / `app_config.premium_egg.interval_hours`）。
  static const int premiumEggIntervalHours = 72;

  /// 同じ間隔の日数表記（「3日に1個」）。
  static const int premiumEggIntervalDays = premiumEggIntervalHours ~/ 24;

  /// 受け取らずにためておける数（`app_config.premium_egg.max_pending`）。
  static const int premiumEggMaxPending = 5;

  /// はじめての1個に入っているポイント（`app_config.premium_egg.first_egg_points`）。
  static const int premiumFirstEggPoints = 300;

  /// 加入が切れてから戻ったときの猶予（時間 / `app_config.premium_egg.resume_grace_hours`）。
  static const int premiumResumeGraceHours = 72;

  /// プレミアムたまご1個に必要なジェム（`app_config.gem_egg_cost`）。
  static const int gemEggCost = 120;

  /// はじめの補充でそろえる、まだ孵化していないたまごの数
  /// （育成枠と保管庫の合計 / `app_config.egg_welcome_fill.target`）。
  static const int welcomeFillTarget = 3;

  /// 色違いの割合（`app_config.shiny_rate`）。
  static const double shinyRate = 0.02;

  /// ふつうのたまご（スタンプ・はじめの補充）のレア度の割合
  /// （`app_config.egg_drop_distribution.standard`）。
  static const EggRarityRates standardEggRates = EggRarityRates(
    normal: 0.78,
    rare: 0.18,
    epic: 0.035,
    legend: 0.005,
  );

  /// プレミアムたまご（たまご便・ジェム交換）のレア度の割合
  /// （`app_config.egg_drop_distribution.premium`）。
  static const EggRarityRates premiumEggRates = EggRarityRates(
    normal: 0.0,
    rare: 0.40,
    epic: 0.45,
    legend: 0.15,
  );

  /// たまごのレア度ごとの Mofi の割合（`drop_tables`）。
  static const MofiDropTables dropTables = MofiDropTables(
    normal: MofiRarityRates(common: 0.80, rare: 0.17, sr: 0.027, ssr: 0.003),
    rare: MofiRarityRates(common: 0.55, rare: 0.35, sr: 0.08, ssr: 0.02),
    epic: MofiRarityRates(common: 0.25, rare: 0.45, sr: 0.22, ssr: 0.08),
    legend: MofiRarityRates(common: 0.05, rare: 0.35, sr: 0.40, ssr: 0.20),
  );

  // --- 画面に文字として書く数字（宣伝値）。計算値と一致することをテストで固定する。 ---

  /// プレミアムたまご1個から SSR が出る割合（%）。
  static const String premiumSsrPercentLabel = '7.4';

  /// ふつうのたまご1個から SSR が出る割合（%）。
  static const String standardSsrPercentLabel = '0.97';

  /// プレミアムたまごの SSR の割合が、ふつうのたまごの何倍か（「約7.6倍」）。
  static const String premiumSsrRatioLabel = '7.6';

  /// プレミアムたまご便の注意書き（課金画面に並べる）。
  static const List<String> premiumEggNotes = [
    '受け取らずにためておけるのは$premiumEggMaxPending個まで',
    '届いたたまごは、たまごタブで受け取ります',
    '育成枠と保管庫がいっぱいのときは届きません',
    'はじめての1個は少し育った状態で届きます',
  ];

  /// プレミアムたまご1個あたりの Mofi の割合（%）。コモン / レア / SR / SSR の順。
  static const List<String> premiumMofiPercentLabels = [
    '34.0',
    '39.5',
    '19.1',
    '7.4',
  ];

  /// ふつうのたまご1個あたりの Mofi の割合（%）。コモン / レア / SR / SSR の順。
  static const List<String> standardMofiPercentLabels = [
    '73.2',
    '21.3',
    '4.5',
    '0.97',
  ];
}

/// 提供割合の計算（純粋関数）。
abstract final class EggOdds {
  /// Mofi のレア度の名前（表示順 / [MofiRarityRates.values] と同じ並び）。
  static const List<String> mofiRarityLabels = ['コモン', 'レア', 'SR', 'SSR'];

  /// たまごのレア度の名前（表示順 / [EggRarityRates.values] と同じ並び）。
  static const List<String> eggRarityLabels = [
    'ノーマル',
    'レア',
    'エピック',
    'レジェンド',
  ];

  /// たまご1個あたりの Mofi の割合。
  ///
  /// 「たまごのレア度の割合」×「そのレア度のたまごから出る Mofi の割合」を足し合わせる。
  static MofiRarityRates perEgg(EggRarityRates eggs, MofiDropTables tables) {
    double mix(double Function(MofiRarityRates t) pick) =>
        eggs.normal * pick(tables.normal) +
        eggs.rare * pick(tables.rare) +
        eggs.epic * pick(tables.epic) +
        eggs.legend * pick(tables.legend);
    return MofiRarityRates(
      common: mix((t) => t.common),
      rare: mix((t) => t.rare),
      sr: mix((t) => t.sr),
      ssr: mix((t) => t.ssr),
    );
  }

  /// プレミアムたまごの SSR の割合が、ふつうのたまごの何倍か。
  /// ふつうのたまごから SSR が出ない設定（0）なら 0 を返す（割り算しない）。
  static double ssrRatio({
    required EggRarityRates premium,
    required EggRarityRates standard,
    required MofiDropTables tables,
  }) {
    final base = perEgg(standard, tables).ssr;
    if (base <= 0) return 0;
    return perEgg(premium, tables).ssr / base;
  }

  /// 割合（0〜1）を % の数字にする（「%」は付けない）。
  ///
  /// 1% 以上は小数1桁（73.2 / 34.0）、1% 未満は小数2桁まで（0.97 / 0.3）。
  /// 1% 未満を小数1桁に丸めると 0.97 が 1.0 になり、実際より多く見せてしまうため。
  static String percentLabel(double rate) {
    if (rate.isNaN || rate <= 0) return '0';
    // 浮動小数の誤差を落とす（0.395 × 100 が 39.4999… になるのを 39.5 に戻す）。
    final percent = (rate * 100000).round() / 1000;
    if (percent <= 0) return '0';
    if (percent >= 1) return percent.toStringAsFixed(1);
    if (percent >= 0.01) return _trimZeros(percent.toStringAsFixed(2));
    return percent.toStringAsPrecision(1);
  }

  /// [MofiRarityRates] の4つを % の数字にする（コモン / レア / SR / SSR の順）。
  static List<String> mofiPercentLabels(MofiRarityRates rates) =>
      [for (final v in rates.values) percentLabel(v)];

  /// [EggRarityRates] の4つを % の数字にする（ノーマル / レア / エピック / レジェンドの順）。
  static List<String> eggPercentLabels(EggRarityRates rates) =>
      [for (final v in rates.values) percentLabel(v)];

  /// 倍率の表記（小数1桁 / 「7.6」）。
  static String ratioLabel(double ratio) => ratio.toStringAsFixed(1);

  static String _trimZeros(String s) {
    if (!s.contains('.')) return s;
    var out = s;
    while (out.endsWith('0')) {
      out = out.substring(0, out.length - 1);
    }
    if (out.endsWith('.')) out = out.substring(0, out.length - 1);
    return out;
  }
}
