// entitlement_logic.ts の単体テスト。
//   deno test supabase/functions/revenuecat-webhook/
// CI: .github/workflows/edge-function-test.yml

import { assertEquals } from "jsr:@std/assert@1";

import {
  carryOverFromSources,
  deactivatedSourcePatch,
  decideEntitlement,
  type EntitlementRow,
  expiryForDeactivatedSource,
  isRowNewerThanEvent,
  parseSubscriberEntitlement,
  pickUuids,
} from "./entitlement_logic.ts";

const NOW = Date.parse("2026-12-07T00:00:00Z");
const FUTURE = Date.parse("2027-01-07T00:00:00Z");
const PAST = Date.parse("2026-11-07T00:00:00Z");
const U1 = "11111111-1111-4111-8111-111111111111";
const U2 = "22222222-2222-4222-8222-222222222222";

function decide(
  eventType: string,
  expirationMs: number | null,
  opts: { isReviewer?: boolean; touchesPremium?: boolean } = {},
) {
  return decideEntitlement({
    eventType,
    expirationMs,
    isReviewer: opts.isReviewer ?? false,
    touchesPremium: opts.touchesPremium ?? true,
    nowMs: NOW,
  });
}

// ---------------------------------------------------------------------------
// decideEntitlement
// ---------------------------------------------------------------------------
Deno.test("購入・更新: 期限が未来なら加入中、期限を書く", () => {
  for (const t of ["INITIAL_PURCHASE", "RENEWAL", "PRODUCT_CHANGE", "UNCANCELLATION", "SUBSCRIPTION_EXTENDED"]) {
    assertEquals(decide(t, FUTURE), {
      action: "write",
      isPremium: true,
      expiresAtIso: "2027-01-07T00:00:00.000Z",
    });
  }
});

Deno.test("購入・更新: 期限が過去なら加入中にしない（遅れて届いた古い通知）", () => {
  assertEquals(decide("RENEWAL", PAST), {
    action: "write",
    isPremium: false,
    expiresAtIso: "2026-11-07T00:00:00.000Z",
  });
});

Deno.test("有効化・解約の通知でも、期限が無ければ何も書かない（期限なしの加入中を作らない）", () => {
  for (
    const t of [
      "INITIAL_PURCHASE",
      "RENEWAL",
      "PRODUCT_CHANGE",
      "UNCANCELLATION",
      "NON_RENEWING_PURCHASE",
      "SUBSCRIPTION_EXTENDED",
      "CANCELLATION",
    ]
  ) {
    assertEquals(decide(t, null), { action: "skip", reason: "no_expiration_info" });
    assertEquals(decide(t, null, { touchesPremium: false }), {
      action: "skip",
      reason: "no_expiration_info",
    });
  }
});

Deno.test("失効・支払いの失敗: 期限が無くても加入を外す（期限は空のまま）", () => {
  for (const t of ["EXPIRATION", "BILLING_ISSUE"]) {
    assertEquals(decide(t, null), { action: "write", isPremium: false, expiresAtIso: null });
  }
});

Deno.test("別の entitlement だけに関係する購入は、premium にしない", () => {
  assertEquals(decide("INITIAL_PURCHASE", FUTURE, { touchesPremium: false }), {
    action: "write",
    isPremium: false,
    expiresAtIso: "2027-01-07T00:00:00.000Z",
  });
});

Deno.test("失効・支払いの失敗: 期限が未来でも加入を外す", () => {
  for (const t of ["EXPIRATION", "BILLING_ISSUE"]) {
    assertEquals(decide(t, FUTURE).action, "write");
    assertEquals((decide(t, FUTURE) as { isPremium: boolean }).isPremium, false);
    assertEquals((decide(t, PAST) as { isPremium: boolean }).isPremium, false);
  }
});

Deno.test("解約（自動更新の停止）: 期限までは加入中", () => {
  assertEquals(decide("CANCELLATION", FUTURE), {
    action: "write",
    isPremium: true,
    expiresAtIso: "2027-01-07T00:00:00.000Z",
  });
  // 返金などで期限が過去になっていれば外れる。
  assertEquals((decide("CANCELLATION", PAST) as { isPremium: boolean }).isPremium, false);
});

Deno.test("種別が分からず期限も無い通知は、何も書かない（期限なしの加入中を作らない）", () => {
  for (
    const t of [
      "EXPERIMENT_ENROLLMENT",
      "EXPERIMENT_EXPOSURE",
      "VIRTUAL_CURRENCY_TRANSACTION",
      "INVOICE_ISSUANCE",
      "SUBSCRIBER_ALIAS",
      "PURCHASE_REDEEMED",
      "TEST",
      "SOMETHING_NEW",
      "",
    ]
  ) {
    assertEquals(decide(t, null), { action: "skip", reason: "no_expiration_info" });
  }
});

Deno.test("種別が分からなくても、期限が入っていればそれを反映する", () => {
  // SUBSCRIPTION_PAUSED は「この通知では外さない」（期限が未来なら加入中のまま）。
  assertEquals(decide("SUBSCRIPTION_PAUSED", FUTURE), {
    action: "write",
    isPremium: true,
    expiresAtIso: "2027-01-07T00:00:00.000Z",
  });
  assertEquals((decide("REFUND_REVERSED", PAST) as { isPremium: boolean }).isPremium, false);
});

Deno.test("審査用アカウント: どの通知でも期限なしの加入中", () => {
  for (const t of ["EXPIRATION", "BILLING_ISSUE", "RENEWAL", "EXPERIMENT_ENROLLMENT"]) {
    assertEquals(decide(t, PAST, { isReviewer: true }), {
      action: "write",
      isPremium: true,
      expiresAtIso: null,
    });
    assertEquals(decide(t, null, { isReviewer: true }), {
      action: "write",
      isPremium: true,
      expiresAtIso: null,
    });
  }
});

// ---------------------------------------------------------------------------
// pickUuids
// ---------------------------------------------------------------------------
Deno.test("pickUuids: UUID だけを重複なしで取り出す", () => {
  assertEquals(pickUuids([U1, "$RCAnonymousID:abc", U2, U1, 42, null]), [U1, U2]);
  assertEquals(pickUuids(null), []);
  assertEquals(pickUuids(undefined), []);
  assertEquals(pickUuids("not-an-array"), []);
  assertEquals(pickUuids([]), []);
});

// ---------------------------------------------------------------------------
// parseSubscriberEntitlement（RevenueCat REST API v1 の応答）
// ---------------------------------------------------------------------------
function subscriber(entitlements: unknown): unknown {
  return {
    request_date: "2026-12-07T00:00:00Z",
    subscriber: { entitlements, subscriptions: {}, non_subscriptions: {} },
  };
}

Deno.test("REST: 期限が未来の premium は加入中（期限と商品 ID を返す）", () => {
  const body = subscriber({
    premium: {
      expires_date: "2027-01-07T00:00:00Z",
      grace_period_expires_date: null,
      product_identifier: "moffy_premium_monthly",
      purchase_date: "2026-12-01T00:00:00Z",
    },
  });
  assertEquals(parseSubscriberEntitlement(body, "premium", NOW), {
    isPremium: true,
    expiresAtIso: "2027-01-07T00:00:00.000Z",
    productId: "moffy_premium_monthly",
  });
});

Deno.test("REST: 期限切れの premium も応答に入っている → 加入中にしない", () => {
  const body = subscriber({
    premium: {
      expires_date: "2026-11-07T00:00:00Z",
      grace_period_expires_date: null,
      product_identifier: "moffy_premium_monthly",
    },
  });
  assertEquals(parseSubscriberEntitlement(body, "premium", NOW), {
    isPremium: false,
    expiresAtIso: "2026-11-07T00:00:00.000Z",
    productId: "moffy_premium_monthly",
  });
});

Deno.test("REST: 支払いの猶予期間中は、猶予の終わりまで加入中", () => {
  const body = subscriber({
    premium: {
      expires_date: "2026-12-06T00:00:00Z",
      grace_period_expires_date: "2026-12-10T00:00:00Z",
      product_identifier: "moffy_premium_annual",
    },
  });
  assertEquals(parseSubscriberEntitlement(body, "premium", NOW), {
    isPremium: true,
    expiresAtIso: "2026-12-10T00:00:00.000Z",
    productId: "moffy_premium_annual",
  });
});

Deno.test("REST: 期限なし（ダッシュボードからの期限なし付与など）は期限なしの加入中", () => {
  const body = subscriber({
    premium: { expires_date: null, product_identifier: "onetime" },
  });
  assertEquals(parseSubscriberEntitlement(body, "premium", NOW), {
    isPremium: true,
    expiresAtIso: null,
    productId: "onetime",
  });
});

Deno.test("REST: premium を持っていない顧客は未加入", () => {
  assertEquals(parseSubscriberEntitlement(subscriber({}), "premium", NOW), {
    isPremium: false,
    expiresAtIso: null,
    productId: null,
  });
  assertEquals(
    parseSubscriberEntitlement(subscriber({ other: { expires_date: null } }), "premium", NOW),
    { isPremium: false, expiresAtIso: null, productId: null },
  );
});

Deno.test("REST: 応答の形が想定外なら null（分からない。勝手に加入中にも未加入にもしない）", () => {
  assertEquals(parseSubscriberEntitlement(null, "premium", NOW), null);
  assertEquals(parseSubscriberEntitlement("oops", "premium", NOW), null);
  assertEquals(parseSubscriberEntitlement({}, "premium", NOW), null);
  assertEquals(parseSubscriberEntitlement({ subscriber: {} }, "premium", NOW), null);
  assertEquals(parseSubscriberEntitlement({ subscriber: { entitlements: [] } }, "premium", NOW), null);
  assertEquals(parseSubscriberEntitlement(subscriber({ premium: "yes" }), "premium", NOW), null);
  assertEquals(
    parseSubscriberEntitlement(subscriber({ premium: { expires_date: "not a date" } }), "premium", NOW),
    null,
  );
  assertEquals(
    parseSubscriberEntitlement(subscriber({ premium: { expires_date: 12345 } }), "premium", NOW),
    null,
  );
});

// ---------------------------------------------------------------------------
// carryOverFromSources（RevenueCat に問い合わせられなかったときの代わり）
// ---------------------------------------------------------------------------
function row(over: Partial<EntitlementRow>): EntitlementRow {
  return {
    user_id: U1,
    is_premium: true,
    expires_at: "2027-01-07T00:00:00Z",
    product_id: "moffy_premium_monthly",
    last_synced_at: "2026-12-01T00:00:00Z",
    ...over,
  };
}

Deno.test("引き継ぎ: 移した元が加入中（期限つき）なら、同じ期限で加入中", () => {
  assertEquals(carryOverFromSources([row({})], NOW), {
    isPremium: true,
    expiresAtIso: "2027-01-07T00:00:00.000Z",
    productId: "moffy_premium_monthly",
  });
});

Deno.test("引き継ぎ: 移した元が期限切れ・外れた行なら、加入中にしない", () => {
  assertEquals(carryOverFromSources([row({ expires_at: "2026-11-07T00:00:00Z" })], NOW)?.isPremium, false);
  assertEquals(carryOverFromSources([row({ is_premium: false })], NOW)?.isPremium, false);
});

Deno.test("引き継ぎ: 期限なしの行は材料にしない（期限なしの加入中を移した先に作らない）", () => {
  assertEquals(carryOverFromSources([row({ expires_at: null })], NOW), null);
  assertEquals(carryOverFromSources([], NOW), null);
  assertEquals(carryOverFromSources([row({ expires_at: "garbage" })], NOW), null);
});

Deno.test("引き継ぎ: 複数あれば、いちばん期限が遅い行を使う", () => {
  const got = carryOverFromSources(
    [
      row({ user_id: U1, expires_at: "2026-11-07T00:00:00Z", product_id: "old" }),
      row({ user_id: U2, expires_at: "2027-03-01T00:00:00Z", product_id: "new" }),
      row({ user_id: U2, expires_at: null, product_id: "none" }),
    ],
    NOW,
  );
  assertEquals(got, {
    isPremium: true,
    expiresAtIso: "2027-03-01T00:00:00.000Z",
    productId: "new",
  });
});

// ---------------------------------------------------------------------------
// expiryForDeactivatedSource / isRowNewerThanEvent
// ---------------------------------------------------------------------------
Deno.test("移した元の期限: もとの期限と通知の時刻の早いほう", () => {
  // もとの期限が未来 → 通知の時刻で切る。
  assertEquals(expiryForDeactivatedSource("2027-01-07T00:00:00Z", NOW), "2026-12-07T00:00:00.000Z");
  // もとの期限が過去 → そのまま。
  assertEquals(expiryForDeactivatedSource("2026-11-07T00:00:00Z", NOW), "2026-11-07T00:00:00.000Z");
  // 期限なし・読めない → 通知の時刻。
  assertEquals(expiryForDeactivatedSource(null, NOW), "2026-12-07T00:00:00.000Z");
  assertEquals(expiryForDeactivatedSource("garbage", NOW), "2026-12-07T00:00:00.000Z");
});

Deno.test("移した元を外す内容: 加入を外し、期限を切り、premium_since を空にする", () => {
  const iso = "2026-12-07T00:00:00.000Z";
  assertEquals(deactivatedSourcePatch("2027-01-07T00:00:00Z", NOW, iso), {
    is_premium: false,
    expires_at: "2026-12-07T00:00:00.000Z",
    last_synced_at: iso,
    premium_since: null,
  });
  assertEquals(deactivatedSourcePatch("2026-11-07T00:00:00Z", NOW, iso), {
    is_premium: false,
    expires_at: "2026-11-07T00:00:00.000Z",
    last_synced_at: iso,
    premium_since: null,
  });
  assertEquals(deactivatedSourcePatch(null, NOW, iso).expires_at, iso);
});

Deno.test("古い再送の判定: 行のほうが新しいときだけ true（同じ時刻は orEqual で切り替え）", () => {
  assertEquals(isRowNewerThanEvent("2026-12-08T00:00:00Z", NOW), true);
  assertEquals(isRowNewerThanEvent("2026-12-06T00:00:00Z", NOW), false);
  assertEquals(isRowNewerThanEvent("2026-12-07T00:00:00Z", NOW), false);
  assertEquals(isRowNewerThanEvent("2026-12-07T00:00:00Z", NOW, true), true);
  assertEquals(isRowNewerThanEvent("2026-12-06T00:00:00Z", NOW, true), false);
  assertEquals(isRowNewerThanEvent(null, NOW), false);
  assertEquals(isRowNewerThanEvent(undefined, NOW, true), false);
  assertEquals(isRowNewerThanEvent("garbage", NOW), false);
});
