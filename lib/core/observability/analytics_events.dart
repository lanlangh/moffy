/// ファネルイベント名の単一情報源（SSOT / PRD §2 コアループ・§5 受け入れ条件）。
///
/// なぜ定数集中か（組織ルール / SSOT）:
///   * イベント名はダッシュボード（PostHog）のクエリ・ファネル定義と1:1で紐づく。
///     マジック文字列を散らすと、タイポ1つでファネルが欠損し「初日から計測」を満たせない。
///   * 命名規約: snake_case の過去形動詞（PostHog 慣例 / `app_opened` 等）。
///     プロパティキーも同ファイルに集約し、表記ゆれを防ぐ。
///
/// 主要ファネル（PRD §5-5 / §2）:
///   起動 → 利用時間権限 → 日次確定（pt獲得）→ 孵化 → 図鑑登録 → 課金
///   （app_opened → usage_permission_granted → day_finalized → egg_hatched
///    → dex_registered → purchase_completed）
///
/// PII 原則（OBSERVABILITY_SETUP.md / 厳守）:
///   * 個人情報・利用生データ（usage_daily の分数等）はプロパティに載せない。
///   * 載せてよいのは「種別・レアリティ・プラン期間」等のカテゴリ値と匿名IDのみ。
library;

/// ファネルイベント名（PostHog `capture(event)` に渡す値）。
abstract final class AnalyticsEvents {
  // --- 起動・導入（ファネル入口） ---

  /// アプリ起動（セッション開始の代表点）。初日計測の基点。
  static const appOpened = 'app_opened';

  /// オンボーディング完了（コアループへの到達）。
  static const onboardingCompleted = 'onboarding_completed';

  /// 歓迎画面（最初の卵プレゼント）を完了しホームへ進んだ（初回体験の到達点）。
  static const welcomeCompleted = 'welcome_completed';

  /// 「使用状況へのアクセス」権限が許可された（利用時間取得の前提 / S2）。
  static const usagePermissionGranted = 'usage_permission_granted';

  /// 【2026-10-05 追加】iOS で「見守るアプリ」を選ばずにオンボーディングを終えた。
  ///
  /// iOS は許可だけでは計測できない。`FamilyActivityPicker` で対象を選ばないと
  /// `DeviceActivity` が何も監視せず **永久に0分**になる（docs/IOS_SCREENTIME.md）。
  /// 実測（2026-10-05）では削減ptを得たのが全期間で6人だけだったのに、
  /// 「何人が未選択のまま始めたか」を答えられる計測が1つも無かった。
  /// プロパティ: [AnalyticsProps.permissionGranted]
  /// （許可はあるが選ばなかったのか、許可が無くて選べなかったのかを区別する）。
  static const targetAppsSkipped = 'target_apps_skipped';

  /// 対象アプリを1つ以上選んだ。未選択からの復帰（ホームの案内経由）もここで分かる。
  /// プロパティ: [AnalyticsProps.source]（'onboarding' / 'home'）。
  static const targetAppsSelected = 'target_apps_selected';

  /// 【0018】「ふだんのSNS時間」を申告した（またはスキップした）。
  /// プロパティ: [AnalyticsProps.minutes]（選択肢の値）、[AnalyticsProps.skipped]。
  static const usualMinutesReported = 'usual_minutes_reported';

  // --- コアループ（pt → 孵化 → 図鑑 / PRD §2） ---

  /// 最初の卵が保証された（FTUE / 空の巣の解消 = コアループへの入口 / migration 0009）。
  /// **生涯初回のみ**発火（RPC の is_first_ever=true。全孵化して空になった復帰ユーザーへの
  /// refill では発火させない = FTUE ファネルの水増しを防ぐ / 計測は初回1回に固定）。
  static const firstEggGranted = 'first_egg_granted';

  /// 日次の削減ポイントが確定した（pt獲得の代表点 / S1・S4）。
  /// 注: 確定 pt の「数値」は載せない（生データ非送信）。
  /// 【0018】[AnalyticsProps.band] / [AnalyticsProps.isMeasured] /
  /// [AnalyticsProps.usualMinutes] / [AnalyticsProps.usualMinutesSource] を付ける。
  static const dayFinalized = 'day_finalized';

  /// 【0018】たまごの段階が進んだ（ホームで演出を出した）。
  /// プロパティ: [AnalyticsProps.fromStep] / [AnalyticsProps.toStep] /
  /// [AnalyticsProps.steps] / [AnalyticsProps.eggRarity]。
  static const eggStageUp = 'egg_stage_up';

  /// 卵が孵化した（コアループの山場 / S5）。
  static const eggHatched = 'egg_hatched';

  /// 色違いが孵化した（グロースの種 / S13。egg_hatched と二重に発火させて専用集計）。
  static const shinyHatched = 'shiny_hatched';

  /// 図鑑に新規登録された（コレクション進捗 / S5）。
  static const dexRegistered = 'dex_registered';

  // --- リテンション補助（クエスト / S12） ---

  /// クエスト報酬を受け取った（継続のフック / S12）。
  static const questClaimed = 'quest_claimed';

  // --- たまごの入手（1.4.0 / docs/design/EGG_ECONOMY_DESIGN.md） ---

  /// たまごを手に入れた（入口別）。
  /// プロパティ: [AnalyticsProps.eggSource]（stamp / premium / gem / welcome / quest）と
  /// [AnalyticsProps.count]（今回の個数）。レア度は載せない（白い卵のあいだは隠しているため）。
  static const eggAcquired = 'egg_acquired';

  /// 「たまごを手に入れる」シートを開いた。
  /// プロパティ: [AnalyticsProps.source]（slot / button / empty_state）。
  static const eggSupplySheetOpened = 'egg_supply_sheet_opened';

  /// 「たまごを手に入れる」シートの行を押した。
  /// プロパティ: [AnalyticsProps.row]（storage / stamp / premium_claim / premium_upsell /
  /// gem / odds）。
  static const eggSupplyRowTapped = 'egg_supply_row_tapped';

  /// プレミアムたまご便を受け取った。プロパティ: [AnalyticsProps.count]（今回置けた個数）と
  /// [AnalyticsProps.source]（egg_sheet / eggs_tab）。
  static const premiumEggsClaimed = 'premium_eggs_claimed';

  /// ジェムをプレミアムたまごに交換した。
  static const gemEggExchanged = 'gem_egg_exchanged';

  /// そろっていたスタンプをたまごに替えた（置き場所が無くて止まっていた分の受け取り）。
  static const stampEggClaimed = 'stamp_egg_claimed';

  /// 提供割合のページを表示した。プロパティ: [AnalyticsProps.source]（paywall / egg_sheet）。
  static const eggOddsViewed = 'egg_odds_viewed';

  // --- マネタイズ（課金ファネル / PRICING §4） ---

  /// ペイウォールが表示された（課金ファネルの入口）。
  static const paywallViewed = 'paywall_viewed';

  /// 購入が完了した（entitlement `premium` 有効化 / PRICING §4-2）。
  /// 注: 最終的な課金確定はサーバー（RevenueCat Webhook）が正。これは即時の行動計測。
  static const purchaseCompleted = 'purchase_completed';
}

/// イベントプロパティのキー（表記ゆれ防止のため集約）。
///
/// PII 厳守: ここに「分数・金額・ユーザー名・メール」等の生値キーは定義しない。
/// 載せてよいのはカテゴリ値（レアリティ・プラン期間・経路）のみ。
/// 例外として [usualMinutes] / [minutes] は**選択肢の値**（30/60/120/180/300 等のカテゴリ）
/// であり、利用生データ（その日の分数）ではない（設計書 §7 で合意）。
abstract final class AnalyticsProps {
  /// 卵レアリティ（normal/rare/epic/legend）。egg_hatched / egg_stage_up。
  static const eggRarity = 'egg_rarity';

  /// Mofi レアリティ（n/r/sr/ssr）。egg_hatched / dex_registered。
  static const mofiRarity = 'mofi_rarity';

  /// 色違いか（true/false）。egg_hatched に付与し色違い率を集計。
  static const isShiny = 'is_shiny';

  /// プラン期間（monthly/annual）。purchase_completed / paywall_viewed。
  static const planPeriod = 'plan_period';

  /// 流入経路（どの画面からペイウォールへ来たか）。paywall_viewed。
  /// 値の SSOT は `PaywallSource`（paywall_screen.dart）。実送信値は
  /// 'menu' / 'eggs_storage' / 'home' / 'collection'。
  /// target_apps_selected では 'onboarding' / 'home'（どちらで選ばれたか）。
  static const source = 'source';

  /// スクリーンタイムが許可済みか（true/false）。target_apps_skipped。
  /// 「許可はあるが対象を選ばなかった」と「許可が無くて選べなかった」は打ち手が違う。
  static const permissionGranted = 'permission_granted';

  /// 確定ステージ（0018 以降: provisional/confirmed/unmeasured）。day_finalized。
  /// カテゴリ値のみ（確定 pt の「数値」や利用分数は載せない / PII 厳守）。
  static const stage = 'stage';

  /// 【0018】1日の評価（great/good/poor/unmeasured）。day_finalized。
  static const band = 'band';

  /// 【0018】その日を計測できていたか（true/false）。day_finalized。
  static const isMeasured = 'is_measured';

  /// 【0018】ふだんのSNS時間（選択肢の値 / 分）。day_finalized。
  static const usualMinutes = 'usual_minutes';

  /// 【0018】ふだんのSNS時間の出どころ（default/reported/measured）。day_finalized。
  static const usualMinutesSource = 'usual_minutes_source';

  /// 【0018】段階アップ演出の前後（0..5）。egg_stage_up。
  static const fromStep = 'from';
  static const toStep = 'to';

  /// 【0018】一度に進んだ段数。egg_stage_up。
  static const steps = 'steps';

  /// 【0018】申告した「ふだんのSNS時間」（選択肢の値 / 分）。usual_minutes_reported。
  static const minutes = 'minutes';

  /// 【0018】申告をスキップしたか。usual_minutes_reported。
  static const skipped = 'skipped';

  /// 【1.4.0】たまごの入手元（stamp / premium / gem / welcome / quest）。egg_acquired。
  static const eggSource = 'egg_source';

  /// 【1.4.0】個数（たまごの数。1〜5 程度の小さい数）。egg_acquired / premium_eggs_claimed。
  static const count = 'count';

  /// 【1.4.0】「たまごを手に入れる」シートで押した行。egg_supply_row_tapped。
  static const row = 'row';
}
