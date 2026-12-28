// entitlement_sync.ts の単体テスト（DB は Map の偽物、RevenueCat は差し替えの関数）。
//   deno test supabase/functions/revenuecat-webhook/
// ネットワーク・タイマー・Deno.env は使わない。

import { assertEquals } from "jsr:@std/assert@1";

import type { EntitlementRow, EntitlementState } from "./entitlement_logic.ts";
import {
  type DbError,
  type EntitlementsDb,
  type FetchPremiumState,
  handleTransfer,
  type Logger,
  RECONCILE_BATCH,
  reconcileUnlimited,
  type RowsResult,
  type SyncContext,
  type UpdatePatch,
  type UpsertRow,
} from "./entitlement_sync.ts";

const A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const B = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const C = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const D = "dddddddd-dddd-4ddd-8ddd-dddddddddddd";
const E = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee";
const R = "99999999-9999-4999-8999-999999999999"; // 審査用

const T1 = Date.parse("2026-12-07T00:00:00Z");
const T2 = Date.parse("2026-12-07T01:00:00Z");
const T3 = Date.parse("2026-12-07T02:00:00Z");
const FUTURE_ISO = "2027-01-07T00:00:00.000Z";
const PAST_SYNC = "2026-12-01T00:00:00.000Z";
// 偽のトリガーが premium_since に入れる値（0020 のトリガーの代わり）。
const TRIGGER_NOW = "TRIGGER_NOW";

type FakeRow = EntitlementRow & {
  rc_app_user_id: string | null;
  premium_since: string | null;
};

type Write =
  | { kind: "upsert"; userId: string; row: UpsertRow }
  | { kind: "update"; userId: string; patch: UpdatePatch };

/** entitlements の偽物。書き込みを記録し、premium_since のトリガーを簡単に真似る。 */
class FakeDb implements EntitlementsDb {
  rows = new Map<string, FakeRow>();
  writes: Write[] = [];
  /** upsert でこのコードを返す ID（auth.users に居ない ID の再現）。 */
  upsertErrors = new Map<string, string>();

  put(row: Partial<FakeRow> & { user_id: string }): void {
    this.rows.set(row.user_id, {
      is_premium: true,
      expires_at: FUTURE_ISO,
      product_id: "moffy_premium_monthly",
      last_synced_at: PAST_SYNC,
      rc_app_user_id: row.user_id,
      premium_since: "2026-11-01T00:00:00.000Z",
      ...row,
    });
  }

  get(id: string): FakeRow | undefined {
    const row = this.rows.get(id);
    return row === undefined ? undefined : { ...row };
  }

  // 加入中になった行で premium_since が空なら、トリガーの代わりに埋める。
  private applyTrigger(row: FakeRow): FakeRow {
    if (row.is_premium && row.premium_since === null) {
      return { ...row, premium_since: TRIGGER_NOW };
    }
    return row;
  }

  selectByUserIds(ids: string[]): Promise<RowsResult> {
    const rows: EntitlementRow[] = [];
    for (const id of ids) {
      const row = this.get(id);
      if (row !== undefined) rows.push(row);
    }
    return Promise.resolve({ rows, error: null });
  }

  selectUnlimitedPremium(limit: number): Promise<RowsResult> {
    const rows = [...this.rows.values()]
      .filter((r) => r.is_premium === true && r.expires_at === null)
      .sort((x, y) => (x.last_synced_at ?? "").localeCompare(y.last_synced_at ?? ""))
      .slice(0, limit)
      .map((r) => ({ ...r }));
    return Promise.resolve({ rows, error: null });
  }

  upsert(row: UpsertRow): Promise<{ error: DbError | null }> {
    const code = this.upsertErrors.get(row.user_id);
    if (code !== undefined) return Promise.resolve({ error: { code } });
    this.writes.push({ kind: "upsert", userId: row.user_id, row });
    const old = this.rows.get(row.user_id);
    this.rows.set(
      row.user_id,
      this.applyTrigger({ premium_since: old?.premium_since ?? null, ...row }),
    );
    return Promise.resolve({ error: null });
  }

  update(userId: string, patch: UpdatePatch): Promise<{ error: DbError | null }> {
    this.writes.push({ kind: "update", userId, patch });
    const old = this.rows.get(userId);
    if (old !== undefined) {
      this.rows.set(userId, this.applyTrigger({ ...old, ...patch }));
    }
    return Promise.resolve({ error: null });
  }
}

/** RevenueCat の偽物。答えを ID ごとに決める（無い ID は失敗 = null）。 */
function fakeRc(answers: Record<string, EntitlementState | null>): {
  fetch: FetchPremiumState;
  asked: string[];
} {
  const asked: string[] = [];
  return {
    asked,
    fetch: (id: string) => {
      asked.push(id);
      return Promise.resolve(id in answers ? answers[id] : null);
    },
  };
}

function silentLog(): Logger & { errors: string[] } {
  const errors: string[] = [];
  return {
    errors,
    info: () => {},
    error: (message: string) => {
      errors.push(message);
    },
  };
}

function ctxAt(ms: number, reviewerIds: string[] = []): SyncContext {
  return {
    nowMs: ms,
    eventTsMs: ms,
    eventTsIso: new Date(ms).toISOString(),
    reviewerIds: new Set(reviewerIds),
  };
}

const premium = (expiresAtIso: string | null): EntitlementState => ({
  isPremium: true,
  expiresAtIso,
  productId: "moffy_premium_annual",
});
const notPremium: EntitlementState = {
  isPremium: false,
  expiresAtIso: null,
  productId: null,
};

// ---------------------------------------------------------------------------
// handleTransfer
// ---------------------------------------------------------------------------
Deno.test("TRANSFER: 移した先は RevenueCat の期限で書き、移した元は外して premium_since を空にする", async () => {
  const db = new FakeDb();
  db.put({ user_id: A });
  const rc = fakeRc({ [B]: premium(FUTURE_ISO), [A]: notPremium });
  const res = await handleTransfer(
    { db, fetchPremiumState: rc.fetch, log: silentLog() },
    { transferred_from: [A], transferred_to: [B] },
    ctxAt(T1),
  );
  assertEquals(res.status, 200);
  assertEquals(db.get(B)?.is_premium, true);
  assertEquals(db.get(B)?.expires_at, FUTURE_ISO);
  assertEquals(db.get(B)?.product_id, "moffy_premium_annual");
  assertEquals(db.get(B)?.last_synced_at, new Date(T1).toISOString());
  assertEquals(db.writes[1], {
    kind: "update",
    userId: A,
    patch: {
      is_premium: false,
      // もとの期限（未来）と通知の時刻の早いほう。
      expires_at: new Date(T1).toISOString(),
      last_synced_at: new Date(T1).toISOString(),
      premium_since: null,
    },
  });
  assertEquals(db.get(A)?.premium_since, null);
});

Deno.test("TRANSFER: 移した元が RevenueCat でまだ加入中なら、加入中のままで premium_since に触らない", async () => {
  const db = new FakeDb();
  db.put({ user_id: A, premium_since: "2026-10-01T00:00:00.000Z" });
  const rc = fakeRc({ [B]: premium(FUTURE_ISO), [A]: premium("2027-02-01T00:00:00.000Z") });
  const res = await handleTransfer(
    { db, fetchPremiumState: rc.fetch, log: silentLog() },
    { transferred_from: [A], transferred_to: [B] },
    ctxAt(T1),
  );
  assertEquals(res.status, 200);
  const upd = db.writes.find((w) => w.kind === "update" && w.userId === A);
  assertEquals(upd?.kind, "update");
  if (upd?.kind === "update") {
    assertEquals(upd.patch.is_premium, true);
    assertEquals(upd.patch.expires_at, "2027-02-01T00:00:00.000Z");
    assertEquals("premium_since" in upd.patch, false);
  }
  assertEquals(db.get(A)?.premium_since, "2026-10-01T00:00:00.000Z");
});

Deno.test("TRANSFER: キーが無くても、移した元に期限があれば同じ期限で引き継ぎ、移した元を外す", async () => {
  const db = new FakeDb();
  db.put({ user_id: A, expires_at: FUTURE_ISO });
  const log = silentLog();
  const res = await handleTransfer(
    { db, fetchPremiumState: null, log },
    { transferred_from: [A], transferred_to: [B] },
    ctxAt(T1),
  );
  assertEquals(res.status, 200);
  assertEquals(db.get(B)?.is_premium, true);
  assertEquals(db.get(B)?.expires_at, FUTURE_ISO);
  assertEquals(db.get(A)?.is_premium, false);
  assertEquals(db.get(A)?.premium_since, null);
  assertEquals(log.errors, []);
});

Deno.test("TRANSFER: キーが無く引き継ぐ材料も無ければ 500。どの行にも書かない", async () => {
  const db = new FakeDb();
  db.put({ user_id: A, expires_at: null }); // 以前の版が書いた期限なしの行
  const log = silentLog();
  const res = await handleTransfer(
    { db, fetchPremiumState: null, log },
    { transferred_from: [A], transferred_to: [B] },
    ctxAt(T1),
  );
  assertEquals(res, { status: 500, body: { error: "transfer_unverified" } });
  assertEquals(db.writes, []);
  assertEquals(db.get(B), undefined);
  assertEquals(log.errors, ["transfer_target_unverified_no_api_key"]);
});

Deno.test("TRANSFER: キーがあっても移した先の問い合わせに失敗し材料も無ければ 500。移した元に触らない", async () => {
  const db = new FakeDb();
  db.put({ user_id: A, expires_at: null });
  const before = db.get(A);
  const rc = fakeRc({ [A]: notPremium }); // B は失敗
  const res = await handleTransfer(
    { db, fetchPremiumState: rc.fetch, log: silentLog() },
    { transferred_from: [A], transferred_to: [B] },
    ctxAt(T1),
  );
  assertEquals(res.status, 500);
  assertEquals(db.writes, []);
  assertEquals(db.get(A), before);
  assertEquals(rc.asked, [B]); // 移した元には問い合わせてもいない
});

Deno.test("TRANSFER: 移した先が分からなければ、ほかの移した先も書かずに 500（再送で揃えて書く）", async () => {
  const db = new FakeDb();
  db.put({ user_id: A, expires_at: null });
  const rc = fakeRc({ [B]: premium(FUTURE_ISO) }); // C は失敗
  const res = await handleTransfer(
    { db, fetchPremiumState: rc.fetch, log: silentLog() },
    { transferred_from: [A], transferred_to: [B, C] },
    ctxAt(T1),
  );
  assertEquals(res.status, 500);
  assertEquals(db.writes, []);
});

Deno.test("TRANSFER: 成功したあと同じ通知が再送されても、状態は変わらない", async () => {
  const db = new FakeDb();
  db.put({ user_id: A });
  const rc = fakeRc({ [B]: premium(FUTURE_ISO), [A]: notPremium });
  const deps = { db, fetchPremiumState: rc.fetch, log: silentLog() };
  const event = { transferred_from: [A], transferred_to: [B] };
  assertEquals((await handleTransfer(deps, event, ctxAt(T1))).status, 200);
  const afterFirst = new Map([...db.rows].map(([k, v]) => [k, { ...v }]));

  const res = await handleTransfer(deps, event, ctxAt(T1));
  assertEquals(res.status, 200);
  assertEquals(
    (res.body.transfer as Record<string, number>).targetsAlreadyApplied,
    1,
  );
  assertEquals((res.body.transfer as Record<string, number>).targetsWritten, 0);
  assertEquals(db.rows, afterFirst);
});

Deno.test("TRANSFER: 審査用の移した先は期限なしの加入中、審査用の移した元は外さない", async () => {
  const db = new FakeDb();
  db.put({ user_id: R, expires_at: null });
  db.put({ user_id: A });
  const rc = fakeRc({ [A]: notPremium, [B]: premium(FUTURE_ISO) });
  const deps = { db, fetchPremiumState: rc.fetch, log: silentLog() };

  // 審査用へ移す。
  let res = await handleTransfer(deps, { transferred_from: [A], transferred_to: [R] }, ctxAt(T1, [R]));
  assertEquals(res.status, 200);
  assertEquals(db.get(R)?.is_premium, true);
  assertEquals(db.get(R)?.expires_at, null);
  assertEquals(rc.asked.includes(R), false); // 審査用は問い合わせない

  // 審査用から移す。
  res = await handleTransfer(deps, { transferred_from: [R], transferred_to: [B] }, ctxAt(T2, [R]));
  assertEquals(res.status, 200);
  assertEquals(db.get(R)?.is_premium, true);
  assertEquals(db.writes.some((w) => w.kind === "update" && w.userId === R), false);
});

Deno.test("TRANSFER: A→B のあと B→A。どちらの後も加入中は片方だけで、外れた側は premium_since が空", async () => {
  const db = new FakeDb();
  db.put({ user_id: A });
  const answers: Record<string, EntitlementState | null> = {
    [B]: premium(FUTURE_ISO),
    [A]: notPremium,
  };
  const rc = fakeRc(answers);
  const deps = { db, fetchPremiumState: rc.fetch, log: silentLog() };

  assertEquals((await handleTransfer(deps, { transferred_from: [A], transferred_to: [B] }, ctxAt(T1))).status, 200);
  assertEquals(db.get(A)?.is_premium, false);
  assertEquals(db.get(A)?.premium_since, null);
  assertEquals(db.get(B)?.is_premium, true);
  assertEquals(db.get(B)?.premium_since, TRIGGER_NOW);

  answers[A] = premium(FUTURE_ISO);
  answers[B] = notPremium;
  assertEquals((await handleTransfer(deps, { transferred_from: [B], transferred_to: [A] }, ctxAt(T2))).status, 200);
  assertEquals(db.get(A)?.is_premium, true);
  assertEquals(db.get(A)?.premium_since, TRIGGER_NOW); // 続きではなく入り直し
  assertEquals(db.get(B)?.is_premium, false);
  assertEquals(db.get(B)?.premium_since, null);
});

Deno.test("TRANSFER: 移した先が auth.users に居なければ（23503）飛ばして 200", async () => {
  const db = new FakeDb();
  db.put({ user_id: A });
  db.upsertErrors.set(B, "23503");
  const rc = fakeRc({ [B]: premium(FUTURE_ISO), [A]: notPremium });
  const res = await handleTransfer(
    { db, fetchPremiumState: rc.fetch, log: silentLog() },
    { transferred_from: [A], transferred_to: [B] },
    ctxAt(T1),
  );
  assertEquals(res.status, 200);
  assertEquals((res.body.transfer as Record<string, number>).targetsNotInAuth, 1);
  assertEquals(db.get(B), undefined);
  assertEquals(db.get(A)?.is_premium, false);
});

Deno.test("TRANSFER: この通知より新しい通知で書かれた移した元は巻き戻さない", async () => {
  const db = new FakeDb();
  db.put({ user_id: A, last_synced_at: new Date(T3).toISOString() });
  const rc = fakeRc({ [B]: premium(FUTURE_ISO), [A]: notPremium });
  const res = await handleTransfer(
    { db, fetchPremiumState: rc.fetch, log: silentLog() },
    { transferred_from: [A], transferred_to: [B] },
    ctxAt(T1),
  );
  assertEquals(res.status, 200);
  assertEquals(db.get(A)?.is_premium, true);
});

Deno.test("TRANSFER: UUID が1つも無ければ受理だけ", async () => {
  const db = new FakeDb();
  const res = await handleTransfer(
    { db, fetchPremiumState: null, log: silentLog() },
    { transferred_from: ["$RCAnonymousID:x"], transferred_to: ["$RCAnonymousID:y"] },
    ctxAt(T1),
  );
  assertEquals(res, { status: 200, body: { ok: true, skipped: "no_uuid_in_transfer" } });
});

// ---------------------------------------------------------------------------
// reconcileUnlimited（TEST イベントでの修復）
// ---------------------------------------------------------------------------
function unlimitedDb(): FakeDb {
  const db = new FakeDb();
  db.put({ user_id: R, expires_at: null, last_synced_at: "2026-01-01T00:00:00.000Z" });
  db.put({ user_id: A, expires_at: null, last_synced_at: "2026-02-01T00:00:00.000Z" });
  db.put({ user_id: B, expires_at: null, last_synced_at: "2026-03-01T00:00:00.000Z" });
  db.put({ user_id: C, expires_at: null, last_synced_at: "2026-04-01T00:00:00.000Z" });
  db.put({ user_id: D, expires_at: null, last_synced_at: "2026-05-01T00:00:00.000Z" });
  db.put({ user_id: E }); // 期限つき。選ばれない
  return db;
}

Deno.test("修復: 行ごとに RevenueCat の状態へ直し、件数を返す", async () => {
  const db = unlimitedDb();
  const rc = fakeRc({
    [A]: premium(FUTURE_ISO), // 期限つきの加入中
    [B]: notPremium, // 未加入
    [C]: premium(null), // RevenueCat でも期限なし
    // D は問い合わせ失敗
  });
  const res = await reconcileUnlimited(
    { db, fetchPremiumState: rc.fetch, log: silentLog(), clock: () => 0 },
    ctxAt(T1, [R]),
  );
  assertEquals(res, {
    status: 200,
    body: {
      ok: true,
      test: true,
      reconcile: {
        checked: 4,
        fixedWithExpiry: 1,
        deactivated: 1,
        stillUnlimited: 1,
        failed: 1,
        notChecked: 0,
        reviewerRows: 1,
      },
    },
  });
  const iso = new Date(T1).toISOString();
  assertEquals(db.writes, [
    {
      kind: "update",
      userId: A,
      patch: {
        is_premium: true,
        product_id: "moffy_premium_annual",
        expires_at: FUTURE_ISO,
        last_synced_at: iso,
      },
    },
    {
      kind: "update",
      userId: B,
      patch: { is_premium: false, expires_at: iso, last_synced_at: iso, premium_since: null },
    },
  ]);
  assertEquals(rc.asked.includes(R), false);
  assertEquals(rc.asked.includes(E), false);
  assertEquals(db.get(A)?.premium_since, "2026-11-01T00:00:00.000Z");
  assertEquals(db.get(B)?.premium_since, null);
});

Deno.test("修復: RevenueCat が商品 ID を返さなければ、行の商品 ID を残す", async () => {
  const db = new FakeDb();
  db.put({ user_id: A, expires_at: null, product_id: "moffy_premium_monthly" });
  const rc = fakeRc({ [A]: { isPremium: true, expiresAtIso: FUTURE_ISO, productId: null } });
  await reconcileUnlimited(
    { db, fetchPremiumState: rc.fetch, log: silentLog(), clock: () => 0 },
    ctxAt(T1),
  );
  assertEquals(db.get(A)?.product_id, "moffy_premium_monthly");
  assertEquals(db.get(A)?.expires_at, FUTURE_ISO);
});

Deno.test("修復: キーが無ければ何もせず、見つかった行数だけ返す", async () => {
  const db = unlimitedDb();
  const log = silentLog();
  const res = await reconcileUnlimited(
    { db, fetchPremiumState: null, log, clock: () => 0 },
    ctxAt(T1, [R]),
  );
  assertEquals(res, {
    status: 200,
    body: {
      ok: true,
      test: true,
      reconcile: { skipped: "no_api_key", unlimitedRows: 4 },
    },
  });
  assertEquals(db.writes, []);
  assertEquals(log.errors, ["reconcile_skipped_no_api_key"]);
});

Deno.test("修復: 持ち時間を過ぎたら打ち切り、見なかった行数を返す", async () => {
  const db = unlimitedDb();
  const rc = fakeRc({ [A]: notPremium, [B]: notPremium, [C]: notPremium, [D]: notPremium });
  // 呼ばれるたびに 15 秒進む時計（開始 0 → 15 → 30 → 45 秒）。
  let t = -15_000;
  const clock = () => (t += 15_000);
  const res = await reconcileUnlimited(
    { db, fetchPremiumState: rc.fetch, log: silentLog(), clock },
    ctxAt(T1, [R]),
  );
  assertEquals(res.status, 200);
  const r = res.body.reconcile as Record<string, number>;
  assertEquals(r.checked, 2);
  assertEquals(r.deactivated, 2);
  assertEquals(r.notChecked, 2);
  assertEquals(db.writes.length, 2);
});

Deno.test("修復: 1回に見るのは審査用を除いて最大 RECONCILE_BATCH 行", async () => {
  const db = new FakeDb();
  db.put({ user_id: R, expires_at: null, last_synced_at: "2026-01-01T00:00:00.000Z" });
  for (let i = 0; i < RECONCILE_BATCH + 5; i++) {
    const hex = i.toString(16).padStart(12, "0");
    db.put({
      user_id: `00000000-0000-4000-8000-${hex}`,
      expires_at: null,
      last_synced_at: new Date(Date.parse("2026-02-01T00:00:00Z") + i * 1000).toISOString(),
    });
  }
  const rc = fakeRc({});
  const res = await reconcileUnlimited(
    { db, fetchPremiumState: rc.fetch, log: silentLog(), clock: () => 0 },
    ctxAt(T1, [R]),
  );
  const r = res.body.reconcile as Record<string, number>;
  assertEquals(r.checked, RECONCILE_BATCH);
  assertEquals(r.failed, RECONCILE_BATCH);
  assertEquals(r.reviewerRows, 1);
});
