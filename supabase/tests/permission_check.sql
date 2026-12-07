-- permission_check.sql
-- 経済セキュリティ・エピックのライブ最終証明（信頼境界の検証）。
-- BACKEND_SETUP.md §3 の RPC 権限グリッド ＋ 列レベル GRANT（G-2/G-3/H4-1/M4-1/C-1/C-3）を
-- 実 DB に対して自己検証する。期待と異なれば RAISE EXCEPTION で失敗させる（CI ゲート化）。
-- migration 0001〜0020 適用後に実行する前提（DB Permission Check / DB SQL Test ワークフローから呼ぶ）。
-- ⚠️ 0020 でたまごの入口（fn_egg_supply_status / fn_claim_stamp_egg / fn_claim_premium_eggs /
--    fn_buy_premium_egg）と内部ヘルパ6本、profiles の4列、egg_grants が新設された。
--    内部ヘルパ・新しい列・egg_grants はクライアントから触れないこと（触れると、スタンプや
--    プレミアムたまごを好きなだけ作れる）。
-- ⚠️ 0019 で内部ヘルパ fn_place_new_egg（卵の置き場所）と quest_progress_value（進捗の値）が
--    新設された。どちらもクライアントから呼べないこと（呼べると卵を無限に作れる）。
-- ⚠️ 0011 で確定の入口が fn_submit_and_finalize_day 一本になり、fn_finalize_day 本体・
--    profiles.timezone/INSERT・usage_daily への直接書込は剥奪された。0012 で基準値の
--    母集団が確定済み日だけに絞られた。期待値もそれに合わせてある。
-- ⚠️ 0018 で fn_submit_and_finalize_day が5引数（+p_is_measured）になり旧4引数版は撤去、
--    fn_set_usual_minutes（本人申告）が新設、profiles.usual_minutes* / usage_daily.is_measured
--    が追加された。新列はクライアントから書けないことまで §3-B で見る。

\echo '================ permission_check.sql 開始 ================'

-- ============================================================
-- §3-A: RPC execute 権限グリッド（公開RPC=authenticated true/anon false、内部ヘルパ=false）
-- ============================================================
do $$
declare
  r record;
  -- 期待: proname -> (auth_can, anon_can)
  expected jsonb := jsonb_build_object(
    -- 0011: 本体 fn_finalize_day は authenticated から revoke 済み。クライアントが呼べる
    --   確定の入口は fn_submit_and_finalize_day のみ（対象日=前日の強制・行ロック・
    --   definer 書込を1トランザクションで行うガード）。本体を直接呼べると当日確定・
    --   任意の過去日への遡及加点が通ってしまうため、ここが false であることは経済の要。
    'fn_finalize_day',           jsonb_build_array(false, false),
    'fn_submit_and_finalize_day', jsonb_build_array(true,  false),
    'fn_pending_finalize_date',  jsonb_build_array(true,  false),
    'fn_hatch_egg',              jsonb_build_array(true,  false),
    'fn_grant_quest_reward',     jsonb_build_array(true,  false),
    'fn_evaluate_quest',         jsonb_build_array(true,  false),
    'fn_sync_quests',            jsonb_build_array(true,  false),
    'fn_spend_currency',         jsonb_build_array(true,  false),
    'fn_delete_account',         jsonb_build_array(true,  false),
    'fn_claim_warmup',           jsonb_build_array(true,  false),
    'fn_ensure_first_egg',       jsonb_build_array(true,  false),
    -- 0018: 「ふだんのSNS時間」の本人申告。本人の profiles 行だけを書く definer。
    'fn_set_usual_minutes',      jsonb_build_array(true,  false),
    'fn_purge_deleted_accounts', jsonb_build_array(false, false),
    'fn_apply_growth',           jsonb_build_array(false, false),
    'quest_condition_met',       jsonb_build_array(false, false),
    -- 0019: 内部ヘルパ（definer 関数からだけ呼ぶ）。
    'fn_place_new_egg',          jsonb_build_array(false, false),
    'quest_progress_value',      jsonb_build_array(false, false),
    -- 0020: たまごの入口（アプリが呼ぶ）。本人のぶんだけを読む・書く definer。
    'fn_egg_supply_status',      jsonb_build_array(true,  false),
    'fn_claim_stamp_egg',        jsonb_build_array(true,  false),
    'fn_claim_premium_eggs',     jsonb_build_array(true,  false),
    'fn_buy_premium_egg',        jsonb_build_array(true,  false),
    -- 0020: 内部ヘルパ（definer 関数・トリガーからだけ呼ぶ）。引数で他人の id を渡せるので、
    --   クライアントから呼べると他人にも自分にも卵・スタンプを作れる。
    'fn_is_premium_active',      jsonb_build_array(false, false),
    'fn_roll_egg_rarity',        jsonb_build_array(false, false),
    'fn_grant_welcome_eggs',     jsonb_build_array(false, false),
    'fn_egg_stamp_progress',     jsonb_build_array(false, false),
    'fn_premium_egg_state',      jsonb_build_array(false, false),
    'fn_entitlements_track_premium_since', jsonb_build_array(false, false),
    'fn_cfg_field_int',          jsonb_build_array(false, false),
    'cfg',                       jsonb_build_array(false, false),
    'cfg_int',                   jsonb_build_array(false, false),
    'cfg_num',                   jsonb_build_array(false, false),
    'streak_multiplier',         jsonb_build_array(false, false)
  );
  exp_auth boolean;
  exp_anon boolean;
  seen text[] := array[]::text[];
  fail_count int := 0;
begin
  for r in
    select p.proname,
           has_function_privilege('authenticated', p.oid, 'execute') as auth_can,
           has_function_privilege('anon', p.oid, 'execute')          as anon_can,
           p.prosecdef as secdef
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = any (array(select jsonb_object_keys(expected)))
    order by p.proname
  loop
    seen := seen || r.proname;
    exp_auth := (expected -> r.proname ->> 0)::boolean;
    exp_anon := (expected -> r.proname ->> 1)::boolean;
    if r.auth_can is distinct from exp_auth or r.anon_can is distinct from exp_anon then
      raise warning '[§3-A FAIL] % auth=% (期待%) anon=% (期待%)',
        r.proname, r.auth_can, exp_auth, r.anon_can, exp_anon;
      fail_count := fail_count + 1;
    else
      raise notice '  [ok] % auth=% anon=% secdef=%', r.proname, r.auth_can, r.anon_can, r.secdef;
    end if;
    -- 公開・内部問わず definer であるべき（所有者権限で実行）
    if not r.secdef then
      raise warning '[§3-A FAIL] % が security definer でない', r.proname;
      fail_count := fail_count + 1;
    end if;
  end loop;

  -- 期待した関数が全て存在したか（取りこぼし＝適用漏れ）
  if array_length(seen, 1) is distinct from (select count(*)::int from jsonb_object_keys(expected)) then
    raise warning '[§3-A FAIL] 期待した関数のうち存在しないものがある。存在=% / 期待=%',
      array_length(seen, 1), (select count(*) from jsonb_object_keys(expected));
    fail_count := fail_count + 1;
  end if;

  if fail_count > 0 then
    raise exception '§3-A RPC権限グリッド検証 失敗（% 件）', fail_count;
  end if;
  raise notice '=== §3-A RPC権限グリッド PASS ===';
end $$;

-- ============================================================
-- §3-A-2: 確定経路の中核RPCは「引数シグネチャ」まで一致すること（0011）
--   §3-A は proname だけで照合し、存在確認も「取得行数 = 期待キー数」の比較なので、
--   期待する関数が消え **同名・別引数の関数が1つ残っている**場合でも通過してしまう
--   （Codex 第3次レビュー #2）。経済の要である確定経路だけはシグネチャを固定する。
--   ※ db-apply-0011.yml も同じ検査をするが、恒常的な DB Verify にも同じ厳密さが必要。
-- ============================================================
do $$
declare
  fail_count int := 0;
begin
  -- 0018: 入口は5引数版（p_is_measured boolean default null）。旧4引数版が残っていると
  --   PostgREST の名前解決が曖昧になり（同名2本）、提出が 300 で失敗する。両方を固定する。
  if to_regprocedure('public.fn_submit_and_finalize_day(date,integer,jsonb,text,boolean)') is null then
    raise warning '[§3-A-2 FAIL] fn_submit_and_finalize_day(date,integer,jsonb,text,boolean) が存在しない（0018 未適用）';
    fail_count := fail_count + 1;
  end if;
  if to_regprocedure('public.fn_submit_and_finalize_day(date,integer,jsonb,text)') is not null then
    raise warning '[§3-A-2 FAIL] 旧4引数版 fn_submit_and_finalize_day が残っている（PostgREST の解決が曖昧になる）';
    fail_count := fail_count + 1;
  end if;
  if to_regprocedure('public.fn_set_usual_minutes(integer)') is null then
    raise warning '[§3-A-2 FAIL] fn_set_usual_minutes(integer) が存在しない（0018 未適用）';
    fail_count := fail_count + 1;
  end if;
  if to_regprocedure('public.fn_pending_finalize_date()') is null then
    raise warning '[§3-A-2 FAIL] fn_pending_finalize_date() が存在しない';
    fail_count := fail_count + 1;
  end if;
  if to_regprocedure('public.fn_finalize_day(date)') is null then
    raise warning '[§3-A-2 FAIL] fn_finalize_day(date) が存在しない';
    fail_count := fail_count + 1;
  end if;
  -- 旧ラッパー（p_date < 当日 なら任意の過去日を通し、遡及加点を許した設計）は撤去済みであること。
  if to_regprocedure('public.fn_finalize_ended_day(date)') is not null then
    raise warning '[§3-A-2 FAIL] 旧ラッパー fn_finalize_ended_day(date) が残っている（遡及加点の経路）';
    fail_count := fail_count + 1;
  end if;

  if fail_count > 0 then
    raise exception '§3-A-2 中核RPCのシグネチャ検証 失敗（% 件）', fail_count;
  end if;
  raise notice '=== §3-A-2 中核RPCのシグネチャ PASS ===';
end $$;

-- ============================================================
-- §3-A-3: 経済日付の根拠（profiles.timezone）が正規化されていること（0011 / #1）
--   ACL を閉じても、0011 適用**前**に改ざんされた既存値は残る。RPC はその値を読んで
--   対象日を計算するため、'Asia/Tokyo' 以外が1行でもあると当日確定が継続可能になる。
--   本アプリは日本のみ配信で timezone を書く実装が無い ＝ 他の値は不正。
-- ============================================================
do $$
declare
  v_bad int;
begin
  select count(*) into v_bad
    from public.profiles
   where timezone is distinct from 'Asia/Tokyo';
  if v_bad > 0 then
    raise exception '§3-A-3 FAIL: timezone が Asia/Tokyo でない profiles 行が % 件ある（0011 の正規化漏れ）', v_bad;
  end if;
  raise notice '=== §3-A-3 経済日付TZの正規化 PASS ===';
end $$;

-- ============================================================
-- §3-A-4: 確定日だけを母数にすること（0012 / fail-closed）
--   0012〜0017: fn_finalize_day の基準値クエリが is_anomaly=false しか要求していないと、直接 INSERT
--   された未確定行（既定 is_finalized=false / is_anomaly=false）が平均に入る。欠損日は
--   除外される仕様なので、窓内に高い total_minutes の行を1つ注入するだけで基準値が上がり、
--   削減量が水増しされて日次上限まで加点できてしまう。
--   0018〜: 基準値は使わないが、「ふだんのSNS時間」R を実測で上方修正する母数（直近7日の
--   中央値）も同じ理由で確定済み・計測あり・異常なしの行に限る。R が上がるほど ◎ を取り
--   やすくなるので、未確定行の注入で R を吊り上げられてはいけない。
--   0011 で直接書込は剥奪したが、REVOKE はテーブルをロックせず、適用前の行も残るため
--   ACL だけでは塞ぎきれない。本質的な防御はこのフィルタ（0005 quest_condition_met の
--   C-2 fail-closed と同じ原則）。
-- ============================================================
do $$
declare
  v_src  text;
  v_body text;
begin
  -- proname ではなく完全シグネチャで引く（同名・別引数の関数を掴まないように）。
  select p.prosrc into v_src
    from pg_proc p
   where p.oid = to_regprocedure('public.fn_finalize_day(date)');
  if v_src is null then
    raise exception '§3-A-4 FAIL: fn_finalize_day(date) が存在しない';
  end if;
  -- 行コメント(--)を除去してから検査する。0012 は説明コメントにも同じ語句を書いている
  -- ため、コメントだけで PASS する偽陽性を防ぐ（＝WHERE 条件の本体を検査する）。
  v_body := regexp_replace(v_src, '--[^\n]*', '', 'g');
  if v_body not like '%and is_finalized = true%' then
    raise exception '§3-A-4 FAIL: fn_finalize_day の母数クエリに is_finalized=true が無い（0012 未適用＝未確定の注入行が効く）';
  end if;
  -- 0018: R の上方修正は「計測あり」の確定日だけを数える（計測なしの 0 分は中央値を下げない。
  --   逆方向の注入にも使えないよう is_measured=true を要求する）。
  if v_body not like '%is_measured = true%' then
    raise exception '§3-A-4 FAIL: fn_finalize_day の R 上方修正が is_measured=true を要求していない（0018 未適用）';
  end if;
  raise notice '=== §3-A-4 確定日のみを母数にする PASS ===';
end $$;

-- ============================================================
-- §3-B: 列レベル GRANT ホワイトリスト（authenticated）
--   正: 許可されているべき列 / 負: 課金通貨・確定フラグ等は不可
-- ============================================================
do $$
declare
  fail_count int := 0;
  -- (table, column, priv, expected) の検証セット
  checks text[][] := array[
    -- == 負（false であるべき）== 経済セキュリティの核心 ==
    array['usage_daily','is_finalized','INSERT','false'],  -- H4-1
    array['usage_daily','is_finalized','UPDATE','false'],  -- H4-1
    array['usage_daily','is_anomaly','INSERT','false'],    -- M4-1
    array['usage_daily','is_anomaly','UPDATE','false'],    -- M4-1
    array['profiles','gem_balance','UPDATE','false'],      -- G-2 課金通貨改ざん防止
    array['profiles','point_balance','UPDATE','false'],    -- G-2
    array['profiles','pooled_points','UPDATE','false'],    -- G-2
    array['profiles','is_linked','UPDATE','false'],        -- G-2
    array['profiles','deleted_at','UPDATE','false'],       -- G-2 / F-03
    array['eggs','growth_points','UPDATE','false'],        -- G-3 即孵化チート防止
    array['eggs','hatched_into','UPDATE','false'],         -- H-1 / C-3 再孵化防止
    array['eggs','rarity','UPDATE','false'],               -- G-3
    array['user_quests','is_completed','UPDATE','false'],  -- C-1 報酬偽造防止
    array['user_quests','reward_granted','UPDATE','false'],-- C-1
    -- 0011 #2: timezone は「経済日付（どの日を確定するか）」の計算根拠＝セキュリティ境界。
    --   クライアントが書けると、東京20時に Pacific/Kiritimati へ変えてサーバーを翌日扱いに
    --   させ、「まだ進行中の日」を確定できる（= 当日確定 = 満額取って使い放題）。
    array['profiles','timezone','UPDATE','false'],
    -- 0011 #4: usage_daily への直接書込は全面剥奪。提出は fn_submit_and_finalize_day
    --   （definer）経由のみ。列GRANTの非対称（INSERT=5列/UPDATE=3列）で PostgREST の
    --   merge-upsert が必ず 42501 になる問題も、書込をサーバーへ寄せることで解消する。
    array['usage_daily','total_minutes','INSERT','false'],
    array['usage_daily','source_mode','INSERT','false'],
    array['usage_daily','total_minutes','UPDATE','false'],
    array['usage_daily','per_app_minutes','UPDATE','false'],
    -- 0018: 「計測できていたか」は提出 RPC の引数で申告する。列を直接書けると
    --   確定後に is_measured を立て直して再評価を狙う経路になる（確定は1回なので実害は
    --   小さいが、提出経路の一本化（0011）を崩さない）。
    array['usage_daily','is_measured','INSERT','false'],
    array['usage_daily','is_measured','UPDATE','false'],
    -- 0018: R（ふだんのSNS時間）は評価 ◎/○/△ の基準。クライアントが直接書けると
    --   R=300 にして ◎ のラインを 150 分に広げられる。申告は fn_set_usual_minutes
    --   （選択肢のみ）経由、上方修正はサーバーだけ。
    array['profiles','usual_minutes','UPDATE','false'],
    array['profiles','usual_minutes_source','UPDATE','false'],
    array['profiles','usual_minutes_updated_at','UPDATE','false'],
    -- 0020: スタンプの数・「最初の3個」の印・たまご便の時計。クライアントが直接書けると、
    --   スタンプを 3 にして卵を作る／時計を巻き戻してプレミアムたまごを何度も受け取れる。
    array['profiles','egg_stamps','UPDATE','false'],
    array['profiles','welcome_eggs_granted_at','UPDATE','false'],
    array['profiles','premium_egg_last_at','UPDATE','false'],
    array['profiles','premium_first_egg_at','UPDATE','false'],
    -- == 正（true であるべき）== 正規の書込み列 ==
    array['profiles','display_name','UPDATE','true'],
    array['eggs','slot_index','UPDATE','true'],
    array['eggs','location','UPDATE','true'],
    array['eggs','is_active','UPDATE','true'],
    array['user_quests','progress','UPDATE','true']
  ];
  c text[];
  actual boolean;
  expected boolean;
begin
  foreach c slice 1 in array checks loop
    actual := has_column_privilege('authenticated', ('public.'||c[1])::regclass, c[2], c[3]);
    expected := c[4]::boolean;
    if actual is distinct from expected then
      raise warning '[§3-B FAIL] authenticated %.% %=% (期待%)', c[1], c[2], c[3], actual, expected;
      fail_count := fail_count + 1;
    end if;
  end loop;

  -- C-2: user_quests へのクライアント INSERT は剥奪済みであるべき（テーブル権限）
  if has_table_privilege('authenticated', 'public.user_quests'::regclass, 'INSERT') then
    raise warning '[§3-B FAIL] authenticated が user_quests に INSERT 可（C-2 クエスト捏造経路）';
    fail_count := fail_count + 1;
  end if;

  -- 0011 #4: usage_daily へのクライアント直接書込は剥奪済みであるべき（テーブル権限）。
  --   提出経路は fn_submit_and_finalize_day（definer）のみ。直接書込が残っていると
  --   「確定前に生データだけ差し替える」抜け道になる。
  if has_table_privilege('authenticated', 'public.usage_daily'::regclass, 'INSERT') then
    raise warning '[§3-B FAIL] authenticated が usage_daily に INSERT 可（0011 提出経路の一本化が破れている）';
    fail_count := fail_count + 1;
  end if;
  if has_table_privilege('authenticated', 'public.usage_daily'::regclass, 'UPDATE') then
    raise warning '[§3-B FAIL] authenticated が usage_daily に UPDATE 可（0011 提出経路の一本化が破れている）';
    fail_count := fail_count + 1;
  end if;

  -- 0011 #1(5次): profiles への INSERT も剥奪済みであるべき。0001 の profiles_insert_own
  --   RLS が残るため、プロフィール行が欠損しているユーザーは任意の timezone 付きで
  --   INSERT でき、UPDATE を塞いでも同じ穴が空く。行生成は 0006 handle_new_user
  --   (definer トリガ) の責務。
  if has_table_privilege('authenticated', 'public.profiles'::regclass, 'INSERT') then
    raise warning '[§3-B FAIL] authenticated が profiles に INSERT 可（任意timezoneで行を作れる＝当日確定の穴）';
    fail_count := fail_count + 1;
  end if;

  -- 0020: egg_grants（卵を配った記録 / 二重付与を防ぐ一意キー）はクライアントから
  --   読めない・書けない。書けると、まだ受け取っていない配達ぶんの記録を先に作って
  --   受け取りを壊せる（読めても実害は小さいが、開ける理由が無い）。
  if has_table_privilege('authenticated', 'public.egg_grants'::regclass, 'SELECT')
     or has_table_privilege('authenticated', 'public.egg_grants'::regclass, 'INSERT')
     or has_table_privilege('authenticated', 'public.egg_grants'::regclass, 'UPDATE')
     or has_table_privilege('authenticated', 'public.egg_grants'::regclass, 'DELETE')
     or has_table_privilege('anon', 'public.egg_grants'::regclass, 'SELECT') then
    raise warning '[§3-B FAIL] クライアントが egg_grants を読める／書ける';
    fail_count := fail_count + 1;
  end if;
  --   id の通し番号も閉じてある（Supabase の既定では anon / authenticated に権限が付く）。
  if has_sequence_privilege('authenticated', 'public.egg_grants_id_seq'::regclass, 'USAGE')
     or has_sequence_privilege('anon', 'public.egg_grants_id_seq'::regclass, 'USAGE') then
    raise warning '[§3-B FAIL] クライアントが egg_grants の通し番号を進められる';
    fail_count := fail_count + 1;
  end if;
  -- 0020: 提供割合のページ（アプリ 1.4.0）が読む表は、ログイン中の人が読める
  --   （読めないと、課金画面からつながる「提供割合」が出せない）。書けてはいけない。
  if not has_table_privilege('authenticated', 'public.drop_tables'::regclass, 'SELECT')
     or not has_table_privilege('authenticated', 'public.app_config'::regclass, 'SELECT') then
    raise warning '[§3-B FAIL] 提供割合の表（drop_tables / app_config）をクライアントが読めない';
    fail_count := fail_count + 1;
  end if;

  if fail_count > 0 then
    raise exception '§3-B 列レベルGRANT検証 失敗（% 件）', fail_count;
  end if;
  raise notice '=== §3-B 列レベルGRANT（課金通貨/確定フラグ/報酬の改ざん封鎖）PASS ===';
end $$;

-- ============================================================
-- §3-C: ランタイム実証（A-5 / H4-1）
--   authenticated ロールで is_finalized 付き INSERT を試み、権限拒否で失敗することを確認。
--   ※ 0011 以降、usage_daily は INSERT 自体が剥奪されたため、拒否はテーブル権限レベルで
--     起きる（0010 までは is_finalized の列権限で起きていた）。どちらでも 42501 で拒否
--     されることに変わりはなく、本ブロックの合否は変わらない。
--   ※ 真の合否判定は §3-B（has_column_privilege / has_table_privilege）。
--     本ブロックは実挙動のデモ（best-effort）。
-- ============================================================
do $$
declare
  ok boolean := false;
begin
  begin
    set local role authenticated;
  exception when others then
    raise notice '  [skip] §3-C: set role authenticated 不可（%）。§3-B が権限を保証済み。', sqlerrm;
    return;
  end;

  begin
    insert into public.usage_daily(user_id, usage_date, total_minutes, per_app_minutes, source_mode, is_finalized)
    values ('00000000-0000-0000-0000-000000000000', current_date, 0, '{}'::jsonb, 'exact-minutes', true);
    -- ここに到達したら偽造成功＝重大欠陥
    raise exception '[§3-C FAIL] authenticated が is_finalized=true 付き行を INSERT できた（H4-1 破れ）';
  exception
    when insufficient_privilege then
      if sqlerrm ilike '%is_finalized%' or sqlerrm ilike '%column%' then
        ok := true;
        raise notice '  [ok] H4-1 ランタイム実証: is_finalized 付き INSERT は列権限拒否（42501 / %）', sqlerrm;
      else
        raise notice '  [info] 42501 だが列メッセージ不一致（RLS等の可能性）: %', sqlerrm;
        ok := true; -- 少なくとも拒否はされた
      end if;
  end;

  reset role;
  if not ok then
    raise exception '[§3-C FAIL] H4-1 ランタイム検証が想定外';
  end if;
  raise notice '=== §3-C H4-1 ランタイム実証 PASS ===';
end $$;

select '✅ permission_check.sql 完了（全ブロック PASS）' as result;
