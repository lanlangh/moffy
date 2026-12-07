// ============================================================================
// RevenueCat Webhook -> Supabase entitlements 反映 (Edge Function / Deno)
// ----------------------------------------------------------------------------
// 設計責任: 開発部署 (engineer)
// 位置づけ: 課金プレミアムの「最終判定 (entitlements) をサーバーを正とする」信頼境界の
//   サーバー側配線。クライアントの「自分は Pro」主張は信じない (docs/IAP_SETUP.md §6)。
//
// データフロー (IAP_SETUP §6-1):
//   [購入/更新/解約/返金]
//     RevenueCat -> Webhook(HTTP POST) -> 本関数
//       -> entitlements を service_role で upsert (is_premium / rc_app_user_id /
//          product_id / expires_at / last_synced_at)
//   ※ RevenueCat の共有シークレット (Authorization) と Supabase の service_role キーは
//     env 経由のサーバー専用秘密 (ハードコード禁止 / クライアントへは絶対に出さない)。
//
// 必要な環境変数 (すべてサーバー専用 / Supabase Function Secrets で設定):
//   * REVENUECAT_WEBHOOK_AUTH    … RevenueCat ダッシュボードの Webhook に設定する
//                                   Authorization ヘッダの共有シークレット (任意の長い文字列)。
//   * SUPABASE_URL               … プロジェクト URL (デプロイ時に自動付与されるが明示)。
//   * SUPABASE_SERVICE_ROLE_KEY  … service_role キー (RLS をバイパスして entitlements を書く)。
//   * REVIEWER_APP_USER_IDS      … (任意) 審査用に is_premium=true 扱いにする app_user_id の
//                                   カンマ区切りリスト (IAP_SETUP §6-4)。
//   * REVENUECAT_SECRET_API_KEY  … (推奨) RevenueCat の Secret API key。購入を別の ID へ
//                                   移した通知 (TRANSFER) には期限が入っていないので、
//                                   実際の状態を RevenueCat に問い合わせるために使う。
//                                   未設定なら、移した元の行（自分の DB）から引き継ぐ。
//
// 購入を別の ID へ移したとき (TRANSFER) の扱い（migration 0020 / たまご便の土台）:
//   * 移した先 … RevenueCat に問い合わせた実際の状態（期限つき）を書く。問い合わせられなければ
//                 移した元の行の状態を引き継ぐ。どちらも分からなければ**何も書かない**
//                 （期限なしの加入中を作らない）。
//   * 移した元 … 加入を外す（RevenueCat に問い合わせられたら、その実際の状態を書く）。
//   以前は、移した先を is_premium=true・期限なしで書き、移した元を外していなかった
//   （1つの購入で2つの ID が加入中になり、移した先は次の通知が来るまで期限なしだった）。
//
// デプロイ:
//   supabase functions deploy revenuecat-webhook --no-verify-jwt
//   (RevenueCat は Supabase の JWT を持たないため --no-verify-jwt。認証は本関数内で
//    REVENUECAT_WEBHOOK_AUTH の定数時間比較により行う。)
//
// 検査:
//   本ファイルは Deno/TypeScript で、Flutter の dart analyze / flutter test では検証されない。
//   判定ロジックは entitlement_logic.ts に分けてあり、CI（Edge Function Test）が
//   型検査（deno check）と単体テスト（deno test）を回す。
//   DB への書き込みと RevenueCat への問い合わせは、デプロイ後に実 Webhook で確かめる。
// ============================================================================

import {
  createClient,
  type SupabaseClient,
} from "https://esm.sh/@supabase/supabase-js@2.45.4";

import {
  carryOverFromSources,
  decideEntitlement,
  ENTITLEMENT_PREMIUM,
  type EntitlementRow,
  type EntitlementState,
  expiryForDeactivatedSource,
  isRowNewerThanEvent,
  parseSubscriberEntitlement,
  pickUuids,
  UUID_RE,
} from "./entitlement_logic.ts";

// --- RevenueCat Webhook ペイロードの最小型 (必要フィールドのみ) ---
// 公式仕様: https://www.revenuecat.com/docs/webhooks
interface RcEvent {
  type?: string;
  app_user_id?: string;
  // 過去にログインに使われた別名 (匿名 -> logIn 前後で別 ID になりうる)。
  aliases?: string[];
  original_app_user_id?: string;
  product_id?: string;
  // entitlement 識別子の配列 (このイベントが影響する entitlement)。
  entitlement_ids?: string[] | null;
  // 失効予定時刻 (ms epoch)。RENEWAL/PURCHASE では未来、EXPIRATION 等では過去/現在。
  expiration_at_ms?: number | null;
  // イベント発生時刻 (ms epoch)。冪等判定 (後勝ち防止) に使う。
  event_timestamp_ms?: number | null;
  // TRANSFER 専用。購入の移動元/移動先の app_user_id。
  // TRANSFER では app_user_id・product_id・expiration_at_ms が入らず、この2つだけが入る。
  transferred_from?: string[] | null;
  transferred_to?: string[] | null;
}

interface RcWebhookBody {
  event?: RcEvent;
  api_version?: string;
}

// RevenueCat REST API v1（購入を移した先・元の実際の状態を問い合わせる）。
const RC_API_BASE = "https://api.revenuecat.com/v1";
// 問い合わせの待ち時間の上限。RevenueCat は Webhook の応答を 60 秒で切るので、十分短くする。
const RC_API_TIMEOUT_MS = 8000;

/**
 * 定数時間で2つの文字列を比較する (タイミング攻撃対策)。
 * 長さが違う場合でも早期 return せず、固定長のダミー比較を行って差を漏らさない。
 */
function timingSafeEqual(a: string, b: string): boolean {
  const enc = new TextEncoder();
  const ab = enc.encode(a);
  const bb = enc.encode(b);
  // 長さ不一致でも比較長は ab に固定し、長さの差自体は最後の OR で反映する。
  let diff = ab.length ^ bb.length;
  for (let i = 0; i < ab.length; i++) {
    // bb が短い場合は 0 と XOR (範囲外アクセスを避けつつ差分を蓄積)。
    diff |= ab[i] ^ (i < bb.length ? bb[i] : 0);
  }
  return diff === 0;
}

/** JSON レスポンスの共通ヘルパ。 */
function json(status: number, body: Record<string, unknown>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

/** 本番ログを汚さない最小ログ (機密・PII は出さない / event type と user の有無のみ)。 */
function logInfo(message: string, meta?: Record<string, unknown>): void {
  // Edge Function のログは Supabase 側に閉じる。app_user_id 等の生値は出さない。
  console.log(JSON.stringify({ level: "info", message, ...(meta ?? {}) }));
}

function logError(message: string, meta?: Record<string, unknown>): void {
  console.error(JSON.stringify({ level: "error", message, ...(meta ?? {}) }));
}

/** カンマ区切り env をトリム済み集合に変換する。 */
function parseReviewerIds(raw: string | undefined): Set<string> {
  if (!raw) return new Set();
  return new Set(
    raw
      .split(",")
      .map((s) => s.trim())
      .filter((s) => s.length > 0),
  );
}

/**
 * RevenueCat に、この app_user_id の entitlement `premium` の実際の状態を問い合わせる。
 * 失敗（通信・応答の形が想定外）は null を返す（呼び出し側は「分からない」として扱う）。
 * ※ この API は、存在しない app_user_id を渡すと顧客を新しく作る。ここで渡すのは
 *   TRANSFER の通知に入っていた ID だけなので、必ず存在する。
 */
async function fetchPremiumState(
  appUserId: string,
  apiKey: string,
  nowMs: number,
): Promise<EntitlementState | null> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), RC_API_TIMEOUT_MS);
  try {
    const res = await fetch(
      `${RC_API_BASE}/subscribers/${encodeURIComponent(appUserId)}`,
      {
        method: "GET",
        headers: {
          authorization: `Bearer ${apiKey}`,
          accept: "application/json",
        },
        signal: controller.signal,
      },
    );
    if (!res.ok) {
      // 401/403 = キーが違う。ほかはサーバー側の一時的な失敗の可能性。
      logError("rc_api_status", { status: res.status });
      return null;
    }
    const body: unknown = await res.json();
    const state = parseSubscriberEntitlement(body, ENTITLEMENT_PREMIUM, nowMs);
    if (state === null) logError("rc_api_unexpected_shape");
    return state;
  } catch (e) {
    logError("rc_api_failed", {
      error: e instanceof Error ? e.name : "unknown",
    });
    return null;
  } finally {
    clearTimeout(timer);
  }
}

interface TransferContext {
  nowMs: number;
  eventTsMs: number;
  eventTsIso: string;
  reviewerIds: Set<string>;
  rcApiKey: string | null;
}

/**
 * TRANSFER（購入を別の ID へ移した）を反映する。
 *
 * 順序は「移した先を書く → 移した元を外す」。途中で失敗して RevenueCat が再送しても
 * 同じ結果になるように:
 *   * 移した先は、同じ時刻の通知で書き済みなら書き直さない
 *     （再送のときは移した元がもう外れていて、引き継ぐ材料が変わっているため）。
 *   * 移した元を外すのは何度やっても同じ。
 */
async function handleTransfer(
  client: SupabaseClient,
  event: RcEvent,
  ctx: TransferContext,
): Promise<Response> {
  const toIds = pickUuids(event.transferred_to);
  // 同じ ID が両方に入っていたら「先」として扱う（外さない）。
  const fromIds = pickUuids(event.transferred_from).filter((id) =>
    !toIds.includes(id)
  );

  if (toIds.length === 0 && fromIds.length === 0) {
    // 匿名 ID どうしの移動など。entitlements の主キー（uuid）にできないので受理だけする。
    logInfo("transfer_without_uuid");
    return json(200, { ok: true, skipped: "no_uuid_in_transfer" });
  }

  // --- 1) 移した元の行を、外す前に読む（引き継ぐ材料 / 外す対象） ---
  let sourceRows: EntitlementRow[] = [];
  if (fromIds.length > 0) {
    const { data, error } = await client
      .from("entitlements")
      .select("user_id, is_premium, expires_at, product_id, last_synced_at")
      .in("user_id", fromIds);
    if (error) {
      logError("transfer_select_sources_failed", { code: error.code });
      return json(500, { error: "select_failed" });
    }
    sourceRows = (data ?? []) as EntitlementRow[];
  }

  // --- 2) 移した先を書く ---
  let targetsWritten = 0;
  let targetsUnverified = 0;
  for (const toId of toIds) {
    const { data: existing, error: selErr } = await client
      .from("entitlements")
      .select("last_synced_at")
      .eq("user_id", toId)
      .maybeSingle();
    if (selErr) {
      logError("transfer_select_target_failed", { code: selErr.code });
      return json(500, { error: "select_failed" });
    }
    // 既にこの通知（または、より新しい通知）で書かれている → 書き直さない。
    if (isRowNewerThanEvent(existing?.last_synced_at as string | null | undefined, ctx.eventTsMs, true)) {
      logInfo("transfer_target_already_applied");
      continue;
    }

    let state: EntitlementState | null = null;
    let basis = "";
    if (ctx.reviewerIds.has(toId)) {
      state = { isPremium: true, expiresAtIso: null, productId: null };
      basis = "reviewer";
    }
    if (state === null && ctx.rcApiKey !== null) {
      state = await fetchPremiumState(toId, ctx.rcApiKey, ctx.nowMs);
      if (state !== null) basis = "revenuecat_api";
    }
    if (state === null) {
      state = carryOverFromSources(sourceRows, ctx.nowMs);
      if (state !== null) basis = "source_row";
    }
    if (state === null) {
      // 分からない。期限なしの加入中は作らない（＝何も書かない）。
      // 問い合わせのキーがあるのに失敗したときは、RevenueCat に再送させて後でもう一度試す
      // （再送は約 80 分のあいだに 5 回）。キーが無いときは再送しても変わらないので受理する。
      if (ctx.rcApiKey !== null) {
        logError("transfer_target_unverified_retry");
        return json(500, { error: "transfer_unverified" });
      }
      logError("transfer_target_unverified", {
        hint: "REVENUECAT_SECRET_API_KEY が未設定で、移した元の行にも期限が無い",
      });
      targetsUnverified += 1;
      continue;
    }

    const { error: upsertErr } = await client
      .from("entitlements")
      .upsert(
        {
          user_id: toId,
          is_premium: state.isPremium,
          rc_app_user_id: toId,
          product_id: state.productId,
          expires_at: state.expiresAtIso,
          last_synced_at: ctx.eventTsIso,
        },
        { onConflict: "user_id" },
      );
    if (upsertErr) {
      if (upsertErr.code === "23503") {
        // auth.users に居ない ID（退会済みなど）。再送しても変わらないので進める。
        logInfo("transfer_target_not_in_auth");
        continue;
      }
      logError("transfer_upsert_target_failed", { code: upsertErr.code });
      return json(500, { error: "upsert_failed" });
    }
    targetsWritten += 1;
    logInfo("transfer_target_synced", { basis, isPremium: state.isPremium });
  }

  // --- 3) 移した元を外す ---
  let sourcesUpdated = 0;
  for (const row of sourceRows) {
    if (ctx.reviewerIds.has(row.user_id)) continue; // 審査用アカウントは外さない
    // この通知より新しい通知で書かれた行は巻き戻さない（移したあとに入り直した等）。
    if (isRowNewerThanEvent(row.last_synced_at, ctx.eventTsMs)) {
      logInfo("transfer_source_newer_ignored");
      continue;
    }

    // RevenueCat に問い合わせられたら、その実際の状態を書く（移した元が別の購入を
    // 自分で持っている場合に、まちがって外さない）。問い合わせられなければ外す。
    let state: EntitlementState | null = null;
    if (ctx.rcApiKey !== null) {
      state = await fetchPremiumState(row.user_id, ctx.rcApiKey, ctx.nowMs);
    }
    const update = state !== null && state.isPremium
      ? {
        is_premium: true,
        product_id: state.productId,
        expires_at: state.expiresAtIso,
        last_synced_at: ctx.eventTsIso,
      }
      : {
        is_premium: false,
        expires_at: expiryForDeactivatedSource(row.expires_at, ctx.eventTsMs),
        last_synced_at: ctx.eventTsIso,
      };

    const { error: updErr } = await client
      .from("entitlements")
      .update(update)
      .eq("user_id", row.user_id);
    if (updErr) {
      logError("transfer_update_source_failed", { code: updErr.code });
      return json(500, { error: "update_failed" });
    }
    sourcesUpdated += 1;
    logInfo("transfer_source_synced", { isPremium: update.is_premium });
  }

  return json(200, {
    ok: true,
    transfer: { targetsWritten, targetsUnverified, sourcesUpdated },
  });
}

Deno.serve(async (req: Request): Promise<Response> => {
  // --- メソッド検証 (Webhook は POST のみ) ---
  if (req.method !== "POST") {
    return json(405, { error: "method_not_allowed" });
  }

  // --- env 取得 (秘密はすべて env 経由 / ハードコード禁止) ---
  const expectedAuth = Deno.env.get("REVENUECAT_WEBHOOK_AUTH");
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

  if (!expectedAuth || !supabaseUrl || !serviceRoleKey) {
    // 設定不備はサーバー側の問題。RevenueCat に再送させるため 500 を返す。
    logError("missing_env", {
      hasAuth: Boolean(expectedAuth),
      hasUrl: Boolean(supabaseUrl),
      hasKey: Boolean(serviceRoleKey),
    });
    return json(500, { error: "server_misconfigured" });
  }

  // --- 認証 (共有シークレットの定数時間比較) ---
  // RevenueCat ダッシュボードの Webhook に設定した Authorization ヘッダと一致しなければ 401。
  const providedAuth = req.headers.get("authorization") ?? "";
  if (!timingSafeEqual(providedAuth, expectedAuth)) {
    logError("unauthorized");
    return json(401, { error: "unauthorized" });
  }

  // --- ボディのパース ---
  let body: RcWebhookBody;
  try {
    body = (await req.json()) as RcWebhookBody;
  } catch (_e) {
    return json(400, { error: "invalid_json" });
  }

  const event = body.event;
  if (!event || typeof event !== "object") {
    return json(400, { error: "missing_event" });
  }

  const eventType = (event.type ?? "").toUpperCase();
  const appUserId = event.app_user_id ?? "";
  const reviewerIds = parseReviewerIds(Deno.env.get("REVIEWER_APP_USER_IDS"));

  const nowMs = Date.now();
  // イベント発生時刻 (冪等の後勝ち防止に使う)。無い場合は受信時刻で代替。
  const eventTsMs = typeof event.event_timestamp_ms === "number"
    ? event.event_timestamp_ms
    : nowMs;
  const eventTsIso = new Date(eventTsMs).toISOString();

  const client = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // 🔴 TRANSFER は app_user_id・期限・商品 ID が入らず、新旧の ID だけが別の欄で運ばれる。
  //   機種変更やアプリの入れ直しでユーザー ID が変わったあと「購入を復元」を押すと、
  //   RevenueCat は購入を新しい ID へ移し、この通知を送ってくる。
  //   専用の処理（移した先を実際の状態で書く / 移した元を外す）へ回す。
  if (eventType === "TRANSFER") {
    try {
      const rawKey = Deno.env.get("REVENUECAT_SECRET_API_KEY");
      const rcApiKey = rawKey && rawKey.trim().length > 0 ? rawKey.trim() : null;
      return await handleTransfer(client, event, {
        nowMs,
        eventTsMs,
        eventTsIso,
        reviewerIds,
        rcApiKey,
      });
    } catch (e) {
      logError("unhandled_exception", {
        eventType,
        error: e instanceof Error ? e.message : "unknown",
      });
      return json(500, { error: "internal_error" });
    }
  }

  // app_user_id が空のイベント (テストイベント等) は受理だけして握る (200)。
  if (appUserId.length === 0) {
    logInfo("event_without_app_user_id", { eventType });
    return json(200, { ok: true, skipped: "no_app_user_id" });
  }

  const isReviewer = reviewerIds.has(appUserId);

  // --- premium 有効性の判定 ---
  // 1) このイベントが entitlement `premium` に関係するか (entitlement_ids にあるか、
  //    もしくは情報が無い古いペイロードは種別だけで判定)。
  // 2) 失効時刻 (expiration_at_ms) が未来か。
  // 3) 種別が分からず、期限も入っていないイベントは何も書かない（entitlement_logic.ts）。
  const entitlementIds = event.entitlement_ids ?? [];
  const touchesPremium = entitlementIds.length === 0 ||
    entitlementIds.includes(ENTITLEMENT_PREMIUM);
  const expirationMs = typeof event.expiration_at_ms === "number"
    ? event.expiration_at_ms
    : null;

  const decision = decideEntitlement({
    eventType,
    isReviewer,
    touchesPremium,
    expirationMs,
    nowMs,
  });
  if (decision.action === "skip") {
    logInfo("event_without_entitlement_info", {
      eventType,
      reason: decision.reason,
    });
    return json(200, { ok: true, skipped: decision.reason });
  }
  const isPremium = decision.isPremium;
  const expiresAtIso = decision.expiresAtIso;

  // --- app_user_id が Supabase user_id (UUID) でない場合の保護 (§7) ---
  // 匿名 (logIn 前) のイベントだと app_user_id が RevenueCat 匿名 ID ($RCAnonymousID:...)
  // のことがある。その場合 entitlements の PK (user_id uuid) には使えないため、
  // クラッシュさせず受理だけする (後で logIn 後のイベントで是正される)。
  if (!UUID_RE.test(appUserId)) {
    logInfo("non_uuid_app_user_id", { eventType });
    return json(200, { ok: true, skipped: "non_uuid_app_user_id" });
  }

  try {
    // --- 冪等: 既存行の last_synced_at と比較し、古いイベントは反映しない (§4) ---
    // RevenueCat はイベントを再送・順序前後しうる。event_timestamp が既存より古ければ
    // 状態を巻き戻さない (後勝ちにしない)。同値は再適用しても結果同一なので許容。
    const { data: existing, error: selErr } = await client
      .from("entitlements")
      .select("last_synced_at")
      .eq("user_id", appUserId)
      .maybeSingle();

    if (selErr) {
      // auth.users に無い user_id への参照などで FK 前に select は通る想定。
      // select 失敗はサーバー側障害として 500 (RevenueCat に再送させる)。
      logError("select_failed", { code: selErr.code });
      return json(500, { error: "select_failed" });
    }

    if (isRowNewerThanEvent(existing?.last_synced_at as string | null | undefined, eventTsMs)) {
      // 既存の方が新しい = 古いイベントの再送。状態を壊さないため反映しない。
      logInfo("stale_event_ignored", { eventType });
      return json(200, { ok: true, skipped: "stale_event" });
    }

    // --- entitlements upsert (service_role が RLS をバイパス) ---
    // last_synced_at にはイベント発生時刻を入れる (受信時刻ではなく) ことで、
    // 次回以降の冪等比較が「イベントの新しさ」を正しく表すようにする。
    const { error: upsertErr } = await client
      .from("entitlements")
      .upsert(
        {
          user_id: appUserId,
          is_premium: isPremium,
          rc_app_user_id: appUserId,
          product_id: event.product_id ?? null,
          expires_at: expiresAtIso,
          last_synced_at: eventTsIso,
        },
        { onConflict: "user_id" },
      );

    if (upsertErr) {
      // FK 違反 (auth.users に存在しない user_id) 等。23503 = foreign_key_violation。
      if (upsertErr.code === "23503") {
        // user は将来 auth に現れる可能性 (是正余地)。再送不要なので 200 で握る。
        logInfo("user_not_in_auth", { eventType });
        return json(200, { ok: true, skipped: "user_not_found" });
      }
      logError("upsert_failed", { code: upsertErr.code });
      return json(500, { error: "upsert_failed" });
    }

    logInfo("entitlement_synced", { eventType, isPremium, isReviewer });
    return json(200, { ok: true });
  } catch (e) {
    // 想定外例外でも entitlements を壊さない。500 で RevenueCat に再送を促す。
    logError("unhandled_exception", {
      error: e instanceof Error ? e.message : "unknown",
    });
    return json(500, { error: "internal_error" });
  }
});
