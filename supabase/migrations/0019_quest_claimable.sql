-- ============================================================================
-- 0019: クエストを受け取れるようにする（サーバーだけ・アプリ更新なし）
-- ============================================================================
-- 仕様: docs/design/EGG_ECONOMY_DESIGN.md（§1-2 分かったこと / §5 Step 0）
--
-- 何が起きていたか（公開以来、クエストの受け取りは 0 件 / PostHog quest_claimed）:
--   ① アプリは is_completed のときだけ受取ボタンを出す。is_completed を立てるのは
--      受取処理（fn_evaluate_quest / fn_grant_quest_reward）だけ ＝ 循環。進捗も未書込。
--   ② デイリーは「今日の確定結果」を見るが、確定できるのは前日ぶんだけ（0011）。
--   ③ 今週1000pt: 1日の上限 100pt（0018）＝ 週に最大 700pt。届かない。
--   ④ 今週3個孵そう: 育つのは1個・最短5日 ＝ 週に最大 1.4 個。届かない。
--
-- 何を変えるか:
--   データ quest_definitions … 今週1000pt → 今週300pt / 今週3個孵そう → 今週1個孵そう /
--                              デイリー2本の文言を実態（昨日の結果で判定）に合わせる
--   関数   fn_sync_quests        … 今期の達成判定と進捗をサーバーが書く（0005 版を抽出して追記）
--          quest_condition_met   … 利用日ベースの条件を「受け取った日」基準へ（0018 版を抽出して置換）
--          fn_grant_quest_reward … 報酬卵は空き育成枠→保管庫。置けなければ失敗にする /
--                                  デイリー受取で連続日数を +1 する旧仕様を外す /
--                                  受取期限（今期と1つ前の期間だけ）を足す（0005 版を抽出して置換）
--          quest_progress_value  … 進捗バー用の値（新設・内部専用）
--          fn_place_new_egg      … 卵の置き場所を決めて作る（新設・内部専用。本体 0020 でも使う）
--
-- ⚠️ このファイルは tools/db/gen_migration_0019.py が生成する。
--    既存関数の本体は 0005 / 0018 からスクリプトで機械抽出し、★0019 と注記した箇所だけを
--    置換した（手で転記していない）。直すときはスクリプトを直して再生成する。
--
-- 既存データへの影響:
--   * quest_definitions の4行を UPDATE する（title / description / condition。id と reward は不変）。
--   * user_quests は、**適用後に各ユーザーがクエストを読み込んだとき**に、今期の行の
--     progress / is_completed が書かれる（過去の期間の行は触らない）。
--   * 残高・ジェム・卵は、ユーザーが「受け取る」を押すまで動かない。
--   * 公開中のアプリ（1.3.0）はそのまま動く: 関数の引数・戻り値の形は変えていない。
--     題名と説明は DB から読むので、新しい文言がそのまま出る。
--   * 1.3.0 のままでは直せない見た目（次のアプリ更新で直す）:
--       - 育成枠3つと保管庫がすべて満杯で受け取れないとき、理由が出ず、既存の
--         「受け取りに失敗しました」になる（保管庫を空ければ受け取れる）。
--       - 「連続をキープ」が未達のとき「今日まだ」と出る（実際は昨日の結果で決まっている）。
--       - 報酬卵が育成枠に入っても、たまご・ホームの表示は次に読み込むまで変わらない。
--
-- 守れる範囲（0015 / 0018 と同じ前提）:
--   利用時間は端末からの申告なので、細工した端末は ◎ を作れる。ここでいう「サーバーが
--   判定する」は、アプリの「達成した」という主張を信用しないという意味で、利用時間の
--   真正性の証明ではない。
--
-- ロールバック手順（この順で実行すること）:
--   ① ops.snap_0019_functions の def（fn_sync_quests / quest_condition_met /
--      fn_grant_quest_reward の適用前の定義）を流して関数を戻す
--      → revoke all on function public.quest_condition_met(uuid, jsonb, public.quest_kind, date)
--          from public, anon, authenticated; を再掲
--      → revoke all on function public.fn_sync_quests() from public, anon, authenticated;
--        grant execute on function public.fn_sync_quests() to authenticated; を再掲
--      → revoke all on function public.fn_grant_quest_reward(uuid) from public, anon, authenticated;
--        grant execute on function public.fn_grant_quest_reward(uuid) to authenticated; を再掲
--   ② drop function if exists public.quest_progress_value(uuid, jsonb, public.quest_kind, date);
--      drop function if exists public.fn_place_new_egg(uuid, public.egg_rarity, text, integer);
--      （①のあとなら、どこからも呼ばれていない）
--   ③ quest_definitions を ops.snap_0019_quest_definitions の値に戻す
--      （title / description / condition）
--   ④ user_quests.progress に書かれた値は残して無害（旧関数は読まない）。is_completed を
--      戻す必要は無い（付与は受取時に再判定される）。
--
-- 冪等: update は同じ値への上書き / 関数は create or replace / revoke・grant は再実行安全。
-- 適用: .github/workflows/db-apply-0019.yml（手動 / 1トランザクション / 適用前スナップショット）
-- 前提: 0001〜0018 適用済み（0017 は不要）。
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. quest_definitions — 達成できる目標と、実態に合った文言へ（データのみ）
-- ----------------------------------------------------------------------------
-- id は変えない（user_quests.quest_id の参照先・アプリの見本データのキー）。reward も変えない。
--
-- 今週300pt: 実データ（1.3.0 以降・結果が1回以上あった 33 人週）で、300pt 以上は 5 週、
--   最大は 540pt。◎ 3 日ぶん＝「週の半分近く、しっかり離れた」が届く線にする。
-- 今週1個孵そう: 育つのは1個・最短5日なので、週に孵せるのは 1 個が現実的な上限。
update public.quest_definitions
   set title = '今週300pt',
       description = '今週届いた結果の合計が300pt（◎なら3日分）',
       condition = '{"type":"points_earn","target":300}'::jsonb
 where id = 'weekly_points_1000';

update public.quest_definitions
   set title = '今週1個孵そう',
       description = '今週中に卵を1個孵化させる',
       condition = '{"type":"hatch_count","target":1}'::jsonb
 where id = 'weekly_hatch_3';

-- デイリーは「きょう届いた結果（＝昨日のぶん）」で判定する（下の quest_condition_met）。
-- 以前の説明「昨日より30分減らす」は 0018 で基準が「ふだんのSNS時間」に変わった時点で
-- 実態と合わなくなっていた。
update public.quest_definitions
   set title = 'ふだんより30分少なく',
       description = '昨日のSNS時間が、ふだんより30分以上少なかった'
 where id = 'daily_reduce_30';

update public.quest_definitions
   set title = '連続をキープ',
       description = '昨日も◎か○で、連続日数が続いた'
 where id = 'daily_streak_keep';


-- ----------------------------------------------------------------------------
-- 2. fn_place_new_egg — 卵の置き場所を決めて作る（新設・内部専用）
-- ----------------------------------------------------------------------------
-- 置き場所: 空いている育成枠（1..3 の小さい番号から）→ 無ければ保管庫。
-- 戻り値: 作った卵の id。**置けなかったら null**（保管庫が上限。0010 のトリガーは
--   サーバーが作る卵を満杯のとき例外にせず捨てるので、returning が空になる）。
--   呼び出し側は null を見て「報酬を消費しない」ほうへ倒すこと。
-- 「空いている育成枠」は、枠番号つきの育成中の卵が居ない番号。アプリは
--   location / slot_index / is_active を直接書ける（0004）ので、枠番号なしの育成中の卵が
--   あり得るが、それは枠を占めていない（アプリも描かない / 0009 の heal が保管庫へ戻す）。
-- is_active: アクティブな卵が1つも無いときだけ立てる（uq_eggs_one_active）。
--   あるときは今のアクティブをそのままにする（＝ホームに出ている卵を勝手に変えない）。
create or replace function public.fn_place_new_egg(
  p_uid    uuid,
  p_rarity public.egg_rarity,
  p_source text,
  p_growth integer default 0)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_slot       integer;
  v_has_active boolean;
  v_growth     integer := greatest(coalesce(p_growth, 0), 0);
  v_id         uuid;
begin
  if p_uid is null or p_rarity is null then
    return null;
  end if;

  -- 同じ人への配置を直列化する（別々の報酬が同時に同じ枠を取り合わない）。
  perform 1 from public.profiles where id = p_uid for update;

  select s into v_slot
    from generate_series(1, 3) as s
   where not exists (
           select 1 from public.eggs e
            where e.user_id = p_uid
              and e.location = 'incubating'
              and e.slot_index = s)
   order by s
   limit 1;

  if v_slot is not null then
    select exists(
             select 1 from public.eggs
              where user_id = p_uid and is_active = true)
      into v_has_active;
    begin
      insert into public.eggs(
        user_id, rarity, growth_points, location, slot_index, is_active, acquired_source)
      values (
        p_uid, p_rarity, v_growth, 'incubating', v_slot, not v_has_active, p_source)
      returning id into v_id;
      return v_id;
    exception when unique_violation then
      -- アプリの直接更新（卵を枠へ入れる操作）と同時に走って枠を取られた。
      -- 落とさず保管庫へ回す（plpgsql の例外ブロックは暗黙 savepoint。失敗した INSERT は戻る）。
      v_id := null;
    end;
  end if;

  insert into public.eggs(user_id, rarity, growth_points, location, acquired_source)
  values (p_uid, p_rarity, v_growth, 'storage', p_source)
  returning id into v_id;
  return v_id;   -- null = 保管庫が上限で置けなかった
end;
$$;

-- 内部専用（definer 関数からだけ呼ぶ。クライアントが呼べると卵を無限に作れる）。
revoke all on function public.fn_place_new_egg(uuid, public.egg_rarity, text, integer)
  from public, anon, authenticated;


-- ----------------------------------------------------------------------------
-- 3. quest_condition_met — 利用日ベースの条件を「受け取った日」基準へ
--    （0018 版を機械抽出して置換）
-- ----------------------------------------------------------------------------
create or replace function public.quest_condition_met(
  p_uid       uuid,
  p_condition jsonb,
  p_kind      public.quest_kind,
  p_period    date)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_type      text := p_condition->>'type';
  v_target    integer := coalesce(
                 (p_condition->>'target')::integer,
                 (p_condition->>'minutes')::integer, 0);
  v_package   text := p_condition->>'package';
  v_period_lo date;
  v_period_hi date;
  v_usage_lo  date;   -- ★0019: 利用日（＝台帳の日付）の範囲
  v_usage_hi  date;   -- ★0019
  v_val       integer;
  v_used      integer;
  v_baseline  integer;
  v_today     integer;
  v_finalized boolean;
  v_per_app   jsonb;
  v_streak    integer;
  v_source_mode text;
  v_measured  boolean;   -- ★0018
  v_tz        text;
begin
  if v_type is null then
    return false;
  end if;

  -- 期間範囲: daily は当日のみ、weekly は period_start を含む7日窓 (PRD §S14 週初日基準)。
  v_period_lo := p_period;
  if p_kind = 'weekly' then
    v_period_hi := p_period + 6;
  else
    v_period_hi := p_period;
  end if;

  -- ★0019: 利用日ベースの条件は「その期間に**受け取った結果**」で数える。
  --   確定できるのは常に前日ぶんだけ（0011 #1 / fn_submit_and_finalize_day）。
  --   つまり period D（今日）のデイリーが見るべき結果は利用日 D-1、
  --   period P（月曜）の週が受け取る結果は利用日 P-1（前の日曜）〜 P+5（土曜）。
  --   0018 までは利用日 = period で引いていたため、デイリーは当日中に絶対に
  --   達成にならず、週の pt は日曜ぶんが翌週へ落ちていた。
  --   隣の期間と重ならない（利用日 U を数えるのは period U+1 のデイリーと、
  --   U+1 を含む週だけ）ので、同じ結果で二重に達成することは無い。
  --   孵化（hatch_count）はその場で起きる出来事なので、期間そのまま（v_period_*）。
  v_usage_lo := v_period_lo - 1;
  v_usage_hi := v_period_hi - 1;

  case v_type
    when 'app_under' then
      -- 合計型 (package なし) はサーバー未実装。実装するまで未達に倒す (0015 ヘッダ参照)。
      if v_package is null then
        return false;
      end if;
      -- fail-closed 3段:
      --   ① usage_daily 行が存在すること         (未提出の日で報酬を得させない / 0005 C-2)
      --   ② サーバーが確定した日であること        (端末の暫定値で判定しない / 0005 C-2)
      --   ③ per_app_minutes[package] が**数値**であること (0015)
      --      キー欠落・null 値・文字列を「0分」と読み替えない。iOS は per-app キーを
      --      構造的に持たないので、この判定で常に未達になる (＝正しい)。
      select is_finalized, per_app_minutes
        into v_finalized, v_per_app
        from public.usage_daily
       where user_id = p_uid and usage_date = v_usage_lo;   -- ★0019
      if not found or v_finalized is not true then
        return false;
      end if;
      if jsonb_typeof(v_per_app -> v_package) is distinct from 'number' then
        return false;
      end if;
      -- ★型が number でも整数とは限らない。jsonb の number は numeric なので
      --   {"pkg": 0.5} は typeof='number' を通り、'0.5'::integer が 22P02 で落ちる
      --   （落ちると受取が「受け取りに失敗しました」になり、その期間ずっと詰まる）。
      --   numeric 経由で受けて範囲を検証し、切り捨てて整数化する。
      if (v_per_app ->> v_package)::numeric
           not between 0 and public.cfg_int('daily_minutes_max', 1440) then
        return false;
      end if;
      v_used := floor((v_per_app ->> v_package)::numeric)::integer;
      return v_used < v_target;

    when 'reduce_total' then
      -- 削減量 = その日の適用基準(baselines.applied_minutes) - その日の利用(total_minutes)。
      -- fail-closed: usage_daily 行が確定済みで baselines も存在する場合のみ判定。
      select b.applied_minutes, u.total_minutes, u.is_finalized, u.source_mode,
             u.is_measured
        into v_baseline, v_today, v_finalized, v_source_mode, v_measured
        from public.usage_daily u
        join public.baselines b
          on b.user_id = u.user_id and b.baseline_date = u.usage_date
       where u.user_id = p_uid and u.usage_date = v_usage_lo;   -- ★0019
      if not found or v_finalized is not true
         or v_baseline is null or v_today is null then
        return false;
      end if;
      -- ★0018: 「計測できていない日」は usage_daily.is_measured で判定する。
      --   0015 は iOS の 0 分を一律「計測なし」と読んでいた（対象アプリ未選択の永久0分と
      --   区別できなかったため）。0018 からは端末が is_measured を送る（iOS は対象アプリ
      --   選択済みなら true）ので、**計測ありの 0 分（15分未満）は本当に離れた日**として
      --   達成させる。計測なし（権限なし / 未選択 / 古い iOS アプリ）は未達のまま。
      --   ⚠️ is_measured も端末申告なので細工した端末への防御ではない（0015 と同じ前提）。
      if v_measured is not true then
        return false;
      end if;
      return greatest(v_baseline - v_today, 0) >= v_target;

    when 'streak_keep' then
      -- その period にストリークが**維持された**こと。
      -- ★0015: last_progress_date の一致だけでは足りない。0012:245-263 は削減が
      --   0/マイナスでストリークをリセットする場合にも last_progress_date を立てるため、
      --   「切った日」まで達成になっていた。current_streak > 0 を要求する。
      select current_streak into v_streak
        from public.streaks
       where user_id = p_uid and last_progress_date = v_usage_lo;   -- ★0019
      return found and coalesce(v_streak, 0) > 0;

    when 'hatch_count' then
      -- 当該 period 窓内に孵化した卵数。
      -- ★0015: updated_at ではなく hatched_at で数える。updated_at は
      --   set_updated_at (0001:27-35) が無条件に now() を入れるうえ、authenticated は
      --   is_active を UPDATE できる (0004:97) ため、no-op UPDATE 1回で過去の卵を
      --   「今週孵化した」ことにできた (weekly_hatch_3 = 100pt + 10ジェムの farm)。
      --   hatched_at はトリガー専管で列GRANT外＝クライアントから動かせない。
      --   ★週窓はユーザーTZで切る。period 側は fn_sync_quests が
      --     (now() at time zone <profiles.timezone>)::date を週初日にして作るのに、
      --     判定を UTC 日付でしていたため JST 月曜 00:00〜09:00 の孵化が前週に落ちていた。
      --     hatched_at が権威列になるぶん、このズレは恒久化する。
      select coalesce(timezone, 'Asia/Tokyo') into v_tz
        from public.profiles where id = p_uid;   -- definer なので RLS に妨げられない
      select count(*)::integer into v_val
        from public.eggs
       where user_id = p_uid
         and location = 'hatched'
         and hatched_at is not null
         and (hatched_at at time zone coalesce(v_tz, 'Asia/Tokyo'))::date
             between v_period_lo and v_period_hi;
      return coalesce(v_val, 0) >= v_target;

    when 'points_earn' then
      -- 当該 period 窓内の基礎pt獲得 (source='reduction')。固定報酬は含めない (S14)。
      select coalesce(sum(amount), 0)::integer into v_val
        from public.point_ledger
       where user_id = p_uid
         and source = 'reduction'
         and ledger_date between v_usage_lo and v_usage_hi;   -- ★0019
      return coalesce(v_val, 0) >= v_target;

    else
      -- 未知type は未達。
      return false;
  end case;
end;
$$;

-- 内部専用（0005 / 0015 / 0018 と同方針）。再掲。
revoke all on function public.quest_condition_met(uuid, jsonb, public.quest_kind, date)
  from public, anon, authenticated;


-- ----------------------------------------------------------------------------
-- 4. quest_progress_value — 進捗バー用の値（新設・内部専用）
-- ----------------------------------------------------------------------------
-- user_quests.progress = {"value": N} に入れる数。アプリは「N / target」とバーに使う。
--   reduce_total … 減らせた分（ふだん − 昨日。計測なし・未確定は 0）
--   points_earn  … その期間に受け取った結果の合計 pt
--   hatch_count  … その期間に孵化した数
--   streak_keep  … 達成なら 1、未達なら 0
--   app_under    … 使った分（予算メーター。数値でなければ 0）
-- **表示専用**。達成の可否は quest_condition_met が決める（付与の信頼境界はあちら）。
-- 日付の範囲は quest_condition_met と同じ式（★0019 の v_usage_* / v_period_*）。
-- ずれると「バーは満タンなのに受け取れない」になるので、テストで突き合わせる
-- （supabase/tests/quest_claimable_check.sql）。
create or replace function public.quest_progress_value(
  p_uid       uuid,
  p_condition jsonb,
  p_kind      public.quest_kind,
  p_period    date)
returns integer
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_type      text := p_condition->>'type';
  v_package   text := p_condition->>'package';
  v_period_lo date := p_period;
  v_period_hi date := case when p_kind = 'weekly' then p_period + 6 else p_period end;
  v_usage_lo  date;
  v_usage_hi  date;
  v_val       integer;
  v_per_app   jsonb;
  v_tz        text;
begin
  if v_type is null or p_period is null then
    return 0;
  end if;
  v_usage_lo := v_period_lo - 1;
  v_usage_hi := v_period_hi - 1;

  case v_type
    when 'reduce_total' then
      select greatest(b.applied_minutes - u.total_minutes, 0) into v_val
        from public.usage_daily u
        join public.baselines b
          on b.user_id = u.user_id and b.baseline_date = u.usage_date
       where u.user_id = p_uid and u.usage_date = v_usage_lo
         and u.is_finalized = true
         and u.is_measured = true;
      return coalesce(v_val, 0);

    when 'points_earn' then
      select coalesce(sum(amount), 0)::integer into v_val
        from public.point_ledger
       where user_id = p_uid
         and source = 'reduction'
         and ledger_date between v_usage_lo and v_usage_hi;
      return coalesce(v_val, 0);

    when 'hatch_count' then
      select coalesce(timezone, 'Asia/Tokyo') into v_tz
        from public.profiles where id = p_uid;
      select count(*)::integer into v_val
        from public.eggs
       where user_id = p_uid
         and location = 'hatched'
         and hatched_at is not null
         and (hatched_at at time zone coalesce(v_tz, 'Asia/Tokyo'))::date
             between v_period_lo and v_period_hi;
      return coalesce(v_val, 0);

    when 'streak_keep' then
      return case
        when public.quest_condition_met(p_uid, p_condition, p_kind, p_period) then 1
        else 0 end;

    when 'app_under' then
      if v_package is null then
        return 0;
      end if;
      select per_app_minutes into v_per_app
        from public.usage_daily
       where user_id = p_uid and usage_date = v_usage_lo and is_finalized = true;
      if jsonb_typeof(v_per_app -> v_package) is distinct from 'number' then
        return 0;
      end if;
      if (v_per_app ->> v_package)::numeric
           not between 0 and public.cfg_int('daily_minutes_max', 1440) then
        return 0;
      end if;
      return floor((v_per_app ->> v_package)::numeric)::integer;

    else
      return 0;
  end case;
end;
$$;

-- 内部専用（fn_sync_quests からだけ呼ぶ）。
revoke all on function public.quest_progress_value(uuid, jsonb, public.quest_kind, date)
  from public, anon, authenticated;


-- ----------------------------------------------------------------------------
-- 5. fn_sync_quests — 今期の達成判定と進捗をサーバーが書く
--    （0005 版を機械抽出して追記）
-- ----------------------------------------------------------------------------
create or replace function public.fn_sync_quests()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid           uuid := auth.uid();
  v_tz            text;
  v_server_today  date;
  v_daily_period  date;
  v_weekly_period date;
  v_inserted      integer := 0;
  v_rowcount      integer := 0;
  v_row           record;        -- ★0019
  v_value         integer;       -- ★0019
  v_met           boolean;       -- ★0019
begin
  if v_uid is null then
    raise exception 'unauthorized' using errcode = '28000';
  end if;

  -- 日付境界の正は「サーバー時刻 + ユーザー登録TZ」(S11 / fn_finalize_day と同基準)。
  select coalesce(timezone, 'Asia/Tokyo') into v_tz
    from public.profiles where id = v_uid;
  if v_tz is null then
    raise exception 'profile_not_found' using errcode = 'P0002';
  end if;
  v_server_today := (now() at time zone v_tz)::date;

  -- daily = 今日。weekly = 今週の週初日 (ISO: 月曜起点)。
  v_daily_period  := v_server_today;
  v_weekly_period := date_trunc('week', v_server_today)::date;  -- 月曜

  -- daily クエスト: is_active な daily 定義をすべて当日インスタンス化 (冪等)。
  insert into public.user_quests(user_id, quest_id, kind, period_start)
  select v_uid, d.id, 'daily', v_daily_period
    from public.quest_definitions d
   where d.is_active = true and d.kind = 'daily'
  on conflict (user_id, quest_id, period_start) do nothing;
  get diagnostics v_rowcount = row_count;
  v_inserted := v_inserted + v_rowcount;

  -- weekly クエスト: is_active な weekly 定義を当週インスタンス化 (冪等)。
  insert into public.user_quests(user_id, quest_id, kind, period_start)
  select v_uid, w.id, 'weekly', v_weekly_period
    from public.quest_definitions w
   where w.is_active = true and w.kind = 'weekly'
  on conflict (user_id, quest_id, period_start) do nothing;
  get diagnostics v_rowcount = row_count;
  v_inserted := v_inserted + v_rowcount;

  -- ★0019: 今期のインスタンスをサーバーが評価し、is_completed と進捗を書く。
  --   以前は is_completed を立てるのが受取処理（fn_evaluate_quest / fn_grant_quest_reward）
  --   だけで、アプリは is_completed のときしか受取ボタンを出さない＝**循環して
  --   誰も受け取れなかった**（PostHog の quest_claimed は公開以来 0 件）。
  --   進捗（user_quests.progress）を書くコードも無く、バーは常に 0 だった。
  --   * 達成は取り消さない（is_completed は false→true のみ / fn_evaluate_quest と同じ）。
  --   * ここで立てるのは表示用。付与の可否は fn_grant_quest_reward が受取時に
  --     quest_condition_met で**再判定**する（信頼境界は変わらない）。
  --   * 1件の評価に失敗しても同期そのものは落とさない（クエスト画面とホームを止めない）。
  for v_row in
    select uq.id, uq.kind, uq.period_start, uq.is_completed, uq.progress, d.condition
      from public.user_quests uq
      join public.quest_definitions d on d.id = uq.quest_id
     where uq.user_id = v_uid
       and ((uq.kind = 'daily'  and uq.period_start = v_daily_period)
         or (uq.kind = 'weekly' and uq.period_start = v_weekly_period))
  loop
    begin
      v_value := public.quest_progress_value(
        v_uid, v_row.condition, v_row.kind, v_row.period_start);
      v_met := public.quest_condition_met(
        v_uid, v_row.condition, v_row.kind, v_row.period_start);
      if (v_met and not v_row.is_completed)
         or v_row.progress is distinct from jsonb_build_object('value', v_value) then
        update public.user_quests
           set progress = jsonb_build_object('value', v_value),
               is_completed = is_completed or v_met,
               completed_at = case
                 when v_met and not is_completed then now()
                 else completed_at end
         where id = v_row.id;
      end if;
    exception when others then
      raise warning 'fn_sync_quests: quest evaluation failed (%): %', v_row.id, sqlerrm;
    end;
  end loop;

  return jsonb_build_object(
    'synced', true,
    'daily_period', v_daily_period,
    'weekly_period', v_weekly_period,
    'inserted', v_inserted);
end;
$$;

-- クライアントが呼ぶ入口（0005 と同じ）。再掲。
revoke all on function public.fn_sync_quests()
  from public, anon, authenticated;
grant execute on function public.fn_sync_quests() to authenticated;


-- ----------------------------------------------------------------------------
-- 6. fn_grant_quest_reward — 報酬卵の置き場所 / 連続日数の旧仕様を外す
--    （0005 版を機械抽出して置換）
-- ----------------------------------------------------------------------------
create or replace function public.fn_grant_quest_reward(p_user_quest_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid         uuid := auth.uid();
  v_quest_def   text;
  v_kind        public.quest_kind;
  v_period      date;
  v_granted     boolean;
  v_condition   jsonb;
  v_reward      jsonb;
  v_points      integer;
  v_gems        integer;
  v_egg_rarity  text;
  v_idem        text;
  v_rowcount    integer := 0;
  v_new_egg     uuid;          -- ★0019
  v_tz          text;          -- ★0019
  v_today       date;          -- ★0019
begin
  if v_uid is null then
    raise exception 'unauthorized' using errcode = '28000';
  end if;

  -- is_completed は読むが信用しない (下でサーバー再判定する)。reward_granted は冪等用。
  select quest_id, kind, period_start, reward_granted
    into v_quest_def, v_kind, v_period, v_granted
    from public.user_quests
   where id = p_user_quest_id and user_id = v_uid
   for update;

  if not found then
    raise exception 'quest_not_found' using errcode = 'P0002';
  end if;
  if v_granted then
    -- 既付与 (冪等)。
    return jsonb_build_object('granted', false, 'reason', 'already_granted',
                              'quest_id', v_quest_def);
  end if;

  -- ★0019: 受取期限。**今期と、1つ前の期間**の行だけ受け取れる。
  --   付与はその時点の quest_definitions.condition で再判定する。期限が無いと、
  --   目標を下げた瞬間（今週1000pt → 300pt など）に**過去の週の行すべて**が
  --   さかのぼって達成になり、行の id を直接指定すれば何週ぶんでも受け取れてしまう
  --   （公式アプリは今期の行しか受け取らないので、細工した呼び出しだけが通る）。
  --   1つ前の期間を残すのは、日付や週をまたいだ直後に、開いたままの画面から
  --   受け取る人を弾かないため。期間 D の行は利用日 D-1、期間 D+1 の行は利用日 D を
  --   見るので、猶予を残しても同じ結果で二重に払うことは無い。
  --   日付の基準は fn_sync_quests と同じ（サーバー時刻 + 登録タイムゾーン）。
  select coalesce(timezone, 'Asia/Tokyo') into v_tz
    from public.profiles where id = v_uid;
  v_today := (now() at time zone coalesce(v_tz, 'Asia/Tokyo'))::date;
  if (v_kind = 'daily' and v_period < v_today - 1)
     or (v_kind = 'weekly'
         and v_period < date_trunc('week', v_today)::date - 7) then
    raise exception 'quest_expired' using errcode = '22023';
  end if;

  -- 定義取得 (condition と reward)。
  select condition, reward into v_condition, v_reward
    from public.quest_definitions where id = v_quest_def;
  if v_reward is null then
    raise exception 'quest_def_missing' using errcode = 'P0002';
  end if;

  -- ★C-1: クライアントの is_completed を信用せず、サーバー権威データで達成を再判定。
  --   未達なら付与拒否 (偽装 INSERT/UPDATE 経路を無効化)。再判定が真なら is_completed も
  --   サーバー権威で確定 (UI 整合 / 列GRANT 非対象の definer が立てる)。
  if not public.quest_condition_met(v_uid, v_condition, v_kind, v_period) then
    raise exception 'quest_not_completed' using errcode = '22023';
  end if;
  update public.user_quests
    set is_completed = true,
        completed_at = coalesce(completed_at, now())
    where id = p_user_quest_id;

  v_points := coalesce((v_reward->>'points')::integer, 0);
  v_gems   := coalesce((v_reward->>'gems')::integer, 0);
  v_egg_rarity := nullif(v_reward->>'egg_rarity', 'null');

  -- 先に reward_granted を立てる (このTx内で原子的。失敗時は全体ロールバック)。
  update public.user_quests
    set reward_granted = true
    where id = p_user_quest_id;

  -- pt付与 (固定報酬: 倍率なし / S14)。冪等キー = uid×period×quest_id。
  -- F-04: 台帳へ実挿入できた初回のみ残高反映 (point_balance は台帳の導出キャッシュ)。
  if v_points > 0 then
    v_idem := v_uid::text || ':' || v_period::text || ':quest:' || v_quest_def;
    insert into public.point_ledger(
      user_id, ledger_date, source, amount, idempotency_key, meta)
    values (v_uid, v_period, 'quest_reward', v_points, v_idem,
            jsonb_build_object('quest_id', v_quest_def, 'kind', v_kind))
    on conflict (idempotency_key) do nothing;
    get diagnostics v_rowcount = row_count;
    if v_rowcount > 0 then
      update public.profiles
        set point_balance = point_balance + v_points
        where id = v_uid;
    end if;
  end if;

  -- ジェム付与 (S7)。reward_granted の原子性下で1回のみ到達。
  if v_gems > 0 then
    update public.profiles
      set gem_balance = gem_balance + v_gems
      where id = v_uid;
  end if;

  -- ★0019: 報酬卵は「空いている育成枠 → 保管庫」の順に置く（fn_place_new_egg）。
  --   以前は保管庫へ直接 INSERT していた。保管上限のトリガー（0010）はサーバーが
  --   作る卵を満杯のとき**黙って捨てる**（return null）ので、上で reward_granted を
  --   立てたあとに卵だけ消え、「受取済みなのに卵が無い」になり得た。
  --   置けなかったら例外で全体を巻き戻す（reward_granted も台帳も戻る）。
  --   保管庫を空ければ、同じ受取をもう一度できる。
  if v_egg_rarity is not null then
    v_new_egg := public.fn_place_new_egg(
      v_uid, v_egg_rarity::public.egg_rarity, 'quest', 0);
    if v_new_egg is null then
      raise exception 'storage_full'
        using errcode = '23514',
              detail  = 'No room for the reward egg; free an incubator slot or storage, then claim again.';
    end if;
  end if;

  -- ★0019: デイリーの受取で連続日数を +1 する旧仕様（S14「デイリー達成日は
  --   ストリーク維持」）は外した。連続日数は 0018 から日々の評価（◎/○ で +1、
  --   △ で 0、計測なしは据え置き）だけで決まる。受取でも +1 すると
  --     (1) 同じ1日で二重に増える（確定で +1、受取でもう +1）
  --     (2) last_progress_date が「今日」に進み、翌日の確定が「処理済み」と
  --         見なして素通りする＝△ の日に 0 へ戻らなくなる
  --   受取が一度も成功していなかった（0 件）ので、今まで表に出なかった。

  return jsonb_build_object(
    'granted', true,
    'points', v_points,
    'gems', v_gems,
    'egg_rarity', v_egg_rarity,
    'quest_id', v_quest_def);
end;
$$;

-- クライアントが呼ぶ入口（0002 / 0005 と同じ）。再掲。
revoke all on function public.fn_grant_quest_reward(uuid)
  from public, anon, authenticated;
grant execute on function public.fn_grant_quest_reward(uuid) to authenticated;
