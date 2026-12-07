// ============================================================================
// RevenueCat Webhook の判定ロジック（純粋関数だけ）
// ----------------------------------------------------------------------------
// ネットワーク・DB・Deno の API に触れない。index.ts から使い、
// entitlement_logic_test.ts で `deno test` する（CI: .github/workflows/edge-function-test.yml）。
//
// ここに置く理由:
//   加入の判定は、たまご便（0020）と保管上限の土台。Webhook は Flutter の CI では
//   検査されないので、判定だけでも単体で確かめられる形にしておく。
// ============================================================================

// SSOT: entitlement 識別子はクライアント (pricing.dart RevenueCatIds.entitlementPremium) と
//   一致させる。Edge Function は pricing.dart を import できないため、ここで定数を持つ
//   (値が変わる頻度は極めて低い。変更時は両側を直す)。
export const ENTITLEMENT_PREMIUM = "premium";

// entitlement `premium` を有効化する (プレミアム継続) イベント種別。
export const ACTIVATING_EVENTS: ReadonlySet<string> = new Set<string>([
  "INITIAL_PURCHASE",
  "RENEWAL",
  "PRODUCT_CHANGE",
  "UNCANCELLATION",
  "NON_RENEWING_PURCHASE",
  "SUBSCRIPTION_EXTENDED",
]);

// entitlement `premium` を失効させる (プレミアム剥奪) イベント種別。
export const DEACTIVATING_EVENTS: ReadonlySet<string> = new Set<string>([
  "EXPIRATION",
  "BILLING_ISSUE",
]);

// CANCELLATION は「自動更新の停止」であり、期限までは premium を維持する (即時剥奪しない)。
// その判定は expires_at が未来かどうかで行うため、種別の集合には入れない。

// UUID 形式の検査 (app_user_id が Supabase user_id かの一次判定)。
export const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

/** entitlements に書く加入の状態。 */
export interface EntitlementState {
  isPremium: boolean;
  /** 期限 (ISO 8601)。null = 期限なし（買い切り・審査用）または不明。 */
  expiresAtIso: string | null;
  productId: string | null;
}

/** 通常のイベント（TRANSFER 以外）をどう反映するか。 */
export type Decision =
  | { action: "write"; isPremium: boolean; expiresAtIso: string | null }
  | { action: "skip"; reason: string };

/**
 * 通常のイベント（TRANSFER 以外）から、entitlements に書く内容を決める。
 *
 * 種別が分からないイベントで、期限（expiration_at_ms）も入っていないときは**何も書かない**。
 * 以前は「期限が無い＝切れていない」とみなして is_premium=true・期限なしで書いていた。
 * RevenueCat には期限を持たない通知（EXPERIMENT_ENROLLMENT / VIRTUAL_CURRENCY_TRANSACTION /
 * INVOICE_ISSUANCE / SUBSCRIBER_ALIAS など）があり、それが届いただけで
 * 「期限なしの加入中」になる経路だった。
 */
export function decideEntitlement(input: {
  eventType: string;
  isReviewer: boolean;
  touchesPremium: boolean;
  expirationMs: number | null;
  nowMs: number;
}): Decision {
  const { eventType, isReviewer, touchesPremium, expirationMs, nowMs } = input;

  // レビュアーバイパス (IAP_SETUP §6-4 / H-1): 審査用アカウントは常に「期限なしの premium」。
  // 期限を残すと、期限が過去のイベント (EXPIRATION 等) で is_premium=true だが
  // expires_at=<過去> になり、クライアントの再判定 (server_entitlement.dart) が false に
  // 上書きしてバイパスが静かに破れる (審査リジェクト誘発)。
  if (isReviewer) {
    return { action: "write", isPremium: true, expiresAtIso: null };
  }

  const expiresAtIso = expirationMs === null
    ? null
    : new Date(expirationMs).toISOString();
  // 期限が未来 (または期限なし) なら有効期間内とみなす。
  const notExpired = expirationMs === null ? true : expirationMs > nowMs;

  if (DEACTIVATING_EVENTS.has(eventType)) {
    return { action: "write", isPremium: false, expiresAtIso };
  }
  if (ACTIVATING_EVENTS.has(eventType)) {
    // 期限なし (null) は買い切り・ライフタイム商品。有効化イベントなので premium とする。
    return { action: "write", isPremium: touchesPremium && notExpired, expiresAtIso };
  }
  if (eventType === "CANCELLATION") {
    // 解約 (自動更新停止)。期限までは premium 維持 (期限が未来なら true)。
    return { action: "write", isPremium: touchesPremium && notExpired, expiresAtIso };
  }

  // そのほか（SUBSCRIPTION_PAUSED / REFUND_REVERSED / 未知の種別 など）:
  //   期限が入っていれば、それを素直に反映する。入っていなければ今の状態を変えない。
  if (expirationMs === null) {
    return { action: "skip", reason: "no_expiration_info" };
  }
  return { action: "write", isPremium: touchesPremium && notExpired, expiresAtIso };
}

/** 文字列の配列から、UUID 形式のものだけを重複なしで取り出す（順序は保つ）。 */
export function pickUuids(list: unknown): string[] {
  if (!Array.isArray(list)) return [];
  const out: string[] = [];
  for (const v of list) {
    if (typeof v === "string" && UUID_RE.test(v) && !out.includes(v)) {
      out.push(v);
    }
  }
  return out;
}

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

/**
 * RevenueCat REST API v1 `GET /v1/subscribers/{app_user_id}` の応答から、
 * 指定の entitlement の状態を読む。
 *
 * 応答の形（公式ドキュメント）:
 *   { "subscriber": { "entitlements": { "<id>": {
 *       "expires_date": "2026-01-01T00:00:00Z" | null,
 *       "grace_period_expires_date": "..." | null,
 *       "product_identifier": "...", "purchase_date": "..." } } } }
 * entitlements には**期限切れのものも入っている**ので、期限を今の時刻と比べる。
 *
 * 戻り値:
 *   * 状態が読めた      … EntitlementState（entitlement が無ければ isPremium=false）
 *   * 応答の形が想定外  … null（呼び出し側は「分からない」として扱う）
 */
export function parseSubscriberEntitlement(
  body: unknown,
  entitlementId: string,
  nowMs: number,
): EntitlementState | null {
  if (!isRecord(body) || !isRecord(body.subscriber)) return null;
  const entitlements = body.subscriber.entitlements;
  if (!isRecord(entitlements)) return null;

  const ent = entitlements[entitlementId];
  if (ent === undefined || ent === null) {
    // この entitlement を持っていない（＝加入していない）。
    return { isPremium: false, expiresAtIso: null, productId: null };
  }
  if (!isRecord(ent)) return null;

  const productId = typeof ent.product_identifier === "string"
    ? ent.product_identifier
    : null;

  const rawExpires = ent.expires_date;
  if (rawExpires === null || rawExpires === undefined) {
    // 期限なし（買い切り・ライフタイム）。
    return { isPremium: true, expiresAtIso: null, productId };
  }
  if (typeof rawExpires !== "string") return null;
  let effectiveMs = Date.parse(rawExpires);
  if (Number.isNaN(effectiveMs)) return null;

  // 支払いの猶予期間中は、猶予の終わりまで使える。
  const rawGrace = ent.grace_period_expires_date;
  if (typeof rawGrace === "string") {
    const graceMs = Date.parse(rawGrace);
    if (!Number.isNaN(graceMs) && graceMs > effectiveMs) effectiveMs = graceMs;
  }

  return {
    isPremium: effectiveMs > nowMs,
    expiresAtIso: new Date(effectiveMs).toISOString(),
    productId,
  };
}

/** entitlements テーブルの行（TRANSFER の処理で読む列だけ）。 */
export interface EntitlementRow {
  user_id: string;
  is_premium: boolean | null;
  expires_at: string | null;
  product_id: string | null;
  last_synced_at: string | null;
}

/**
 * RevenueCat に問い合わせられなかったときの代わり:
 * 移した元の行（自分の DB にある、移す前の状態）から、移した先の状態を決める。
 *
 * 期限が入っている行だけを材料にする（いちばん期限が遅い行を使う）。
 * 期限なしの行（審査用・古い Webhook が TRANSFER で書いた行）は材料にしない。
 * それを引き継ぐと「期限なしの加入中」を移した先にも作ってしまう。
 * 材料が無ければ null（＝分からない）。
 */
export function carryOverFromSources(
  rows: readonly EntitlementRow[],
  nowMs: number,
): EntitlementState | null {
  let best: { row: EntitlementRow; expiresMs: number } | null = null;
  for (const row of rows) {
    if (typeof row.expires_at !== "string") continue;
    const ms = Date.parse(row.expires_at);
    if (Number.isNaN(ms)) continue;
    if (best === null || ms > best.expiresMs) best = { row, expiresMs: ms };
  }
  if (best === null) return null;
  return {
    isPremium: best.row.is_premium === true && best.expiresMs > nowMs,
    expiresAtIso: new Date(best.expiresMs).toISOString(),
    productId: best.row.product_id ?? null,
  };
}

/**
 * 移した元の行を「外す」ときに書く期限。
 * 加入はこの通知の時点で終わったので、期限は「もとの期限」と「通知の時刻」の早いほう。
 * （もとの期限を未来のまま残すと、この ID で入り直したときに、移してからの時間まで
 *   加入が続いていたように数えてしまう。0020 の premium_since のトリガーは期限を見る）
 */
export function expiryForDeactivatedSource(
  currentExpiresAt: string | null,
  eventTsMs: number,
): string {
  const eventIso = new Date(eventTsMs).toISOString();
  if (typeof currentExpiresAt !== "string") return eventIso;
  const ms = Date.parse(currentExpiresAt);
  if (Number.isNaN(ms) || ms > eventTsMs) return eventIso;
  return new Date(ms).toISOString();
}

/**
 * 既にある行が、このイベントより新しい通知で書かれているか（＝このイベントは古い再送）。
 * `orEqual` を付けると「同じ時刻」も新しい扱いにする（同じ TRANSFER の再送で、
 * 書き終えた移した先をもう一度書き直さないため）。
 */
export function isRowNewerThanEvent(
  lastSyncedAt: string | null | undefined,
  eventTsMs: number,
  orEqual = false,
): boolean {
  if (typeof lastSyncedAt !== "string") return false;
  const ms = Date.parse(lastSyncedAt);
  if (Number.isNaN(ms)) return false;
  return orEqual ? ms >= eventTsMs : ms > eventTsMs;
}
