// ============================================================================
// RevenueCat Webhook の DB 書き込みの段取り（TRANSFER / TEST の修復）
// ----------------------------------------------------------------------------
// supabase-js・Deno.env・Deno.serve に触れない。DB と RevenueCat への問い合わせは
// 引数で受け取る（index.ts が本物を、entitlement_sync_test.ts が偽物を渡す）。
// ============================================================================

import {
  carryOverFromSources,
  deactivatedSourcePatch,
  type EntitlementRow,
  type EntitlementState,
  isRowNewerThanEvent,
  pickUuids,
} from "./entitlement_logic.ts";

/** DB の失敗（PostgREST のエラーコードだけを持つ）。 */
export type DbError = { code: string | null };

export type RowsResult =
  | { rows: EntitlementRow[]; error: null }
  | { rows: null; error: DbError };

/** 移した先に書く行。 */
export type UpsertRow = {
  user_id: string;
  is_premium: boolean;
  rc_app_user_id: string;
  product_id: string | null;
  expires_at: string | null;
  last_synced_at: string;
};

/** 既にある行の更新。premium_since は「空にする」ときだけ入れる（それ以外はトリガー任せ）。 */
export type UpdatePatch = {
  is_premium: boolean;
  product_id?: string | null;
  expires_at: string | null;
  last_synced_at: string;
  premium_since?: null;
};

/** entitlements への読み書き。どれも失敗は error で返す（例外にしない）。 */
export interface EntitlementsDb {
  selectByUserIds(ids: string[]): Promise<RowsResult>;
  /** is_premium = true かつ expires_at が空の行を、last_synced_at の古い順に limit 件。 */
  selectUnlimitedPremium(limit: number): Promise<RowsResult>;
  upsert(row: UpsertRow): Promise<{ error: DbError | null }>;
  update(userId: string, patch: UpdatePatch): Promise<{ error: DbError | null }>;
}

export interface Logger {
  info(message: string, meta?: Record<string, unknown>): void;
  error(message: string, meta?: Record<string, unknown>): void;
}

/** RevenueCat に実際の状態を問い合わせる。失敗は null。 */
export type FetchPremiumState = (
  appUserId: string,
) => Promise<EntitlementState | null>;

export interface SyncDeps {
  db: EntitlementsDb;
  /** REVENUECAT_SECRET_API_KEY が未設定なら null。 */
  fetchPremiumState: FetchPremiumState | null;
  log: Logger;
}

export interface SyncContext {
  nowMs: number;
  eventTsMs: number;
  eventTsIso: string;
  reviewerIds: ReadonlySet<string>;
}

/** index.ts が Response に変える結果。 */
export type SyncResult = { status: number; body: Record<string, unknown> };

/** TRANSFER の通知のうち、使う欄だけ。 */
export type TransferEvent = {
  transferred_from?: unknown;
  transferred_to?: unknown;
};

/**
 * TRANSFER（購入を別の ID へ移した）を反映する。
 *
 * 順序は「移した先をすべて確かめる → 移した先を書く → 移した元を外す」。
 * 途中で失敗して RevenueCat が再送しても同じ結果になるように:
 *   * 移した先のどれかの状態が分からなければ、何も書かずに 500 を返す
 *     （再送のときに移した元の行が残っていて、引き継ぎに使えるように）。
 *   * 移した先は、同じ時刻の通知で書き済みなら書き直さない。
 *   * 移した元を外すのは何度やっても同じ。
 */
export async function handleTransfer(
  deps: SyncDeps,
  event: TransferEvent,
  ctx: SyncContext,
): Promise<SyncResult> {
  const { db, fetchPremiumState, log } = deps;
  const toIds = pickUuids(event.transferred_to);
  // 同じ ID が両方に入っていたら「先」として扱う（外さない）。
  const fromIds = pickUuids(event.transferred_from).filter((id) =>
    !toIds.includes(id)
  );

  if (toIds.length === 0 && fromIds.length === 0) {
    // 匿名 ID どうしの移動など。entitlements の主キー（uuid）にできないので受理だけする。
    log.info("transfer_without_uuid");
    return { status: 200, body: { ok: true, skipped: "no_uuid_in_transfer" } };
  }

  // --- 1) 移した元・先の行を読む（引き継ぐ材料 / 外す対象 / 書き済みかどうか） ---
  const selected = await db.selectByUserIds([...fromIds, ...toIds]);
  if (selected.error !== null) {
    log.error("transfer_select_failed", { code: selected.error.code });
    return { status: 500, body: { error: "select_failed" } };
  }
  const rowsById = new Map<string, EntitlementRow>();
  for (const row of selected.rows) rowsById.set(row.user_id, row);
  const sourceRows = fromIds
    .map((id) => rowsById.get(id))
    .filter((row): row is EntitlementRow => row !== undefined);

  // --- 2) 移した先の状態を決める（まだ何も書かない） ---
  const plans: { toId: string; state: EntitlementState; basis: string }[] = [];
  let targetsAlreadyApplied = 0;
  for (const toId of toIds) {
    // 既にこの通知（または、より新しい通知）で書かれている → 書き直さない。
    if (isRowNewerThanEvent(rowsById.get(toId)?.last_synced_at, ctx.eventTsMs, true)) {
      log.info("transfer_target_already_applied");
      targetsAlreadyApplied += 1;
      continue;
    }

    let state: EntitlementState | null = null;
    let basis = "";
    if (ctx.reviewerIds.has(toId)) {
      state = { isPremium: true, expiresAtIso: null, productId: null };
      basis = "reviewer";
    }
    if (state === null && fetchPremiumState !== null) {
      state = await fetchPremiumState(toId);
      if (state !== null) basis = "revenuecat_api";
    }
    if (state === null) {
      state = carryOverFromSources(sourceRows, ctx.nowMs);
      if (state !== null) basis = "source_row";
    }
    if (state === null) {
      // 分からない。期限なしの加入中は作らない。移した元にも触らずに 500 を返し、
      // RevenueCat に再送させる（再送は約 80 分のあいだに 5 回。失敗はダッシュボードに残る）。
      if (fetchPremiumState === null) {
        log.error("transfer_target_unverified_no_api_key", {
          hint: "REVENUECAT_SECRET_API_KEY が未設定で、移した元の行にも期限が無い",
        });
      } else {
        log.error("transfer_target_unverified_retry");
      }
      return { status: 500, body: { error: "transfer_unverified" } };
    }
    plans.push({ toId, state, basis });
  }

  // --- 3) 移した先を書く ---
  let targetsWritten = 0;
  let targetsNotInAuth = 0;
  for (const { toId, state, basis } of plans) {
    const { error } = await db.upsert({
      user_id: toId,
      is_premium: state.isPremium,
      rc_app_user_id: toId,
      product_id: state.productId,
      expires_at: state.expiresAtIso,
      last_synced_at: ctx.eventTsIso,
    });
    if (error !== null) {
      if (error.code === "23503") {
        // auth.users に居ない ID（退会済みなど）。再送しても変わらないので進める。
        log.info("transfer_target_not_in_auth");
        targetsNotInAuth += 1;
        continue;
      }
      log.error("transfer_upsert_target_failed", { code: error.code });
      return { status: 500, body: { error: "upsert_failed" } };
    }
    targetsWritten += 1;
    log.info("transfer_target_synced", { basis, isPremium: state.isPremium });
  }

  // --- 4) 移した元を外す ---
  let sourcesUpdated = 0;
  for (const row of sourceRows) {
    if (ctx.reviewerIds.has(row.user_id)) continue; // 審査用アカウントは外さない
    // この通知より新しい通知で書かれた行は巻き戻さない（移したあとに入り直した等）。
    if (isRowNewerThanEvent(row.last_synced_at, ctx.eventTsMs)) {
      log.info("transfer_source_newer_ignored");
      continue;
    }

    // RevenueCat に問い合わせられたら、その実際の状態を書く（移した元が別の購入を
    // 自分で持っている場合に、まちがって外さない。そのときは premium_since に触らない）。
    // 問い合わせられない・加入していないなら外す（premium_since も空にする）。
    const state = fetchPremiumState !== null
      ? await fetchPremiumState(row.user_id)
      : null;
    const patch: UpdatePatch = state !== null && state.isPremium
      ? {
        is_premium: true,
        product_id: state.productId,
        expires_at: state.expiresAtIso,
        last_synced_at: ctx.eventTsIso,
      }
      : deactivatedSourcePatch(row.expires_at, ctx.eventTsMs, ctx.eventTsIso);

    const { error } = await db.update(row.user_id, patch);
    if (error !== null) {
      log.error("transfer_update_source_failed", { code: error.code });
      return { status: 500, body: { error: "update_failed" } };
    }
    sourcesUpdated += 1;
    log.info("transfer_source_synced", { isPremium: patch.is_premium });
  }

  return {
    status: 200,
    body: {
      ok: true,
      transfer: {
        targetsWritten,
        targetsAlreadyApplied,
        targetsNotInAuth,
        sourcesUpdated,
      },
    },
  };
}

/** TEST の修復で、1回に RevenueCat へ問い合わせる行の上限。 */
export const RECONCILE_BATCH = 25;
/** TEST の修復の持ち時間。RevenueCat は応答を 60 秒で切るので、残りは問い合わせ1回ぶん＋α。 */
export const RECONCILE_TIME_BUDGET_MS = 40_000;

export interface ReconcileDeps extends SyncDeps {
  /** 経過時間を測る時計（ms）。テストでは進め方を決められる。 */
  clock: () => number;
}

/**
 * 期限なしの加入中の行（審査用を除く）を、RevenueCat の実際の状態に直す。
 * ダッシュボードの「テストイベントを送る」（type = TEST）で動く一回きりの修復。
 *
 * 背景: 以前の版は TRANSFER の移した先を is_premium=true・期限なしで書き、移した元を
 *   外していなかった。そのため、審査用でないのにずっと加入中の行が残りうる。
 *
 * 1回に見るのは古い順に最大 RECONCILE_BATCH 行。残っていれば、もう一度押せば続きを見る
 * （直した行は期限つき・未加入になるので、次は選ばれない）。
 * 応答とログには件数だけを出す（ID は出さない）。
 */
export async function reconcileUnlimited(
  deps: ReconcileDeps,
  ctx: SyncContext,
): Promise<SyncResult> {
  const { db, fetchPremiumState, log, clock } = deps;
  const startedAt = clock();

  // 審査用の行で枠が埋まらないように、その数だけ多めに読む。
  const selected = await db.selectUnlimitedPremium(
    RECONCILE_BATCH + ctx.reviewerIds.size,
  );
  if (selected.error !== null) {
    log.error("reconcile_select_failed", { code: selected.error.code });
    return { status: 500, body: { error: "select_failed" } };
  }
  const reviewerRows = selected.rows.filter((r) => ctx.reviewerIds.has(r.user_id)).length;
  const targets = selected.rows
    .filter((r) => !ctx.reviewerIds.has(r.user_id))
    .slice(0, RECONCILE_BATCH);

  if (fetchPremiumState === null) {
    log.error("reconcile_skipped_no_api_key", {
      unlimitedRows: targets.length,
      hint: "REVENUECAT_SECRET_API_KEY を設定してから、もう一度テストイベントを送る",
    });
    return {
      status: 200,
      body: {
        ok: true,
        test: true,
        reconcile: { skipped: "no_api_key", unlimitedRows: targets.length },
      },
    };
  }

  let checked = 0;
  let fixedWithExpiry = 0;
  let deactivated = 0;
  let stillUnlimited = 0;
  let failed = 0;
  let notChecked = 0;
  for (let i = 0; i < targets.length; i++) {
    if (clock() - startedAt > RECONCILE_TIME_BUDGET_MS) {
      notChecked = targets.length - i;
      break;
    }
    const row = targets[i];
    // ここで渡すのは Webhook が書いた行の ID なので、RevenueCat 側に顧客が居る
    // （居ない ID を渡すと顧客が新しく作られる API なので、ほかの ID は渡さない）。
    const state = await fetchPremiumState(row.user_id);
    checked += 1;
    if (state === null) {
      failed += 1;
      continue;
    }

    let patch: UpdatePatch;
    if (state.isPremium && state.expiresAtIso !== null) {
      // 加入中（期限つき）。premium_since は触らない（加入は続いている）。
      patch = {
        is_premium: true,
        product_id: state.productId ?? row.product_id,
        expires_at: state.expiresAtIso,
        last_synced_at: ctx.eventTsIso,
      };
    } else if (state.isPremium) {
      // RevenueCat でも期限なし（ダッシュボードからの付与など）。そのまま残す。
      stillUnlimited += 1;
      continue;
    } else {
      // 加入していない。外して premium_since も空にする。
      patch = {
        is_premium: false,
        expires_at: ctx.eventTsIso,
        last_synced_at: ctx.eventTsIso,
        premium_since: null,
      };
    }

    const { error } = await db.update(row.user_id, patch);
    if (error !== null) {
      log.error("reconcile_update_failed", { code: error.code });
      return { status: 500, body: { error: "update_failed" } };
    }
    if (patch.is_premium) fixedWithExpiry += 1;
    else deactivated += 1;
  }

  const reconcile = {
    checked,
    fixedWithExpiry,
    deactivated,
    stillUnlimited,
    failed,
    notChecked,
    reviewerRows,
  };
  log.info("reconcile_done", reconcile);
  return { status: 200, body: { ok: true, test: true, reconcile } };
}
