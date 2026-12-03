-- ================================================================
-- FUNCTIONS — public schema 현재 배포 상태
-- 프로젝트: hptvqangstiaatdtusrg
-- 생성 시각: 2026. 12. 3. PM 6:56:18
-- 생성 스크립트: scripts/pull_schema.js
-- (자동 생성 파일 — 직접 수정하지 마세요)
-- ================================================================

-- 총 170개 함수

-- ----------------------------------------------------------------
-- 함수: _active_rentals_json
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._active_rentals_json(p_game_id integer, p_uid uuid, p_admin boolean)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(
    (
      SELECT jsonb_agg(
        jsonb_build_object(
          'rental_id',   r.rental_id,
          'game_id',     r.game_id,
          'user_id',     CASE WHEN p_admin OR r.user_id = p_uid THEN r.user_id END,
          'renter_name', CASE WHEN p_admin OR r.user_id = p_uid THEN r.renter_name END,
          'type',        r.type,
          'returned_at', r.returned_at,
          'due_date',    r.due_date,
          'borrowed_at', r.borrowed_at,
          -- 2026-10-11: 단체대여(HOLD) 행의 신청 id — 관리자에게만 (대여 현황에서 신청 단위 반납 처리용)
          'request_id',  CASE WHEN p_admin AND r.type = 'HOLD'
                                   AND r.note ~ '^HOLD request:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                              THEN substr(r.note, 14)::uuid END,
          'profiles',    CASE WHEN (p_admin OR r.user_id = p_uid) AND p.id IS NOT NULL
                              THEN jsonb_build_object('name', p.name) END
        )
        ORDER BY r.borrowed_at
      )
      FROM public.rentals r
      LEFT JOIN public.profiles p
        ON (p_admin OR r.user_id = p_uid) AND p.id = r.user_id
      WHERE r.game_id = p_game_id
        AND r.returned_at IS NULL
    ),
    '[]'::jsonb
  );
$function$

-- ----------------------------------------------------------------
-- 함수: _admin_cron_mask
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._admin_cron_mask(p_message text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'pg_temp'
AS $function$
  SELECT CASE WHEN p_message IS NULL THEN NULL
              ELSE left(regexp_replace(p_message, '[A-Za-z0-9_\-\.=+/]{24,}', '[가림]', 'g'), 300) END
$function$

-- ----------------------------------------------------------------
-- 함수: _dues_eligibility
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._dues_eligibility(p_user uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_p public.profiles%ROWTYPE;
BEGIN
  SELECT * INTO v_p FROM public.profiles WHERE id = p_user;
  IF NOT FOUND THEN RETURN 'no_profile'; END IF;
  IF EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = p_user AND role_key IN ('admin', 'executive', 'payment_exempt')) THEN
    RETURN 'exempt';
  END IF;
  IF v_p.is_paid THEN RETURN 'paid'; END IF;
  IF v_p.last_paid_semester IS NOT NULL THEN RETURN 'ok'; END IF;
  IF EXISTS (SELECT 1 FROM public.member_applications
             WHERE student_id = regexp_replace(v_p.student_id, '\D', '', 'g')) THEN
    RETURN 'ok';
  END IF;
  RETURN 'need_form';
END;
$function$

-- ----------------------------------------------------------------
-- 함수: _dues_semester
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._dues_semester(p_at timestamp with time zone DEFAULT now())
 RETURNS text
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT to_char(p_at AT TIME ZONE 'Asia/Seoul', 'YYYY') || '-' ||
         CASE WHEN extract(month FROM p_at AT TIME ZONE 'Asia/Seoul') <= 6 THEN '1' ELSE '2' END;
$function$

-- ----------------------------------------------------------------
-- 함수: _event_calc_fee
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._event_calc_fee(p_pricing jsonb, p_tier text)
 RETURNS integer
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
DECLARE
  v_fee int;
  v_lookup_tier text;
BEGIN
  IF p_pricing IS NULL OR p_pricing = '{}'::jsonb THEN RETURN 0; END IF;
  -- member tier는 non_member 가격을 공유 (UI 단순화: 정회원/비회원/현장결제 3단)
  v_lookup_tier := CASE WHEN p_tier = 'member' THEN 'non_member' ELSE p_tier END;
  v_fee := COALESCE((p_pricing -> 'base' ->> v_lookup_tier)::int, 0);
  RETURN v_fee;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: _event_generate_invite_code
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._event_generate_invite_code()
 RETURNS text
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
DECLARE
  v_chars text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_code text;
  v_attempts int := 0;
  v_exists bool;
BEGIN
  LOOP
    v_code := '';
    FOR i IN 1..4 LOOP
      v_code := v_code || substr(v_chars, 1 + floor(random() * length(v_chars))::int, 1);
    END LOOP;
    v_code := v_code || '-';
    FOR i IN 1..4 LOOP
      v_code := v_code || substr(v_chars, 1 + floor(random() * length(v_chars))::int, 1);
    END LOOP;
    SELECT EXISTS(SELECT 1 FROM public.event_teams WHERE invite_code = v_code) INTO v_exists;
    EXIT WHEN NOT v_exists;
    v_attempts := v_attempts + 1;
    IF v_attempts > 20 THEN RAISE EXCEPTION 'invite_code_generation_failed'; END IF;
  END LOOP;
  RETURN v_code;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: _event_is_full
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._event_is_full(p_event_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
DECLARE
  v_capacity int;
  v_unit text;
  v_count int;
BEGIN
  SELECT capacity, capacity_unit INTO v_capacity, v_unit
    FROM public.events WHERE id = p_event_id;
  IF v_capacity IS NULL THEN RETURN false; END IF;

  IF v_unit = 'team' THEN
    SELECT count(*) INTO v_count FROM public.event_teams
      WHERE event_id = p_event_id AND status != 'cancelled';
  ELSE
    SELECT count(*) INTO v_count FROM public.event_registrations
      WHERE event_id = p_event_id
        AND status IN ('pending','paid');
  END IF;
  RETURN v_count >= v_capacity;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: _event_make_depositor_name
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._event_make_depositor_name(p_event_slug text, p_name text)
 RETURNS text
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
BEGIN
  RETURN p_event_slug || '_' || regexp_replace(p_name, '\s+', '', 'g');
END;
$function$

-- ----------------------------------------------------------------
-- 함수: _fun_my_game_status
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._fun_my_game_status(p_uid uuid)
 RETURNS TABLE(game_id integer, status text, source text, at timestamp with time zone)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  WITH m AS (
    SELECT * FROM public.user_game_marks WHERE user_id = p_uid
  ), rent AS (
    SELECT r.game_id, max(r.borrowed_at) AS at
    FROM public.rentals r
    WHERE r.user_id = p_uid AND r.type = 'RENT' AND r.borrowed_at IS NOT NULL
    GROUP BY r.game_id
  )
  SELECT COALESCE(m.game_id, rent.game_id),
         CASE WHEN m.game_id IS NULL OR rent.at > m.updated_at THEN 'played' ELSE m.status END,
         CASE WHEN m.game_id IS NULL OR rent.at > m.updated_at THEN 'rental' ELSE m.source END,
         CASE WHEN m.game_id IS NULL OR rent.at > m.updated_at THEN rent.at ELSE m.updated_at END
  FROM m FULL JOIN rent ON rent.game_id = m.game_id
$function$

-- ----------------------------------------------------------------
-- 함수: _fun_rating_pool
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._fun_rating_pool()
 RETURNS TABLE(game_id integer, honor boolean)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  WITH base AS (
    SELECT g.id, g.difficulty, o.mode
    FROM public.games g
    LEFT JOIN public.fun_rating_overrides o ON o.game_id = g.id
    WHERE g.retired_at IS NULL AND g.base_game_id IS NULL
      AND ((g.category = '보드게임' AND g.difficulty IS NOT NULL) OR o.mode = 'include')
      AND o.mode IS DISTINCT FROM 'exclude'
  ), inc AS (
    SELECT id FROM base WHERE mode = 'include'
  ), rest AS (
    SELECT id FROM base WHERE mode IS NULL
    ORDER BY difficulty DESC, id
    LIMIT GREATEST(0, 50 - (SELECT count(*) FROM inc))
  )
  SELECT id, true FROM inc
  UNION ALL
  SELECT id, false FROM rest
$function$

-- ----------------------------------------------------------------
-- 함수: _fun_tier_my_json
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._fun_tier_my_json(p_uid uuid, p_template fun_tier_templates)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object(
    'slug', p_template.slug,
    'started', l.started_at IS NOT NULL,
    'started_at', l.started_at,
    'is_public', COALESCE(l.is_public, false),
    'labels', to_jsonb(COALESCE(l.labels, ARRAY['', '', '', '', '']::text[])),
    'updated_at', l.updated_at,
    'last_seq', l.last_seq,
    'placements', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('game_id', p.game_id, 'tier', p.tier, 'pos', p.pos)
                       ORDER BY p.tier, p.pos, p.game_id)
      FROM public.fun_tier_placements p
      JOIN public._fun_tier_pool(p_template.filter) pool ON pool.id = p.game_id
      WHERE p.user_id = p_uid AND p.template_id = p_template.id
    ), '[]'::jsonb),
    'played_elsewhere', COALESCE((
      SELECT jsonb_agg(s.game_id ORDER BY s.game_id)
      FROM public._fun_my_game_status(p_uid) s
      JOIN public._fun_tier_pool(p_template.filter) pool ON pool.id = s.game_id
      WHERE s.status = 'played' AND s.source <> 'tier'
        AND NOT EXISTS (SELECT 1 FROM public.fun_tier_placements p
                        WHERE p.user_id = p_uid AND p.template_id = p_template.id AND p.game_id = s.game_id)
    ), '[]'::jsonb)
  )
  FROM (SELECT 1) one
  LEFT JOIN public.fun_tier_lists l ON l.user_id = p_uid AND l.template_id = p_template.id
$function$

-- ----------------------------------------------------------------
-- 함수: _fun_tier_pool
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._fun_tier_pool(p_filter jsonb)
 RETURNS TABLE(id integer)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT g.id FROM public.games g
  WHERE g.base_game_id IS NULL
    AND (p_filter ->> 'category' IS NULL OR g.category = p_filter ->> 'category')
$function$

-- ----------------------------------------------------------------
-- 함수: _fun_wc_apply_picks
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._fun_wc_apply_picks(p_run fun_worldcup_runs, p_picks jsonb)
 RETURNS integer[]
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_real   integer := (SELECT count(*) FROM unnest(p_run.bracket) x WHERE x IS NOT NULL) - 1;
  v_n      integer;
  v_cur    integer[] := p_run.bracket;
  v_next   integer[];
  v_len    integer;
  v_pair   integer := 0;
  v_idx    integer := 0;
  v_pick   jsonb;
  v_a      integer;
  v_b      integer;
  v_w      integer;
  v_top    integer;
  v_bottom integer;
  v_ms     integer;
  v_u      jsonb;
  v_old    public.fun_worldcup_matches%ROWTYPE;
  v_slots  text[] := '{}';
BEGIN
  IF jsonb_typeof(p_picks) IS DISTINCT FROM 'array' OR jsonb_array_length(p_picks) > v_real THEN
    RAISE EXCEPTION '선택 기록이 올바르지 않습니다.';
  END IF;
  v_n := jsonb_array_length(p_picks);

  WHILE cardinality(v_cur) > 1 LOOP
    v_len := cardinality(v_cur);
    v_next := '{}';
    FOR i IN 1 .. v_len / 2 LOOP
      v_a := v_cur[2 * i - 1];
      v_b := v_cur[2 * i];

      IF v_a IS NULL OR v_b IS NULL THEN
        v_next := array_append(v_next, COALESCE(v_a, v_b));
        v_pair := v_pair + 1;
        CONTINUE;
      END IF;

      EXIT WHEN v_idx >= v_n;
      v_pick := p_picks -> v_idx;

      IF jsonb_typeof(v_pick->'w') IS DISTINCT FROM 'number' THEN
        RAISE EXCEPTION '선택 기록이 올바르지 않습니다.';
      END IF;
      v_w := (v_pick->>'w')::integer;
      IF v_w IS DISTINCT FROM v_a AND v_w IS DISTINCT FROM v_b THEN
        RAISE EXCEPTION '선택 기록이 대진과 맞지 않습니다.';
      END IF;

      IF p_run.top_first[v_pair + 1] THEN
        v_top := v_a; v_bottom := v_b;
      ELSE
        v_top := v_b; v_bottom := v_a;
      END IF;

      v_ms := CASE WHEN jsonb_typeof(v_pick->'ms') = 'number'
                   THEN LEAST(GREATEST((v_pick->>'ms')::numeric, 0), 600000)::integer END;
      v_u := CASE WHEN jsonb_typeof(v_pick->'u') = 'array' THEN v_pick->'u' ELSE '[]'::jsonb END;

      SELECT * INTO v_old FROM public.fun_worldcup_matches
      WHERE run_id = p_run.id AND round_size = v_len AND match_no = i;

      IF NOT FOUND THEN
        INSERT INTO public.fun_worldcup_matches
          (run_id, round_size, match_no, top_game_id, bottom_game_id, winner_game_id, picked_top, decide_ms,
           top_unplayed, bottom_unplayed)
        VALUES (p_run.id, v_len, i, v_top, v_bottom, v_w, v_w = v_top, v_ms,
                v_u @> jsonb_build_array(v_top), v_u @> jsonb_build_array(v_bottom));
      ELSIF v_old.top_game_id <> v_top OR v_old.bottom_game_id <> v_bottom OR v_old.winner_game_id <> v_w THEN
        INSERT INTO public.fun_worldcup_undos (run_id, round_size, match_no, top_game_id, bottom_game_id, winner_game_id)
        VALUES (p_run.id, v_len, i, v_old.top_game_id, v_old.bottom_game_id, v_old.winner_game_id);
        UPDATE public.fun_worldcup_matches
        SET top_game_id = v_top, bottom_game_id = v_bottom, winner_game_id = v_w, picked_top = v_w = v_top,
            decide_ms = v_ms, top_unplayed = v_u @> jsonb_build_array(v_top),
            bottom_unplayed = v_u @> jsonb_build_array(v_bottom), created_at = now()
        WHERE run_id = p_run.id AND round_size = v_len AND match_no = i;
      END IF;

      v_slots := array_append(v_slots, v_len || ':' || i);
      v_next := array_append(v_next, v_w);
      v_pair := v_pair + 1;
      v_idx := v_idx + 1;
    END LOOP;

    EXIT WHEN cardinality(v_next) < v_len / 2;
    v_cur := v_next;
  END LOOP;

  WITH gone AS (
    DELETE FROM public.fun_worldcup_matches
    WHERE run_id = p_run.id AND NOT ((round_size || ':' || match_no) = ANY (v_slots))
    RETURNING run_id, round_size, match_no, top_game_id, bottom_game_id, winner_game_id
  )
  INSERT INTO public.fun_worldcup_undos (run_id, round_size, match_no, top_game_id, bottom_game_id, winner_game_id)
  SELECT * FROM gone;

  -- 회원 판: 「안 해봄」(u) · 미리 켜진 표시를 끈 게임(p = 해봤음)을 회원별 표시(user_game_marks)에 반영.
  -- 같은 게임이 여러 대결에 나오면 마지막 대결 기준. 진행분 전체를 매번 다시 보내므로,
  -- 이 판이 시작된 뒤 다른 경로(직접 변경 등)로 바뀐 표시는 덮어쓰지 않는다.
  IF p_run.user_id IS NOT NULL THEN
    INSERT INTO public.user_game_marks AS um (user_id, game_id, status, source, run_id)
    SELECT DISTINCT ON (e.gid) p_run.user_id, e.gid, e.st, 'worldcup', p_run.id
    FROM (
      SELECT a.ord, (x.v)::numeric AS gid_n, k.st
      FROM jsonb_array_elements(p_picks) WITH ORDINALITY AS a(pk, ord)
      CROSS JOIN (VALUES ('u', 'unplayed'), ('p', 'played')) AS k(key, st)
      CROSS JOIN LATERAL jsonb_array_elements(
        CASE WHEN jsonb_typeof(a.pk -> k.key) = 'array' THEN a.pk -> k.key ELSE '[]'::jsonb END) AS x(v)
      WHERE jsonb_typeof(x.v) = 'number'
    ) e0
    CROSS JOIN LATERAL (SELECT e0.ord, e0.st, b.id AS gid
                        FROM unnest(p_run.bracket) AS b(id) WHERE b.id = e0.gid_n) e
    ORDER BY e.gid, e.ord DESC, e.st DESC
    ON CONFLICT (user_id, game_id) DO UPDATE
      SET status = EXCLUDED.status, source = 'worldcup', run_id = EXCLUDED.run_id, updated_at = now()
      WHERE um.status <> EXCLUDED.status
        AND (um.run_id = p_run.id OR um.updated_at < p_run.started_at);
  END IF;

  RETURN v_cur;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: _fun_wc_eligible_runs
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._fun_wc_eligible_runs(p_theme_id uuid, p_scope text)
 RETURNS SETOF fun_worldcup_runs
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT r.*
  FROM public.fun_worldcup_runs r
  WHERE r.theme_id = p_theme_id
    AND r.status = 'finished'
    AND r.weights IS NULL  -- 웨이트 범위를 좁힌 판은 집계 제외 (2026-10-26)
    AND (p_scope = 'all' OR r.is_member)
    AND NOT EXISTS (
      SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = r.user_id AND ur.role_key = 'tester'
    )
$function$

-- ----------------------------------------------------------------
-- 함수: _fun_wc_game_stats
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._fun_wc_game_stats(p_theme_id uuid, p_scope text)
 RETURNS TABLE(game_id integer, wins bigint, losses bigint, appearances bigint, championships bigint, unplayed_wins bigint, unplayed_losses bigint)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  WITH er AS (
    SELECT * FROM public._fun_wc_eligible_runs(p_theme_id, p_scope)
  ),
  any_run AS (
    SELECT r.id
    FROM public.fun_worldcup_runs r
    WHERE r.theme_id = p_theme_id
      AND (p_scope = 'all' OR r.is_member)
      AND NOT EXISTS (
        SELECT 1 FROM public.user_roles ur
        WHERE ur.user_id = r.user_id AND ur.role_key = 'tester'
      )
  ),
  m AS (
    SELECT m.* FROM public.fun_worldcup_matches m JOIN any_run ON any_run.id = m.run_id
  ),
  sides AS (
    SELECT top_game_id AS gid, winner_game_id = top_game_id AS won, top_unplayed AS unplayed FROM m
    UNION ALL
    SELECT bottom_game_id, winner_game_id = bottom_game_id, bottom_unplayed FROM m
  ),
  a AS (SELECT gid, count(*) AS appearances
        FROM (SELECT unnest(bracket) AS gid FROM er) ap WHERE gid IS NOT NULL GROUP BY gid),
  w AS (SELECT gid,
               count(*) FILTER (WHERE won) AS wins,
               count(*) FILTER (WHERE NOT won) AS losses,
               count(*) FILTER (WHERE won AND unplayed) AS u_wins,
               count(*) FILTER (WHERE NOT won AND unplayed) AS u_losses
        FROM sides GROUP BY gid),
  c AS (SELECT champion_game_id AS gid, count(*) AS champs FROM er GROUP BY champion_game_id)
  SELECT gid, COALESCE(w.wins, 0), COALESCE(w.losses, 0), COALESCE(a.appearances, 0), COALESCE(c.champs, 0),
         COALESCE(w.u_wins, 0), COALESCE(w.u_losses, 0)
  FROM w
  FULL JOIN a USING (gid)
  LEFT JOIN c USING (gid)
$function$

-- ----------------------------------------------------------------
-- 함수: _fun_wc_norm_weights
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._fun_wc_norm_weights(p_weights text[])
 RETURNS text[]
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v text[];
BEGIN
  IF p_weights IS NULL OR cardinality(p_weights) = 0 THEN RETURN NULL; END IF;
  IF EXISTS (SELECT 1 FROM unnest(p_weights) x WHERE x IS NULL OR x NOT IN ('w1','w2','w3','w4','w5')) THEN
    RAISE EXCEPTION '웨이트 범위가 올바르지 않습니다.';
  END IF;
  SELECT array_agg(DISTINCT x ORDER BY x) INTO v FROM unnest(p_weights) x;
  IF cardinality(v) = 5 THEN RETURN NULL; END IF;
  RETURN v;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: _fun_wc_pool
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._fun_wc_pool(p_filter jsonb)
 RETURNS SETOF integer
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT g.id
  FROM public.games g
  WHERE g.base_game_id IS NULL  -- 확장판은 본판 없이 비교 대상이 아니므로 제외
    AND (p_filter->>'category' IS NULL OR g.category = p_filter->>'category')
    AND (NOT COALESCE((p_filter->>'rentable_only')::boolean, false) OR COALESCE(g.is_rentable, true))
    AND (NOT COALESCE((p_filter->>'require_image')::boolean, false) OR NULLIF(btrim(g.image), '') IS NOT NULL)
    AND (
      jsonb_typeof(p_filter->'genres_any') IS DISTINCT FROM 'array'
      OR jsonb_array_length(p_filter->'genres_any') = 0
      OR g.genres && ARRAY(SELECT jsonb_array_elements_text(p_filter->'genres_any'))
    )
    AND (p_filter->>'weight_min' IS NULL OR g.difficulty >= (p_filter->>'weight_min')::numeric)
    AND (p_filter->>'weight_max' IS NULL OR g.difficulty <  (p_filter->>'weight_max')::numeric)
    AND (
      jsonb_typeof(p_filter->'tags_any') IS DISTINCT FROM 'array'
      OR jsonb_array_length(p_filter->'tags_any') = 0
      OR EXISTS (
        SELECT 1 FROM public.game_tags gt JOIN public.tags t ON t.id = gt.tag_id
        WHERE gt.game_id = g.id
          AND (gt.confirmed OR gt.source <> 'jev')
          AND t.name IN (SELECT jsonb_array_elements_text(p_filter->'tags_any'))
      )
    )
    AND (
      jsonb_typeof(p_filter->'tags_none') IS DISTINCT FROM 'array'
      OR NOT EXISTS (
        SELECT 1 FROM public.game_tags gt JOIN public.tags t ON t.id = gt.tag_id
        WHERE gt.game_id = g.id
          AND (gt.confirmed OR gt.source <> 'jev')
          AND t.name IN (SELECT jsonb_array_elements_text(p_filter->'tags_none'))
      )
    )
$function$

-- ----------------------------------------------------------------
-- 함수: _fun_wc_pool_for
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._fun_wc_pool_for(p_filter jsonb, p_players integer, p_weights text[])
 RETURNS SETOF integer
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT p.id
  FROM public._fun_wc_pool_for(p_filter, p_players) AS p(id)
  JOIN public.games g ON g.id = p.id
  WHERE p_weights IS NULL OR public._fun_wc_weight_key(g.difficulty) = ANY (p_weights)
$function$

-- ----------------------------------------------------------------
-- 함수: _fun_wc_pool_for
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._fun_wc_pool_for(p_filter jsonb, p_players integer)
 RETURNS SETOF integer
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT p.id
  FROM public._fun_wc_pool(p_filter) AS p(id)
  JOIN public.games g ON g.id = p.id
  WHERE p_players IS NULL
     OR (g.min_players IS NOT NULL AND g.max_players IS NOT NULL
         AND g.min_players <= p_players AND g.max_players >= p_players)
$function$

-- ----------------------------------------------------------------
-- 함수: _fun_wc_weight_key
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._fun_wc_weight_key(p_difficulty numeric)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT CASE
    WHEN p_difficulty IS NULL THEN 'none'
    WHEN p_difficulty < 1.5 THEN 'w1'
    WHEN p_difficulty < 2.0 THEN 'w2'
    WHEN p_difficulty < 2.5 THEN 'w3'
    WHEN p_difficulty < 3.0 THEN 'w4'
    ELSE 'w5'
  END
$function$

-- ----------------------------------------------------------------
-- 함수: _fuzzy_match_games
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._fuzzy_match_games(raw text)
 RETURNS integer[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    SELECT COALESCE(array_agg(x::int), '{}')
    FROM jsonb_array_elements_text(public._match_requested_games(raw) -> 'ids') AS x;
$function$

-- ----------------------------------------------------------------
-- 함수: _match_requested_games
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._match_requested_games(raw text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v_names     jsonb;          -- 정규화 이름 → id (같은 이름이 둘이면 작은 id)
    v_chunk     text;
    v_words     text[];
    v_n         int;
    i           int;
    j           int;
    v_key       text;
    v_id        int;
    v_cnt       int;
    v_found     boolean;
    v_result    int[]  := '{}';
    v_unmatched text[] := '{}';
    c_max_words constant int := 12;   -- 가장 긴 게임 이름의 단어 수보다 넉넉히
    -- 게임 이름이 아닌 군말. 못 찾은 단어로 치지 않는다
    c_stopwords constant text[] := ARRAY[
        '보드게임','게임','확장','확장판','본판','기본판','추천','아무거나','정도','희망',
        '그리고','또는','혹은','등등','부탁드립니다','부탁드려요','원합니다','있으면','가능하면',
        '등','및','외','중','하고','랑','이랑','와','과','개','세트','set'
    ];
BEGIN
    IF raw IS NULL OR btrim(raw) = '' THEN
        RETURN jsonb_build_object('ids', '[]'::jsonb, 'unmatched', '[]'::jsonb);
    END IF;

    SELECT jsonb_object_agg(n, id) INTO v_names
    FROM (
        SELECT DISTINCT ON (n) public._normalize_game_name(name) AS n, id
        FROM public.games
        ORDER BY n, id
    ) t
    WHERE n <> '';

    FOREACH v_chunk IN ARRAY regexp_split_to_array(raw, '[,，\n\r/;、+&]|\s(및|그리고|하고|또는|혹은)\s') LOOP
        v_words := array_remove(regexp_split_to_array(btrim(v_chunk), '\s+'), '');
        v_n := COALESCE(array_length(v_words, 1), 0);
        i := 1;

        WHILE i <= v_n LOOP
            v_found := false;

            -- (1) 가장 긴 단어 묶음부터 이름 정확 일치 (띄어쓰기·구두점·대소문자 무시)
            FOR j IN REVERSE LEAST(v_n, i + c_max_words - 1) .. i LOOP
                v_key := public._normalize_game_name(array_to_string(v_words[i:j], ''));
                CONTINUE WHEN v_key = '';
                v_id := (v_names ->> v_key)::int;
                IF v_id IS NOT NULL THEN
                    v_result := array_append(v_result, v_id);
                    i := j + 1;
                    v_found := true;
                    EXIT;
                END IF;
            END LOOP;

            IF NOT v_found THEN
                v_key := public._normalize_game_name(v_words[i]);
                -- 군말·수량(「2개」「4인」)·빈 칸은 건너뛴다
                IF v_key = '' OR v_key = ANY (c_stopwords)
                   OR v_key ~ '^[0-9~]+(개|인|명|일|박|세트|set)?$' THEN
                    NULL;
                -- (2) 3글자 이상: 그 단어를 품은 본판이 딱 하나일 때만 (「카르타벤추라」처럼 여럿이면 못 찾음)
                ELSIF char_length(v_key) >= 3 THEN
                    SELECT min(id), count(*) INTO v_id, v_cnt
                    FROM public.games
                    WHERE position(v_key IN public._normalize_game_name(name)) > 0
                      AND base_game_id IS NULL;
                    IF v_cnt = 1 THEN
                        v_result := array_append(v_result, v_id);
                    ELSE
                        v_unmatched := array_append(v_unmatched, v_words[i]);
                    END IF;
                ELSE
                    v_unmatched := array_append(v_unmatched, v_words[i]);
                END IF;
                i := i + 1;
            END IF;
        END LOOP;
    END LOOP;

    RETURN jsonb_build_object('ids', to_jsonb(v_result), 'unmatched', to_jsonb(v_unmatched));
END;
$function$

-- ----------------------------------------------------------------
-- 함수: _normalize_game_name
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._normalize_game_name(s text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
    SELECT regexp_replace(lower(COALESCE(s, '')), '[[:space:][:punct:]·、～‘’“”]', '', 'g');
$function$

-- ----------------------------------------------------------------
-- 함수: _parse_duration
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._parse_duration(raw text)
 RETURNS integer
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    IF raw IS NULL OR btrim(raw) = '' THEN RETURN NULL; END IF;
    -- 'N일' 이 여럿이면(범위) 가장 큰 값
    RETURN (SELECT max(m[1]::int) FROM regexp_matches(raw, '(\d+)\s*일', 'g') AS m);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: _parse_fee
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._parse_fee(raw text)
 RETURNS integer
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE v_match text[];
BEGIN
    IF raw IS NULL OR btrim(raw) = '' THEN RETURN NULL; END IF;
    v_match := regexp_match(raw, '(\d+)\s*원');
    IF v_match IS NULL THEN RETURN NULL; END IF;
    RETURN v_match[1]::int;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: _parse_game_count
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._parse_game_count(raw text)
 RETURNS integer
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE v_match text[];
BEGIN
    IF raw IS NULL OR btrim(raw) = '' THEN RETURN NULL; END IF;
    v_match := regexp_match(raw, '(\d+)\s*개');
    IF v_match IS NULL THEN RETURN NULL; END IF;
    RETURN v_match[1]::int;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: _parse_pickup
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._parse_pickup(raw text)
 RETURNS timestamp with time zone
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_date_match text;
    v_time_match text;
    v_ampm       text;
    v_year       int;
    v_month      int;
    v_day        int;
    v_hour       int := 12;
    v_minute     int := 0;
    v_parts      text[];
    v_result     timestamptz;
BEGIN
    IF raw IS NULL OR btrim(raw) = '' THEN RETURN NULL; END IF;

    -- 날짜 추출: YYYY[-./년 ]M[-./월 ]D
    v_date_match := (regexp_match(
        raw,
        '(\d{4})[-./년\s]+(\d{1,2})[-./월\s]+(\d{1,2})'
    ))[1];
    IF v_date_match IS NULL THEN
        -- 매칭 실패
        RETURN NULL;
    END IF;

    v_parts := regexp_match(raw, '(\d{4})[-./년\s]+(\d{1,2})[-./월\s]+(\d{1,2})');
    v_year  := v_parts[1]::int;
    v_month := v_parts[2]::int;
    v_day   := v_parts[3]::int;

    -- 오전/오후 감지
    v_ampm := (regexp_match(raw, '(오전|오후|AM|PM|am|pm)'))[1];

    -- 시간 추출: "14:30" / "14시 30분" / "14시" / "2시"
    v_parts := regexp_match(raw, '(\d{1,2})[:시]\s*(\d{1,2})?');
    IF v_parts IS NOT NULL THEN
        v_hour := v_parts[1]::int;
        IF v_parts[2] IS NOT NULL THEN
            v_minute := v_parts[2]::int;
        END IF;
        IF v_ampm IN ('오후', 'PM', 'pm') AND v_hour < 12 THEN
            v_hour := v_hour + 12;
        ELSIF v_ampm IN ('오전', 'AM', 'am') AND v_hour = 12 THEN
            v_hour := 0;
        END IF;
    END IF;

    BEGIN
        v_result := make_timestamptz(v_year, v_month, v_day, v_hour, v_minute, 0, 'Asia/Seoul');
    EXCEPTION WHEN OTHERS THEN
        RETURN NULL;
    END;
    RETURN v_result;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: _tg_event_set_updated_at
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._tg_event_set_updated_at()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: _user_game_marks_log
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._user_game_marks_log()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF TG_OP = 'INSERT' OR NEW.status IS DISTINCT FROM OLD.status THEN
    INSERT INTO public.user_game_mark_events (user_id, game_id, status, source, run_id, created_at)
    VALUES (NEW.user_id, NEW.game_id, NEW.status, NEW.source, NEW.run_id, NEW.updated_at);
  END IF;
  RETURN NEW;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: add_game_copy
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.add_game_copy(p_game_id integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE v_new_quantity INTEGER;
BEGIN
    IF NOT public.is_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '관리자 권한이 필요합니다.');
    END IF;

    UPDATE public.games
    SET quantity = COALESCE(quantity, 0) + 1,
        retired_at = NULL  -- 떠난 게임에 재고를 넣으면 되살아난다 (2026-11-29)
    WHERE id = p_game_id
    RETURNING quantity INTO v_new_quantity;

    IF v_new_quantity IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '존재하지 않는 게임입니다.');
    END IF;

    PERFORM public.recalc_game_availability(p_game_id);

    RETURN jsonb_build_object('success', true, 'quantity', v_new_quantity, 'message', '재고가 추가되었습니다. (현재 ' || v_new_quantity || '개)');
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_cancel_dibs
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_cancel_dibs(p_game_id integer, p_rental_id uuid DEFAULT NULL::uuid, p_user_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_target_rental_id UUID;
    v_renter_name TEXT;
    v_user_id UUID;
    v_affected INTEGER;
BEGIN
    IF NOT public.is_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '관리자 권한이 필요합니다.');
    END IF;

    PERFORM 1 FROM public.games WHERE id = p_game_id FOR UPDATE;

    IF p_rental_id IS NOT NULL THEN
        SELECT rental_id, renter_name, user_id INTO v_target_rental_id, v_renter_name, v_user_id
        FROM public.rentals
        WHERE rental_id = p_rental_id AND game_id = p_game_id
          AND type = 'DIBS' AND returned_at IS NULL;
    ELSIF p_user_id IS NOT NULL THEN
        SELECT rental_id, renter_name, user_id INTO v_target_rental_id, v_renter_name, v_user_id
        FROM public.rentals
        WHERE game_id = p_game_id AND user_id = p_user_id
          AND type = 'DIBS' AND returned_at IS NULL
        ORDER BY borrowed_at ASC
        LIMIT 1;
    ELSE
        SELECT COUNT(*) INTO v_affected
        FROM public.rentals
        WHERE game_id = p_game_id AND type = 'DIBS' AND returned_at IS NULL;

        IF v_affected > 1 THEN
            RETURN jsonb_build_object('success', false, 'message', '찜이 여러 건입니다. 취소할 예약을 지정해주세요.');
        END IF;

        SELECT rental_id, renter_name, user_id INTO v_target_rental_id, v_renter_name, v_user_id
        FROM public.rentals
        WHERE game_id = p_game_id AND type = 'DIBS' AND returned_at IS NULL
        LIMIT 1;
    END IF;

    IF v_target_rental_id IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '취소할 찜 기록을 찾을 수 없습니다.');
    END IF;

    UPDATE public.rentals SET returned_at = now()
    WHERE rental_id = v_target_rental_id AND returned_at IS NULL;
    GET DIAGNOSTICS v_affected = ROW_COUNT;

    IF v_affected = 0 THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 처리된 찜입니다.');
    END IF;

    PERFORM public.recalc_game_availability(p_game_id);

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (p_game_id, v_user_id, 'CANCEL_DIBS',
            jsonb_build_object('message', '관리자 찜 취소', 'renter', COALESCE(v_renter_name, 'Unknown'), 'rental_id', v_target_rental_id));

    RETURN jsonb_build_object('success', true, 'message', '찜 취소 완료');
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_clear_dues_proof_images
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_clear_dues_proof_images(p_semester text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_paths jsonb;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  WITH old AS (
    SELECT id, image_path FROM public.dues_proofs
     WHERE semester = p_semester AND source = 'site' AND image_path IS NOT NULL
     FOR UPDATE
  ), cleared AS (
    UPDATE public.dues_proofs SET image_path = NULL WHERE id IN (SELECT id FROM old)
  )
  SELECT coalesce(jsonb_agg(image_path), '[]'::jsonb) INTO v_paths FROM old;
  RETURN jsonb_build_object('success', true, 'paths', v_paths);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_cron_status
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_cron_status(p_limit integer DEFAULT 20)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  c_window constant integer := 2000;  -- 잡별 마지막 실행·실패를 찾을 최근 실행 기록 범위(runid)
  v_limit  integer := least(greatest(coalesce(p_limit, 20), 1), 50);
  v_floor  bigint;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;

  IF to_regclass('cron.job') IS NULL OR to_regclass('cron.job_run_details') IS NULL THEN
    RETURN jsonb_build_object('available', false, 'jobs', '[]'::jsonb, 'recent', '[]'::jsonb, 'window', c_window);
  END IF;

  -- 기본키(runid) 역순 1건 → 하한. 아래 조회는 전부 runid > v_floor 범위 안에서만 (전체 스캔 없음)
  SELECT coalesce(max(d.runid), 0) - c_window INTO v_floor FROM cron.job_run_details d;

  RETURN jsonb_build_object(
    'available', true,
    'window', c_window,
    'now', now(),
    'jobs', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'jobid', j.jobid, 'name', j.jobname, 'schedule', j.schedule, 'active', j.active,
        'last_status', lr.status, 'last_start', lr.start_time, 'last_end', lr.end_time,
        'last_message', CASE WHEN lr.status = 'failed' THEN public._admin_cron_mask(lr.return_message) END,
        'last_fail_at', lf.start_time, 'last_fail_message', public._admin_cron_mask(lf.return_message)
      ) ORDER BY j.jobname NULLS LAST, j.jobid)
      FROM cron.job j
      LEFT JOIN LATERAL (
        SELECT d.status, d.start_time, d.end_time, d.return_message
        FROM cron.job_run_details d
        WHERE d.jobid = j.jobid AND d.runid > v_floor
        ORDER BY d.runid DESC LIMIT 1
      ) lr ON true
      LEFT JOIN LATERAL (
        SELECT d.start_time, d.return_message
        FROM cron.job_run_details d
        WHERE d.jobid = j.jobid AND d.runid > v_floor AND d.status = 'failed'
        ORDER BY d.runid DESC LIMIT 1
      ) lf ON true
    ), '[]'::jsonb),
    'recent', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'runid', x.runid, 'name', j.jobname, 'status', x.status,
        'start', x.start_time, 'end', x.end_time,
        'message', CASE WHEN x.status = 'failed' THEN public._admin_cron_mask(x.return_message) END
      ) ORDER BY x.runid DESC)
      FROM (
        SELECT d.runid, d.jobid, d.status, d.start_time, d.end_time, d.return_message
        FROM cron.job_run_details d
        WHERE d.runid > v_floor
        ORDER BY d.runid DESC LIMIT v_limit
      ) x
      LEFT JOIN cron.job j ON j.jobid = x.jobid
    ), '[]'::jsonb)
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_extend_rentals
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_extend_rentals(p_user_id uuid DEFAULT NULL::uuid, p_renter_name text DEFAULT NULL::text, p_game_id integer DEFAULT NULL::integer, p_rental_id uuid DEFAULT NULL::uuid, p_days integer DEFAULT 7)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_new_due_date TIMESTAMP WITH TIME ZONE;
    r RECORD;
    v_count INTEGER := 0;
BEGIN
    -- [안전장치 0] 관리자 확인
    IF NOT public.is_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '관리자 권한이 필요합니다.', 'count', 0);
    END IF;

    -- [안전장치 1] 타 렌탈 건 침해 방지: 조건이 모두 NULL이면 전체 업데이트 위험이 있으므로 즉시 차단
    IF p_user_id IS NULL AND p_renter_name IS NULL AND p_game_id IS NULL AND p_rental_id IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '연장 대상을 특정할 수 없습니다. (모든 식별자가 비어있음)', 'count', 0);
    END IF;
    -- 오늘(KST) 기준으로 N일을 더한 날의 밤 12시(23:59:59 KST). DB 타임존이 UTC라 KST로 잘라야 한다
    v_new_due_date := (date_trunc('day', now() AT TIME ZONE 'Asia/Seoul')
                       + (COALESCE(p_days, 7) || ' days')::interval
                       + interval '23 hours 59 minutes 59 seconds') AT TIME ZONE 'Asia/Seoul';
    FOR r IN
        SELECT rental_id, game_id, user_id, renter_name
        FROM public.rentals
        WHERE type = 'RENT'
          AND returned_at IS NULL
          AND (p_rental_id IS NULL OR rental_id = p_rental_id)
          AND (p_game_id IS NULL OR game_id = p_game_id)
          -- [안전장치 2] user_id와 renter_name 조건 최적화
          AND (
              (p_user_id IS NOT NULL AND user_id = p_user_id) OR
              (p_user_id IS NULL AND p_renter_name IS NOT NULL AND renter_name = p_renter_name) OR
              (p_user_id IS NULL AND p_renter_name IS NULL)
          )
    LOOP
        UPDATE public.rentals SET due_date = v_new_due_date WHERE rental_id = r.rental_id;

        INSERT INTO public.logs (game_id, user_id, action_type, details)
        VALUES (r.game_id, r.user_id, 'EXTEND', jsonb_build_object('message', COALESCE(p_days, 7) || '일 기한 연장', 'days', p_days, 'new_due_date', v_new_due_date, 'renter', COALESCE(r.renter_name, 'Unknown')));

        v_count := v_count + 1;
    END LOOP;

    IF v_count = 0 THEN
        RETURN jsonb_build_object('success', false, 'message', '조건에 맞는 연장할 활성 대여 건이 없습니다. 이미 반납되었거나 대상을 찾을 수 없습니다.', 'count', 0);
    END IF;

    RETURN jsonb_build_object('success', true, 'message', v_count || '건 연장 처리 완료', 'new_due_date', v_new_due_date, 'count', v_count);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_get_rating_override
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_get_rating_override(p_game_id integer)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '권한이 없습니다.'; END IF;
  RETURN (SELECT mode FROM public.fun_rating_overrides WHERE game_id = p_game_id);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_list_dues_proofs
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_list_dues_proofs(p_semester text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_sem text := coalesce(p_semester, public._dues_semester());
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  RETURN jsonb_build_object(
    'semester', v_sem,
    'approved_count', (SELECT count(*) FROM public.dues_proofs WHERE semester = v_sem AND status = 'approved'),
    'images_left', (SELECT count(*) FROM public.dues_proofs WHERE semester = v_sem AND source = 'site' AND image_path IS NOT NULL),
    'application_last_received', (SELECT max(received_at) FROM public.member_applications),
    'application_count', (SELECT count(*) FROM public.member_applications WHERE semester = v_sem),
    'rows', coalesce((
      SELECT jsonb_agg(to_jsonb(r) ORDER BY r.created_at DESC) FROM (
        SELECT d.id, d.user_id, d.student_id, p.name, d.source, d.status, d.reason, d.amount,
               d.account_tail, d.image_path, d.created_at, d.reviewed_at
          FROM public.dues_proofs d LEFT JOIN public.profiles p ON p.id = d.user_id
         WHERE d.semester = v_sem
      ) r), '[]'::jsonb));
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_list_game_info_reports
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_list_game_info_reports(p_status text DEFAULT 'pending'::text, p_limit integer DEFAULT 100)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  IF p_limit < 1 OR p_limit > 500 THEN RAISE EXCEPTION 'p_limit는 1~500 범위여야 합니다.'; END IF;

  RETURN (
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
             'id', r.id, 'game_id', r.game_id, 'game_name', COALESCE(g.name, r.game_name),
             'field', r.field, 'shown_value', r.shown_value, 'note', r.note, 'source', r.source,
             'is_member', r.user_id IS NOT NULL, 'reporter_name', p.name,
             'status', r.status, 'created_at', r.created_at, 'resolved_at', r.resolved_at,
             'current', jsonb_build_object('min_players', g.min_players, 'max_players', g.max_players,
                                           'playingtime', g.playingtime, 'image', g.image)
           ) ORDER BY r.created_at DESC), '[]'::jsonb)
    FROM (
      SELECT * FROM public.game_info_reports
      WHERE p_status IS NULL OR status = p_status
      ORDER BY created_at DESC
      LIMIT p_limit
    ) r
    LEFT JOIN public.games g ON g.id = r.game_id
    LEFT JOIN public.profiles p ON p.id = r.user_id
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_mark_lost
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_mark_lost(p_game_id integer, p_rental_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_target_rental_id UUID;
    v_renter_name TEXT;
    v_user_id UUID;
    v_new_quantity INTEGER;
    v_affected INTEGER;
BEGIN
    IF NOT public.is_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '관리자 권한이 필요합니다.');
    END IF;

    IF p_rental_id IS NOT NULL THEN
        SELECT rental_id, renter_name, user_id INTO v_target_rental_id, v_renter_name, v_user_id
        FROM public.rentals
        WHERE rental_id = p_rental_id AND game_id = p_game_id
          AND type = 'RENT' AND returned_at IS NULL;
    ELSE
        SELECT COUNT(*) INTO v_affected
        FROM public.rentals
        WHERE game_id = p_game_id AND type = 'RENT' AND returned_at IS NULL;

        IF v_affected > 1 THEN
            RETURN jsonb_build_object('success', false, 'message', '여러 건이 대여 중입니다. 분실 대상 대여 건을 지정해주세요.');
        END IF;

        SELECT rental_id, renter_name, user_id INTO v_target_rental_id, v_renter_name, v_user_id
        FROM public.rentals
        WHERE game_id = p_game_id AND type = 'RENT' AND returned_at IS NULL
        LIMIT 1;
    END IF;

    IF v_target_rental_id IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '분실 처리할 활성 대여 건을 찾을 수 없습니다.');
    END IF;

    UPDATE public.rentals SET returned_at = now()
    WHERE rental_id = v_target_rental_id AND returned_at IS NULL;
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected = 0 THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 처리된 대여 건입니다.');
    END IF;

    UPDATE public.games
    SET quantity = GREATEST(COALESCE(quantity, 1) - 1, 0),
        is_rentable = CASE WHEN GREATEST(COALESCE(quantity, 1) - 1, 0) = 0 THEN false ELSE is_rentable END
    WHERE id = p_game_id
    RETURNING quantity INTO v_new_quantity;

    PERFORM public.recalc_game_availability(p_game_id);

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (p_game_id, v_user_id, 'LOST',
            jsonb_build_object('message', '분실 처리', 'renter', COALESCE(v_renter_name, 'Unknown'), 'rental_id', v_target_rental_id, 'remaining_quantity', v_new_quantity));

    RETURN jsonb_build_object(
        'success', true,
        'remaining_quantity', v_new_quantity,
        'message', '분실 처리 완료 (남은 재고 ' || v_new_quantity || '개' ||
                   CASE WHEN v_new_quantity = 0 THEN ', 대여 불가로 전환됨' ELSE '' END || ')'
    );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_owner_reclaim
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_owner_reclaim(p_game_id integer, p_rental_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_name      TEXT;
    v_quantity  INTEGER;
    v_owner     TEXT;
    v_retired   TIMESTAMPTZ;
    v_target    UUID;
    v_prev_user UUID;
    v_prev_name TEXT;
    v_affected  INTEGER;
BEGIN
    IF NOT public.is_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '관리자 권한이 필요합니다.');
    END IF;

    SELECT name, quantity, nullif(btrim(owner), ''), retired_at
    INTO v_name, v_quantity, v_owner, v_retired
    FROM public.games WHERE id = p_game_id FOR UPDATE;

    IF v_name IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '존재하지 않는 게임입니다.');
    END IF;
    IF v_owner IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '소유자가 등록된 게임만 소유자 보관으로 돌릴 수 있습니다.');
    END IF;
    IF v_retired IS NOT NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 떠난 게임입니다.');
    END IF;

    IF p_rental_id IS NOT NULL THEN
        SELECT rental_id, user_id, renter_name INTO v_target, v_prev_user, v_prev_name
        FROM public.rentals
        WHERE rental_id = p_rental_id AND game_id = p_game_id
          AND type = 'RENT' AND returned_at IS NULL;

        IF v_target IS NULL THEN
            RETURN jsonb_build_object('success', false, 'message', '바꿀 대여 기록을 찾을 수 없습니다. (이미 반납되었을 수 있습니다)');
        END IF;

        UPDATE public.rentals
        SET type = 'OWNER',
            due_date = COALESCE(borrowed_at, now()),
            user_id = NULL,
            renter_name = v_owner
        WHERE rental_id = v_target AND type = 'RENT' AND returned_at IS NULL;
        GET DIAGNOSTICS v_affected = ROW_COUNT;
        IF v_affected = 0 THEN
            RETURN jsonb_build_object('success', false, 'message', '이미 처리된 대여 건입니다.');
        END IF;
    ELSE
        IF COALESCE(v_quantity, 0) - public.count_active_occupancy(p_game_id) <= 0 THEN
            RETURN jsonb_build_object('success', false, 'message', '남은 재고가 없습니다. 대여 중인 건을 골라 소유자 보관으로 바꿔 주세요.');
        END IF;

        INSERT INTO public.rentals (game_id, user_id, game_name, renter_name, type, borrowed_at, due_date, source)
        VALUES (p_game_id, NULL, v_name, v_owner, 'OWNER', now(), now(), 'admin')
        RETURNING rental_id INTO v_target;
    END IF;

    PERFORM public.recalc_game_availability(p_game_id);

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (p_game_id, NULL, 'OWNER_RECLAIM',
            jsonb_build_object('rental_id', v_target, 'owner', v_owner, 'by', auth.uid(),
                               'from_rental', p_rental_id IS NOT NULL,
                               'prev_user_id', v_prev_user, 'prev_renter', v_prev_name));

    RETURN jsonb_build_object('success', true, 'rental_id', v_target, 'message', '소유자 보관으로 돌렸습니다.');
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_owner_return
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_owner_return(p_game_id integer, p_rental_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_target   UUID;
    v_owner    TEXT;
    v_count    INTEGER;
    v_affected INTEGER;
BEGIN
    IF NOT public.is_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '관리자 권한이 필요합니다.');
    END IF;

    PERFORM 1 FROM public.games WHERE id = p_game_id FOR UPDATE;

    IF p_rental_id IS NULL THEN
        SELECT COUNT(*) INTO v_count FROM public.rentals
        WHERE game_id = p_game_id AND type = 'OWNER' AND returned_at IS NULL;
        IF v_count > 1 THEN
            RETURN jsonb_build_object('success', false, 'message', '소유자 보관 건이 여러 개입니다. 돌아온 건을 골라 주세요.');
        END IF;
    END IF;

    SELECT rental_id, renter_name INTO v_target, v_owner
    FROM public.rentals
    WHERE game_id = p_game_id AND type = 'OWNER' AND returned_at IS NULL
      AND (p_rental_id IS NULL OR rental_id = p_rental_id)
    LIMIT 1;

    IF v_target IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '소유자 보관 중인 기록을 찾을 수 없습니다.');
    END IF;

    UPDATE public.rentals SET returned_at = now()
    WHERE rental_id = v_target AND type = 'OWNER' AND returned_at IS NULL;
    GET DIAGNOSTICS v_affected = ROW_COUNT;
    IF v_affected = 0 THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 처리된 건입니다.');
    END IF;

    PERFORM public.recalc_game_availability(p_game_id);

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (p_game_id, NULL, 'OWNER_RETURN',
            jsonb_build_object('rental_id', v_target, 'owner', v_owner, 'by', auth.uid()));

    RETURN jsonb_build_object('success', true, 'message', '돌아옴 처리했습니다. 다시 빌릴 수 있습니다.');
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_rent_game
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_rent_game(p_game_id integer, p_renter_name text, p_user_id uuid DEFAULT NULL::uuid, p_rental_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_game_name  TEXT;
    v_quantity   INTEGER;
    v_affected   INTEGER;
    v_target_id  UUID;
    v_due        TIMESTAMPTZ;
    v_expired    BOOLEAN := false;
BEGIN
    IF NOT public.is_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '관리자 권한이 필요합니다.');
    END IF;

    SELECT name, quantity INTO v_game_name, v_quantity
    FROM public.games WHERE id = p_game_id FOR UPDATE;

    IF v_game_name IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '존재하지 않는 게임입니다.');
    END IF;

    -- [중복 차단] 지정한 찜이 이미 대여로 전환돼 있으면(재시도·이중 클릭) 새 대여를 만들지 않는다
    IF p_rental_id IS NOT NULL AND EXISTS (
        SELECT 1 FROM public.rentals
        WHERE rental_id = p_rental_id AND type = 'RENT' AND returned_at IS NULL
    ) THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 대여 처리된 찜입니다.');
    END IF;

    -- [운영 방침] 같은 게임은 1인 1부 — rent_game/dibs_game 과 같은 규칙을 관리자 경로에도 적용
    IF p_user_id IS NOT NULL AND EXISTS (
        SELECT 1 FROM public.rentals
        WHERE game_id = p_game_id AND user_id = p_user_id
          AND type = 'RENT' AND returned_at IS NULL
    ) THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 대여 중인 게임입니다.');
    END IF;

    -- 대상 찜 선정. returned_at IS NULL 필수(부활 차단),
    -- 식별자가 전혀 없으면 남의 찜을 집지 않도록 매칭하지 않는다.
    IF p_rental_id IS NOT NULL THEN
        SELECT rental_id, due_date INTO v_target_id, v_due
        FROM public.rentals
        WHERE rental_id = p_rental_id AND game_id = p_game_id
          AND type = 'DIBS' AND returned_at IS NULL;
    ELSIF p_user_id IS NOT NULL THEN
        SELECT rental_id, due_date INTO v_target_id, v_due
        FROM public.rentals
        WHERE game_id = p_game_id AND user_id = p_user_id
          AND type = 'DIBS' AND returned_at IS NULL
        ORDER BY due_date DESC
        LIMIT 1;
    ELSIF p_renter_name IS NOT NULL THEN
        SELECT rental_id, due_date INTO v_target_id, v_due
        FROM public.rentals
        WHERE game_id = p_game_id AND renter_name = p_renter_name
          AND type = 'DIBS' AND returned_at IS NULL
        ORDER BY due_date DESC
        LIMIT 1;
    END IF;

    IF v_target_id IS NOT NULL THEN
        v_expired := (v_due IS NULL OR v_due <= now());

        -- 만료된 찜은 점유에서 이미 빠져 있다 → 재고를 다시 확인해야 한다
        IF v_expired AND COALESCE(v_quantity, 0) - public.count_active_occupancy(p_game_id) <= 0 THEN
            PERFORM public.recalc_game_availability(p_game_id);
            RETURN jsonb_build_object('success', false, 'message', '찜이 만료되었고 남은 재고가 없습니다. 반납 후 진행해주세요.');
        END IF;

        UPDATE public.rentals
        SET type = 'RENT',
            borrowed_at = now(),
            due_date = now() + interval '7 days',
            renter_name = COALESCE(p_renter_name, renter_name),
            user_id = COALESCE(p_user_id, user_id),
            source = 'admin'
        WHERE rental_id = v_target_id
          AND type = 'DIBS' AND returned_at IS NULL;
        GET DIAGNOSTICS v_affected = ROW_COUNT;
    ELSE
        v_affected := 0;
    END IF;

    IF v_affected = 0 THEN
        IF COALESCE(v_quantity, 0) - public.count_active_occupancy(p_game_id) <= 0 THEN
            PERFORM public.recalc_game_availability(p_game_id);
            RETURN jsonb_build_object('success', false, 'message', '재고가 없습니다.');
        END IF;

        INSERT INTO public.rentals (game_id, user_id, game_name, renter_name, type, borrowed_at, due_date, source)
        VALUES (p_game_id, p_user_id, v_game_name, p_renter_name, 'RENT', now(), now() + interval '7 days', 'admin');
    END IF;

    PERFORM public.recalc_game_availability(p_game_id);

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (p_game_id, p_user_id, 'RENT',
            jsonb_build_object('action', 'ADMIN RENT', 'renter', p_renter_name,
                               'from_expired_dibs', v_expired AND v_affected > 0));

    RETURN jsonb_build_object('success', true, 'message', '대여 완료');
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_restore_game
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_restore_game(p_game_id integer, p_owner text DEFAULT NULL::text, p_quantity integer DEFAULT 1)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_name      TEXT;
    v_old_owner TEXT;
    v_retired   TIMESTAMPTZ;
    v_owner     TEXT := nullif(btrim(p_owner), '');
BEGIN
    IF NOT public.is_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '관리자 권한이 필요합니다.');
    END IF;
    IF p_quantity IS NULL OR p_quantity < 1 OR p_quantity > 20 THEN
        RETURN jsonb_build_object('success', false, 'message', '수량은 1~20개로 적어 주세요.');
    END IF;

    SELECT name, owner, retired_at INTO v_name, v_old_owner, v_retired
    FROM public.games WHERE id = p_game_id FOR UPDATE;

    IF v_name IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '존재하지 않는 게임입니다.');
    END IF;
    IF v_retired IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '떠난 게임이 아닙니다. 재고 추가를 써 주세요.');
    END IF;

    UPDATE public.games
    SET retired_at = NULL, quantity = p_quantity, owner = v_owner
    WHERE id = p_game_id;

    PERFORM public.recalc_game_availability(p_game_id);

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (p_game_id, NULL, 'GAME_RESTORE',
            jsonb_build_object('by', auth.uid(), 'owner_before', v_old_owner, 'owner_after', v_owner,
                               'quantity', p_quantity, 'retired_at', v_retired));

    RETURN jsonb_build_object('success', true, 'message', '「' || v_name || '」을(를) 되살렸습니다. (재고 ' || p_quantity || '개)');
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_retire_game
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_retire_game(p_game_id integer, p_rental_id uuid DEFAULT NULL::uuid, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_name      TEXT;
    v_quantity  INTEGER;
    v_owner     TEXT;
    v_retired   TIMESTAMPTZ;
    v_target    UUID;
    v_occupied  INTEGER;
    v_new_qty   INTEGER;
BEGIN
    IF NOT public.is_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '관리자 권한이 필요합니다.');
    END IF;

    SELECT name, COALESCE(quantity, 0), nullif(btrim(owner), ''), retired_at
    INTO v_name, v_quantity, v_owner, v_retired
    FROM public.games WHERE id = p_game_id FOR UPDATE;

    IF v_name IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '존재하지 않는 게임입니다.');
    END IF;
    IF v_retired IS NOT NULL OR v_quantity <= 0 THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 떠난 게임입니다.');
    END IF;

    v_occupied := public.count_active_occupancy(p_game_id);

    IF p_rental_id IS NOT NULL THEN
        SELECT rental_id INTO v_target FROM public.rentals
        WHERE rental_id = p_rental_id AND game_id = p_game_id
          AND type = 'OWNER' AND returned_at IS NULL;
        IF v_target IS NULL THEN
            RETURN jsonb_build_object('success', false, 'message', '소유자 보관 중인 기록을 찾을 수 없습니다.');
        END IF;
        v_occupied := v_occupied - 1;
    ELSIF v_quantity - v_occupied <= 0 THEN
        RETURN jsonb_build_object('success', false, 'message', '남은 재고가 없습니다. 소유자 보관 건에서 떠난 게임으로 바꿔 주세요.');
    END IF;

    v_new_qty := v_quantity - 1;
    -- 남은 재고보다 점유가 많아지면(다른 대여·단체대여가 걸려 있음) 바꾸지 않는다
    IF v_occupied > v_new_qty THEN
        RETURN jsonb_build_object('success', false, 'message', '다른 대여·예약이 걸려 있어 지금은 뺄 수 없습니다. 반납 뒤 다시 해 주세요.');
    END IF;

    IF v_target IS NOT NULL THEN
        UPDATE public.rentals SET returned_at = now()
        WHERE rental_id = v_target AND type = 'OWNER' AND returned_at IS NULL;
    END IF;

    UPDATE public.games
    SET quantity = v_new_qty,
        retired_at = CASE WHEN v_new_qty = 0 THEN now() ELSE retired_at END
    WHERE id = p_game_id;

    PERFORM public.recalc_game_availability(p_game_id);

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (p_game_id, NULL, 'GAME_RETIRE',
            jsonb_build_object('rental_id', v_target, 'owner', v_owner, 'by', auth.uid(),
                               'note', nullif(btrim(p_note), ''),
                               'remaining_quantity', v_new_qty, 'retired', v_new_qty = 0));

    RETURN jsonb_build_object(
        'success', true, 'remaining_quantity', v_new_qty, 'retired', v_new_qty = 0,
        'message', CASE WHEN v_new_qty = 0 THEN '떠난 게임으로 옮겼습니다. 부원 목록에서 빠집니다.'
                        ELSE '재고 1개를 뺐습니다. (남은 재고 ' || v_new_qty || '개)' END
    );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_return_game
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_return_game(p_game_id integer, p_renter_name text DEFAULT NULL::text, p_user_id uuid DEFAULT NULL::uuid, p_rental_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_affected  INTEGER;
    v_target_id UUID;
    v_game_id   INTEGER;
BEGIN
    IF NOT public.is_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '관리자 권한이 필요합니다.');
    END IF;

    IF p_rental_id IS NOT NULL THEN
        SELECT rental_id, game_id INTO v_target_id, v_game_id
        FROM public.rentals
        WHERE rental_id = p_rental_id AND game_id = p_game_id
          AND type = 'RENT' AND returned_at IS NULL;
    ELSE
        SELECT rental_id, game_id INTO v_target_id, v_game_id
        FROM public.rentals
        WHERE game_id = p_game_id
          AND returned_at IS NULL
          AND type = 'RENT'
          AND (
              (p_user_id IS NOT NULL AND user_id = p_user_id) OR
              (p_user_id IS NULL AND p_renter_name IS NOT NULL AND renter_name = p_renter_name) OR
              (p_user_id IS NULL AND p_renter_name IS NULL)
          )
        ORDER BY borrowed_at ASC
        LIMIT 1;
    END IF;

    IF v_target_id IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '반납할 대여 기록을 찾을 수 없습니다. (이미 반납되었을 수 있습니다)');
    END IF;

    v_game_id := COALESCE(v_game_id, p_game_id);
    PERFORM 1 FROM public.games WHERE id = v_game_id FOR UPDATE;

    UPDATE public.rentals SET returned_at = now()
    WHERE rental_id = v_target_id AND type = 'RENT' AND returned_at IS NULL;
    GET DIAGNOSTICS v_affected = ROW_COUNT;

    IF v_affected = 0 THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 반납 처리된 건입니다.');
    END IF;

    PERFORM public.recalc_game_availability(v_game_id);

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (v_game_id, p_user_id, 'RETURN', jsonb_build_object('action', 'ADMIN RETURN', 'rental_id', v_target_id));

    RETURN jsonb_build_object('success', true, 'message', '반납 완료');
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_review_dues_proof
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_review_dues_proof(p_id uuid, p_action text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_row public.dues_proofs%ROWTYPE;
  v_new text;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  SELECT * INTO v_row FROM public.dues_proofs WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('success', false, 'message', '기록이 없습니다.'); END IF;
  v_new := CASE p_action WHEN 'approve' THEN 'approved' WHEN 'reject' THEN 'rejected' WHEN 'revoke' THEN 'revoked' END;
  IF v_new IS NULL THEN RETURN jsonb_build_object('success', false, 'message', '알 수 없는 동작'); END IF;

  UPDATE public.dues_proofs SET status = v_new, reviewed_by = auth.uid(), reviewed_at = now() WHERE id = p_id;
  IF v_row.user_id IS NOT NULL THEN
    IF v_new = 'approved' THEN
      UPDATE public.profiles SET is_paid = true, last_paid_semester = v_row.semester WHERE id = v_row.user_id;
    ELSIF v_new = 'revoked' THEN
      UPDATE public.profiles SET is_paid = false WHERE id = v_row.user_id;
    END IF;
  END IF;
  INSERT INTO public.logs (user_id, action_type, details)
  VALUES (auth.uid(), 'DUES_PROOF_REVIEW', jsonb_build_object('proof_id', p_id, 'target', v_row.user_id, 'action', p_action));
  RETURN jsonb_build_object('success', true, 'status', v_new);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_set_game_info_report_status
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_set_game_info_report_status(p_id uuid, p_status text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  IF p_status NOT IN ('pending', 'resolved', 'dismissed') THEN RAISE EXCEPTION '상태가 올바르지 않습니다.'; END IF;

  UPDATE public.game_info_reports
  SET status = p_status,
      resolved_at = CASE WHEN p_status = 'pending' THEN NULL ELSE now() END,
      resolved_by = CASE WHEN p_status = 'pending' THEN NULL ELSE auth.uid() END
  WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION '신고를 찾을 수 없습니다.'; END IF;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_set_rating_override
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_set_rating_override(p_game_id integer, p_mode text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '권한이 없습니다.'; END IF;
  IF p_mode IS NULL THEN
    DELETE FROM public.fun_rating_overrides WHERE game_id = p_game_id;
    RETURN NULL;
  END IF;
  IF p_mode NOT IN ('include', 'exclude') THEN RAISE EXCEPTION '분류 값이 올바르지 않습니다.'; END IF;
  INSERT INTO public.fun_rating_overrides (game_id, mode, note)
  VALUES (p_game_id, p_mode, CASE p_mode WHEN 'include' THEN '명예 전략게임' ELSE '전략게임 아님' END)
  ON CONFLICT (game_id) DO UPDATE SET mode = EXCLUDED.mode, note = EXCLUDED.note, updated_at = now();
  RETURN p_mode;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: admin_update_user_roles
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_update_user_roles(p_user_id uuid, p_role_keys text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_operator uuid := auth.uid();
    v_is_super boolean;
    v_privileged constant text[] := ARRAY['admin', 'executive', 'kiosk'];
    v_before text[];
    v_after text[] := COALESCE(p_role_keys, ARRAY[]::text[]);
BEGIN
    IF NOT public.is_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '관리자 권한이 필요합니다.');
    END IF;

    IF p_user_id IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '대상 사용자가 지정되지 않았습니다.');
    END IF;

    v_is_super := EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = v_operator AND role_key = 'admin');

    SELECT COALESCE(array_agg(role_key ORDER BY role_key), ARRAY[]::text[])
      INTO v_before FROM public.user_roles WHERE user_id = p_user_id;

    -- 운영진(admin 아님)은 특권 역할을 주거나 뺄 수 없고, 특권 역할을 가진 회원은 건드릴 수 없다
    IF NOT v_is_super AND (v_before && v_privileged OR v_after && v_privileged) THEN
        INSERT INTO public.logs (user_id, action_type, details)
        VALUES (v_operator, 'SECURITY_ALERT', jsonb_build_object(
            'error', 'Non-admin privileged role change attempt',
            'target_user_id', p_user_id, 'before', v_before, 'requested', v_after));
        RETURN jsonb_build_object('success', false, 'message', '관리자·운영진·키오스크 역할은 관리자(admin)만 바꿀 수 있습니다.');
    END IF;

    DELETE FROM public.user_roles WHERE user_id = p_user_id;

    IF array_length(v_after, 1) > 0 THEN
        INSERT INTO public.user_roles (user_id, role_key)
        SELECT p_user_id, unnest(v_after);
        -- 존재하지 않는 role_key는 FK 제약으로 전체 롤백됨 (기존 역할 보존)
    END IF;

    INSERT INTO public.logs (user_id, action_type, details)
    VALUES (v_operator, 'ROLE_CHANGE', jsonb_build_object(
        'target_user_id', p_user_id, 'before', v_before, 'after', v_after));

    RETURN jsonb_build_object('success', true, 'message', '역할이 수정되었습니다.');
EXCEPTION WHEN foreign_key_violation THEN
    RETURN jsonb_build_object('success', false, 'message', '존재하지 않는 역할이 포함되어 있습니다.');
END;
$function$

-- ----------------------------------------------------------------
-- 함수: cancel_dibs
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cancel_dibs(p_game_id integer, p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE v_affected INTEGER;
BEGIN
    IF auth.uid() IS NULL OR (auth.uid() != p_user_id AND NOT public.is_admin()) THEN
        RETURN jsonb_build_object('success', false, 'message', '권한이 없습니다.');
    END IF;

    PERFORM 1 FROM public.games WHERE id = p_game_id FOR UPDATE;

    UPDATE public.rentals SET returned_at = now()
    WHERE game_id = p_game_id AND user_id = p_user_id
      AND type = 'DIBS' AND returned_at IS NULL;
    GET DIAGNOSTICS v_affected = ROW_COUNT;

    IF v_affected = 0 THEN
        RETURN jsonb_build_object('success', false, 'message', '찜 내역이 없습니다.');
    END IF;

    PERFORM public.recalc_game_availability(p_game_id);

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (p_game_id, p_user_id, 'CANCEL_DIBS', jsonb_build_object('action', 'USER CANCEL DIBS'));

    RETURN jsonb_build_object('success', true, 'message', '찜 취소 완료');
END;
$function$

-- ----------------------------------------------------------------
-- 함수: cancel_rental_request
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cancel_rental_request(p_request_id uuid, p_reason text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
-- 단체대여 신청 취소 (반려와 구분). 수령 전 취소·노쇼·연체 후 미수령 정리에 쓴다.
-- 열린 HOLD 를 전부 닫고 재고를 즉시 돌린다. 신청자 통지 없음. 사유는 선택.
DECLARE
    v_req    public.rental_requests%ROWTYPE;
    v_note   text;
    v_row    uuid;
    v_gid    int;
    v_gids   int[] := '{}';
    v_closed int := 0;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION '관리자 권한이 필요합니다.';
    END IF;

    -- 락 순서: rental_requests → games (confirm·reject·cleanup 과 같다)
    SELECT * INTO v_req FROM public.rental_requests WHERE id = p_request_id FOR UPDATE;
    IF v_req.id IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '요청을 찾을 수 없습니다.');
    END IF;
    IF v_req.status NOT IN ('pending', 'needs_review', 'auto_confirmed', 'manual_confirmed') THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 처리된 요청입니다.');
    END IF;

    v_note := 'HOLD request:' || v_req.id::text;
    FOR v_row, v_gid IN
        SELECT r.rental_id, r.game_id FROM public.rentals r
        WHERE (r.rental_id = ANY(COALESCE(v_req.hold_rental_ids, '{}')) OR r.note = v_note)
          AND r.type = 'HOLD' AND r.returned_at IS NULL
        ORDER BY r.game_id, r.rental_id
    LOOP
        PERFORM 1 FROM public.games WHERE id = v_gid FOR UPDATE;
        UPDATE public.rentals SET returned_at = now()
        WHERE rental_id = v_row AND returned_at IS NULL;
        v_closed := v_closed + 1;
        v_gids := array_append(v_gids, v_gid);
    END LOOP;

    UPDATE public.rental_requests
    SET status = 'cancelled',
        review_note = COALESCE(review_note || ' | ', '') || '취소'
                      || COALESCE(': ' || NULLIF(btrim(p_reason), ''), ''),
        reviewed_by = auth.uid(),
        reviewed_at = now()
    WHERE id = p_request_id;

    FOR v_gid IN SELECT DISTINCT g FROM unnest(v_gids) AS t(g) ORDER BY g LOOP
        PERFORM public.recalc_game_availability(v_gid);
    END LOOP;

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (NULL, auth.uid(), 'RENTAL_REQUEST_CANCEL',
            jsonb_build_object('request_id', p_request_id, 'prior_status', v_req.status,
                               'reason', NULLIF(btrim(p_reason), ''), 'closed_holds', v_closed));

    RETURN jsonb_build_object('success', true, 'closed_holds', v_closed);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: cleanup_expired_dibs
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cleanup_expired_dibs()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_gid        INTEGER;
    v_hold_row   UUID;
    v_req_id     UUID;
    v_hold_ids   UUID[];
    v_dibs_count INTEGER := 0;
    v_hold_count INTEGER := 0;
    v_rejected   INTEGER := 0;
    v_recalced   INTEGER := 0;
    v_n          INTEGER;
BEGIN
    -- [1] 만료 DIBS 정리 — 게임 단위로 games 락 선획득 (락 순서: games→rentals)
    --     2026-10-11: HOLD(단체대여)는 더 이상 자동 종료하지 않는다. 관리자가 return_rental_request 로
    --     반납 처리할 때까지 점유하고, 기한 다음 날부터 관리자 화면에 「단체 연체」로 뜬다.
    --     expired_hold_count 는 호환을 위해 0 으로 계속 돌려준다.
    FOR v_gid IN
        SELECT DISTINCT game_id FROM public.rentals
        WHERE returned_at IS NULL AND type = 'DIBS' AND due_date < now()
        ORDER BY game_id
    LOOP
        PERFORM 1 FROM public.games WHERE id = v_gid FOR UPDATE;

        UPDATE public.rentals SET returned_at = now()
        WHERE game_id = v_gid AND type = 'DIBS' AND returned_at IS NULL AND due_date < now();
        GET DIAGNOSTICS v_n = ROW_COUNT;
        v_dibs_count := v_dibs_count + v_n;
    END LOOP;

    -- [2] needs_review 5일 경과 자동 반려 (2026-08-20 회장 확정 유예)
    --     조건부 UPDATE 선점: 그 사이 관리자가 confirm/reject 했으면 0행 → 건너뜀.
    --     RETURNING이 선점 시점의 hold_rental_ids를 주므로 옛 스냅샷 문제 없음.
    FOR v_req_id IN
        SELECT id FROM public.rental_requests
        WHERE status = 'needs_review'
          AND received_at < now() - interval '5 days'
        ORDER BY received_at
    LOOP
        UPDATE public.rental_requests
        SET status = 'rejected',
            review_note = COALESCE(review_note || ' | ', '') || '자동 반려: 검토 대기 5일 경과',
            reviewed_at = now()
        WHERE id = v_req_id AND status = 'needs_review'
        RETURNING hold_rental_ids INTO v_hold_ids;

        IF NOT FOUND THEN
            CONTINUE;
        END IF;

        FOR v_hold_row, v_gid IN
            SELECT r.rental_id, r.game_id FROM public.rentals r
            WHERE r.rental_id = ANY(COALESCE(v_hold_ids, '{}'))
              AND r.returned_at IS NULL
            ORDER BY r.game_id
        LOOP
            PERFORM 1 FROM public.games WHERE id = v_gid FOR UPDATE;
            UPDATE public.rentals SET returned_at = now()
            WHERE rental_id = v_hold_row AND returned_at IS NULL;
        END LOOP;

        INSERT INTO public.logs (game_id, user_id, action_type, details)
        VALUES (NULL, NULL, 'RENTAL_REQUEST_AUTO_REJECT',
                jsonb_build_object('request_id', v_req_id, 'reason', 'needs_review 5일 경과'));

        v_rejected := v_rejected + 1;
    END LOOP;

    -- [3] 만료 정리분 + 7일 창 진입 HOLD + 타 경로 드리프트 일괄 보정 (needs_review 5일 자동 반려는 유지)
    v_recalced := public.recalc_all_game_availability();

    RETURN jsonb_build_object(
        'success', true,
        'cancelled_count', v_dibs_count,
        'expired_hold_count', v_hold_count,
        'auto_rejected_count', v_rejected,
        'availability_fixed', v_recalced
    );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: confirm_rental_request
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.confirm_rental_request(p_request_id uuid, p_game_ids integer[], p_pickup_at timestamp with time zone, p_duration_days integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_req            public.rental_requests%ROWTYPE;
    v_gid            int;
    v_needed         int;
    v_quantity       int;
    v_game_name      text;
    v_conflict_count int;
    v_conflicts      text[] := '{}';
    v_hold_id        uuid;
    v_hold_ids       uuid[] := '{}';
    v_old_hold       uuid;
    v_old_gids       int[] := '{}';
    v_borrowed_at    timestamptz;
    v_due_date       timestamptz;
    v_note           text;
    v_claimed        int;
    v_open_holds     int;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION '관리자 권한이 필요합니다.';
    END IF;

    -- 신청 행을 잠가 같은 신청의 동시 확정·재확정·반려를 줄 세운다
    -- (락 순서 rental_requests → games: reject_rental_request·cleanup_expired_dibs 와 같다)
    SELECT * INTO v_req FROM public.rental_requests WHERE id = p_request_id FOR UPDATE;
    IF v_req.id IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '요청을 찾을 수 없습니다.');
    END IF;
    -- 2026-10-11: 확정된 신청(auto_confirmed·manual_confirmed)도 게임·날짜 변경 재확정 허용
    IF v_req.status NOT IN ('pending', 'needs_review', 'auto_confirmed', 'manual_confirmed') THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 처리된 요청입니다.');
    END IF;
    -- 확정 건은 아직 열린 HOLD 가 있을 때만 (끝난 대여를 다시 살리지 않는다)
    IF v_req.status IN ('auto_confirmed', 'manual_confirmed') THEN
        SELECT COUNT(*) INTO v_open_holds
        FROM public.rentals r
        WHERE (r.rental_id = ANY(COALESCE(v_req.hold_rental_ids, '{}'))
               OR r.note = 'HOLD request:' || v_req.id::text)
          AND r.type = 'HOLD' AND r.returned_at IS NULL;
        IF v_open_holds = 0 THEN
            RETURN jsonb_build_object('success', false, 'message', '이미 종료된 대여입니다. 다시 확정할 수 없습니다.');
        END IF;
        -- 2026-10-11: 수령 후에는 게임 목록 변경 불가 (실물이 이미 나감). 기간·날짜 조정만 허용
        --   수령일도 고정한다: 수령일을 미래로 옮기면 다음 재확정에서 이 잠금이 풀리는 우회가 생긴다 (%3 검증)
        IF v_req.pickup_at IS NOT NULL AND now() >= v_req.pickup_at
           AND ((SELECT array_agg(x ORDER BY x) FROM unnest(p_game_ids) AS t(x))
                 IS DISTINCT FROM
                (SELECT array_agg(x ORDER BY x) FROM unnest(v_req.matched_game_ids) AS t(x))
                OR date_trunc('minute', p_pickup_at) IS DISTINCT FROM date_trunc('minute', v_req.pickup_at)) THEN  -- 화면 입력은 분 단위
            RETURN jsonb_build_object('success', false, 'message', '수령 후 게임·수령일 변경 불가 — 기간만 조정');
        END IF;
    END IF;
    IF p_pickup_at IS NULL OR p_duration_days IS NULL OR p_duration_days <= 0 THEN
        RETURN jsonb_build_object('success', false, 'message', '수령일/기간이 올바르지 않습니다.');
    END IF;
    IF p_game_ids IS NULL OR array_length(p_game_ids, 1) IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '게임을 한 개 이상 지정하세요.');
    END IF;

    v_borrowed_at := p_pickup_at - interval '24 hours';
    v_due_date    := p_pickup_at + (p_duration_days || ' days')::interval;
    v_note        := 'HOLD request:' || v_req.id::text;

    -- [1패스] 게임별 락(id 오름차순) + 존재·기간 재고 검증
    --   자동 접수(needs_review)가 이미 확보해 둔 이 신청의 HOLD 는 충돌로 세지 않는다.
    --   (아래에서 닫고 새로 만들므로 점유가 이중으로 잡히지 않는다)
    --   주의: 여기서 실패해 RETURN 하면 앞선 UPDATE 도 커밋되므로, 옛 HOLD 종료는 검증·선점 뒤에 한다.
    FOR v_gid, v_needed IN
        SELECT t.gid, COUNT(*)::int FROM unnest(p_game_ids) AS t(gid) GROUP BY t.gid ORDER BY t.gid
    LOOP
        SELECT quantity, name INTO v_quantity, v_game_name
        FROM public.games WHERE id = v_gid FOR UPDATE;
        IF NOT FOUND THEN
            RETURN jsonb_build_object('success', false, 'message', '존재하지 않는 게임이 포함되어 있습니다. (id=' || v_gid || ')');
        END IF;

        SELECT COUNT(*) INTO v_conflict_count
        FROM public.rentals
        WHERE game_id = v_gid
          AND returned_at IS NULL
          AND (
              type = 'RENT'
              OR (type = 'DIBS' AND due_date > now())
              OR type = 'HOLD'
              -- 소유자 보관(OWNER)도 언제 돌아올지 모르므로 끝을 무기한으로 본다 (2026-11-29)
              OR type = 'OWNER'
          )
          -- 반납 처리 전 HOLD 는 기한이 지나도 언제 돌아올지 모르므로 끝을 무기한으로 본다
          -- (GREATEST(due_date, now()) 로는 다음 주 신청과 겹치지 않아 없는 게임에 HOLD 가 잡힌다)
          AND tstzrange(borrowed_at,
                        CASE WHEN type IN ('HOLD', 'OWNER') AND due_date <= now() THEN 'infinity'::timestamptz ELSE due_date END,
                        '[)')
              && tstzrange(v_borrowed_at, v_due_date, '[)')
          AND NOT (rental_id = ANY(COALESCE(v_req.hold_rental_ids, '{}')))
          AND (note IS DISTINCT FROM v_note);

        IF v_conflict_count + v_needed > COALESCE(v_quantity, 0) THEN
            v_conflicts := array_append(v_conflicts, v_game_name);
        END IF;
    END LOOP;

    IF array_length(v_conflicts, 1) > 0 THEN
        RETURN jsonb_build_object(
            'success', false,
            'message', '해당 기간에 재고가 부족한 게임: ' || array_to_string(v_conflicts, ', ') || ' — 게임 또는 기간을 조정해주세요.'
        );
    END IF;

    -- [선점] 크론 자동 반려·다른 관리자와의 경합 차단: 상태 조건부 전이가 성공한 쪽만 진행
    UPDATE public.rental_requests
    SET status = 'manual_confirmed',
        reviewed_by = auth.uid(),
        reviewed_at = now()
    WHERE id = p_request_id AND status = v_req.status;
    GET DIAGNOSTICS v_claimed = ROW_COUNT;
    IF v_claimed = 0 THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 처리된 요청입니다. (동시 처리 감지)');
    END IF;

    -- [정리] 이 신청이 앞서 확보한 HOLD 는 전부 닫는다 (관리자가 게임·기간을 바꿨을 수 있다)
    FOR v_old_hold, v_gid IN
        SELECT r.rental_id, r.game_id FROM public.rentals r
        WHERE (r.rental_id = ANY(COALESCE(v_req.hold_rental_ids, '{}')) OR r.note = v_note)
          AND r.type = 'HOLD' AND r.returned_at IS NULL
        ORDER BY r.game_id
    LOOP
        PERFORM 1 FROM public.games WHERE id = v_gid FOR UPDATE;
        UPDATE public.rentals SET returned_at = now()
        WHERE rental_id = v_old_hold AND returned_at IS NULL;
        v_old_gids := array_append(v_old_gids, v_gid);
    END LOOP;

    -- [2패스] HOLD 생성 (중복 id = 복수 부수 유지, id 오름차순)
    FOR v_gid IN SELECT t.gid FROM unnest(p_game_ids) AS t(gid) ORDER BY t.gid LOOP
        INSERT INTO public.rentals (
            game_id, user_id, game_name, renter_name, type,
            borrowed_at, due_date, source, note
        )
        SELECT v_gid, NULL, g.name, v_req.requester_name, 'HOLD',
               v_borrowed_at, v_due_date, 'form', v_note
        FROM public.games g WHERE g.id = v_gid
        RETURNING rental_id INTO v_hold_id;

        v_hold_ids := array_append(v_hold_ids, v_hold_id);
    END LOOP;

    -- [재계산] 새 HOLD 게임 + 옛 HOLD 를 닫은 게임 (목록에서 빠진 게임 포함)
    FOR v_gid IN
        SELECT DISTINCT gid FROM unnest(p_game_ids || v_old_gids) AS t(gid) ORDER BY gid
    LOOP
        PERFORM public.recalc_game_availability(v_gid);
    END LOOP;

    UPDATE public.rental_requests
    SET matched_game_ids = p_game_ids,
        pickup_at = p_pickup_at,
        duration_days = p_duration_days,
        hold_rental_ids = v_hold_ids
    WHERE id = p_request_id;

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (
        NULL, auth.uid(), 'RENTAL_REQUEST_CONFIRM',
        jsonb_build_object('request_id', p_request_id, 'hold_count', array_length(v_hold_ids, 1),
                           'closed_prior_holds', COALESCE(array_length(v_old_gids, 1), 0))
    );

    RETURN jsonb_build_object('success', true, 'hold_rental_ids', v_hold_ids);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: count_active_occupancy
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.count_active_occupancy(p_game_id integer)
 RETURNS integer
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  SELECT COUNT(*)::int
  FROM public.rentals r
  WHERE r.game_id = p_game_id
    AND r.returned_at IS NULL
    AND (
        r.type = 'RENT'
        OR (r.type = 'DIBS' AND r.due_date > now())
        -- HOLD: 수령 8일 전(borrowed_at = 수령 24시간 전, 선행 7일)부터 반납 처리 전까지. 기한이 지나도 점유
        OR (r.type = 'HOLD'
            AND r.borrowed_at <= now() + interval '7 days')
        -- OWNER: 소유자 보관 — 관리자가 「돌아옴」 처리할 때까지 점유 (2026-11-29)
        OR r.type = 'OWNER'
    );
$function$

-- ----------------------------------------------------------------
-- 함수: dibs_any_copy
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.dibs_any_copy(p_game_id integer, p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$ BEGIN RETURN public.dibs_game(p_game_id, p_user_id); END; $function$

-- ----------------------------------------------------------------
-- 함수: dibs_game
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.dibs_game(p_game_id integer, p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_game_name   TEXT;
    v_quantity    INTEGER;
    v_is_rentable BOOLEAN;
BEGIN
    IF auth.uid() IS NULL OR (auth.uid() != p_user_id AND NOT public.is_admin()) THEN
        RETURN jsonb_build_object('success', false, 'message', '권한이 없습니다.');
    END IF;

    -- 같은 게임에 대한 동시 요청을 직렬화한다
    SELECT name, quantity, is_rentable
    INTO v_game_name, v_quantity, v_is_rentable
    FROM public.games WHERE id = p_game_id FOR UPDATE;

    IF v_game_name IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '존재하지 않는 게임입니다.');
    END IF;

    -- NULL은 기존 UI의 동작과 호환되도록 기본값 true로 취급한다.
    IF NOT COALESCE(v_is_rentable, true) THEN
        RETURN jsonb_build_object('success', false, 'message', '현재 대여할 수 없는 게임입니다.');
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.rentals
        WHERE game_id = p_game_id AND user_id = p_user_id
          AND type = 'DIBS' AND returned_at IS NULL AND due_date > now()
    ) THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 찜한 게임입니다.');
    END IF;

    -- [운영 방침] 같은 게임은 1인 1부 — 대여 중이면 추가 찜 불가
    IF EXISTS (
        SELECT 1 FROM public.rentals
        WHERE game_id = p_game_id AND user_id = p_user_id
          AND type = 'RENT' AND returned_at IS NULL
    ) THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 대여 중인 게임입니다.');
    END IF;

    IF COALESCE(v_quantity, 0) - public.count_active_occupancy(p_game_id) <= 0 THEN
        PERFORM public.recalc_game_availability(p_game_id);
        RETURN jsonb_build_object('success', false, 'message', '재고가 없습니다.');
    END IF;

    INSERT INTO public.rentals (game_id, user_id, game_name, type, borrowed_at, due_date, source)
    VALUES (p_game_id, p_user_id, v_game_name, 'DIBS', now(), now() + interval '30 minutes', 'app');

    PERFORM public.recalc_game_availability(p_game_id);

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (p_game_id, p_user_id, 'DIBS', jsonb_build_object('action', 'DIBS'));

    RETURN jsonb_build_object('success', true, 'message', '찜 완료');
END;
$function$

-- ----------------------------------------------------------------
-- 함수: dues_accounts_for_form
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.dues_accounts_for_form(p_secret text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_expected text;
  v_value    jsonb;
BEGIN
  SELECT value INTO v_expected FROM public.private_config WHERE key = 'gas_shared_secret';
  IF v_expected IS NULL OR coalesce(p_secret, '') <> v_expected THEN
    RETURN '[]'::jsonb;
  END IF;
  SELECT value INTO v_value FROM public.app_config WHERE key = 'dues_account';
  RETURN coalesce(v_value, '[]'::jsonb);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: dues_my_accounts
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.dues_my_accounts()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid   uuid := auth.uid();
  v_value jsonb;
BEGIN
  IF v_uid IS NULL THEN RETURN '[]'::jsonb; END IF;
  IF NOT (public.is_admin() OR public._dues_eligibility(v_uid) = 'ok') THEN
    RETURN '[]'::jsonb;
  END IF;
  SELECT value INTO v_value FROM public.app_config WHERE key = 'dues_account';
  RETURN coalesce(v_value, '[]'::jsonb);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: dues_my_proof_status
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.dues_my_proof_status()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid      uuid := auth.uid();
  v_sem      text := public._dues_semester();
  v_sid      text;
  v_elig     text;
  v_claimed  boolean := false;
  v_latest   jsonb;
  v_today    int;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('eligibility', 'no_profile');
  END IF;
  SELECT regexp_replace(student_id, '\D', '', 'g') INTO v_sid FROM public.profiles WHERE id = v_uid;
  v_elig := public._dues_eligibility(v_uid);

  -- 선납 연결: 같은 학기에 내 학번으로 허가된, 아직 주인 없는 기록
  IF v_elig IN ('ok', 'need_form') AND v_sid <> '' THEN
    UPDATE public.dues_proofs SET user_id = v_uid
     WHERE user_id IS NULL AND student_id = v_sid AND semester = v_sem AND status = 'approved';
    IF FOUND THEN
      UPDATE public.profiles SET is_paid = true, last_paid_semester = v_sem WHERE id = v_uid;
      INSERT INTO public.logs (user_id, action_type, details)
      VALUES (v_uid, 'DUES_PROOF', jsonb_build_object('status', 'approved', 'reason', 'prepaid_claimed', 'semester', v_sem));
      v_claimed := true;
      v_elig := 'paid';
    END IF;
  END IF;

  SELECT jsonb_build_object('status', status, 'reason', reason, 'created_at', created_at)
    INTO v_latest
    FROM public.dues_proofs
   WHERE user_id = v_uid AND semester = v_sem
   ORDER BY created_at DESC LIMIT 1;

  SELECT count(*) INTO v_today FROM public.dues_proofs
   WHERE user_id = v_uid AND status = 'rejected'
     AND created_at >= date_trunc('day', now() AT TIME ZONE 'Asia/Seoul') AT TIME ZONE 'Asia/Seoul';

  RETURN jsonb_build_object(
    'eligibility', v_elig, 'semester', v_sem, 'claimed', v_claimed,
    'latest', v_latest, 'rejected_today', v_today, 'daily_limit', 5);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: dues_submit_proof
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.dues_submit_proof(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid      uuid := auth.uid();
  v_expected text;
  v_sem      text := public._dues_semester();
  v_sid      text;
  v_elig     text;
  v_status   text := p_payload->>'status';
  v_reason   text := p_payload->>'reason';
  v_hash     text := nullif(p_payload->>'file_hash', '');
  v_today    int;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'auth');
  END IF;
  SELECT value INTO v_expected FROM public.private_config WHERE key = 'dues_rpc_secret';
  IF v_expected IS NULL OR coalesce(p_payload->>'secret', '') <> v_expected THEN
    RETURN jsonb_build_object('success', false, 'error', 'forbidden');
  END IF;
  IF v_status NOT IN ('approved', 'pending_review', 'rejected') THEN
    RETURN jsonb_build_object('success', false, 'error', 'bad_status');
  END IF;

  v_elig := public._dues_eligibility(v_uid);
  IF v_elig <> 'ok' THEN
    RETURN jsonb_build_object('success', false, 'error', v_elig);
  END IF;

  SELECT count(*) INTO v_today FROM public.dues_proofs
   WHERE user_id = v_uid AND status = 'rejected'
     AND created_at >= date_trunc('day', now() AT TIME ZONE 'Asia/Seoul') AT TIME ZONE 'Asia/Seoul';
  IF v_today >= 5 THEN
    RETURN jsonb_build_object('success', false, 'error', 'daily_limit');
  END IF;

  SELECT regexp_replace(student_id, '\D', '', 'g') INTO v_sid FROM public.profiles WHERE id = v_uid;

  -- 같은 파일이 이미 쓰였으면 반려 (지난 학기분·다른 사람 것 포함)
  IF v_status = 'approved' AND v_hash IS NOT NULL
     AND EXISTS (SELECT 1 FROM public.dues_proofs WHERE file_hash = v_hash AND status IN ('approved', 'revoked')) THEN
    v_status := 'rejected'; v_reason := 'duplicate';
  END IF;
  -- 이번 학기에 되돌려진 적이 있으면 자동 허가하지 않는다
  IF v_status = 'approved'
     AND EXISTS (SELECT 1 FROM public.dues_proofs WHERE user_id = v_uid AND semester = v_sem AND status = 'revoked') THEN
    v_status := 'pending_review'; v_reason := 'revoked_before';
  END IF;

  INSERT INTO public.dues_proofs (user_id, student_id, semester, source, status, reason, amount, account_tail, image_path, file_hash)
  VALUES (v_uid, v_sid, v_sem, 'site', v_status, v_reason,
          nullif(p_payload->>'amount', '')::int, nullif(p_payload->>'account_tail', ''),
          nullif(p_payload->>'image_path', ''), v_hash);

  IF v_status = 'approved' THEN
    UPDATE public.profiles SET is_paid = true, last_paid_semester = v_sem WHERE id = v_uid;
  END IF;
  INSERT INTO public.logs (user_id, action_type, details)
  VALUES (v_uid, 'DUES_PROOF', jsonb_build_object('status', v_status, 'reason', v_reason, 'semester', v_sem));

  RETURN jsonb_build_object('success', true, 'status', v_status, 'reason', v_reason);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: earn_points
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.earn_points(p_user_id uuid, p_amount integer, p_type text, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    INSERT INTO public.point_transactions (user_id, amount, type, reason) VALUES (p_user_id, p_amount, p_type, p_reason);
    UPDATE public.profiles SET current_points = COALESCE(current_points, 0) + p_amount WHERE id = p_user_id;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: event_admin_register
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.event_admin_register(p_event_id uuid, p_user_id uuid, p_membership_tier text DEFAULT NULL::text, p_team_id uuid DEFAULT NULL::uuid, p_mark_paid boolean DEFAULT false, p_actual_depositor_name text DEFAULT NULL::text, p_note text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_event public.events%ROWTYPE;
  v_profile public.profiles%ROWTYPE;
  v_tier text;
  v_fee int;
  v_reg_id uuid;
  v_depositor text;
  v_status text;
  v_received timestamptz;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'forbidden'; END IF;

  SELECT * INTO v_event FROM public.events WHERE id = p_event_id;
  IF NOT FOUND OR v_event.deleted_at IS NOT NULL THEN RAISE EXCEPTION 'event_not_found'; END IF;

  SELECT * INTO v_profile FROM public.profiles WHERE id = p_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'profile_not_found'; END IF;

  IF EXISTS (SELECT 1 FROM public.event_registrations
             WHERE event_id = p_event_id AND user_id = p_user_id
               AND status NOT IN ('cancelled_unpaid','cancelled_self','cancelled_admin','refunded'))
  THEN
    RAISE EXCEPTION 'duplicate_registration';
  END IF;

  IF p_team_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public.event_teams WHERE id = p_team_id AND event_id = p_event_id) THEN
      RAISE EXCEPTION 'team_not_in_event';
    END IF;
  END IF;

  v_tier := COALESCE(p_membership_tier, public.resolve_membership_tier(p_user_id));
  IF v_tier NOT IN ('paid_member','member','non_member','walk_in','invited') THEN
    RAISE EXCEPTION 'invalid_membership_tier';
  END IF;

  -- [PATCH] walk_in은 행사 설정에서 허용된 경우에만
  IF v_tier = 'walk_in' AND NOT v_event.allow_walk_in THEN
    RAISE EXCEPTION 'walk_in_not_allowed';
  END IF;

  v_fee := public._event_calc_fee(v_event.pricing, v_tier);
  v_depositor := public._event_make_depositor_name(v_event.slug, v_profile.name);

  IF p_mark_paid THEN
    v_status := 'paid';
    v_received := now();
  ELSE
    v_status := 'pending';
    v_received := NULL;
  END IF;

  INSERT INTO public.event_registrations (
    event_id, team_id, user_id,
    applicant_name, applicant_student_id, applicant_phone,
    membership_tier, fee_amount, status,
    payment_deadline_at, payment_received_at,
    expected_depositor_name, actual_depositor_name,
    privacy_consent_at
  ) VALUES (
    p_event_id, p_team_id, p_user_id,
    v_profile.name, v_profile.student_id, v_profile.phone,
    v_tier, v_fee, v_status,
    CASE WHEN p_mark_paid THEN NULL ELSE now() + (v_event.payment_deadline_hours || ' hours')::interval END,
    v_received,
    v_depositor, p_actual_depositor_name,
    now()
  ) RETURNING id INTO v_reg_id;

  INSERT INTO public.event_payment_logs (registration_id, action, amount, note, performed_by)
  VALUES (
    v_reg_id,
    CASE WHEN p_mark_paid THEN 'mark_paid' ELSE 'register_admin' END,
    v_fee, p_note, auth.uid()
  );

  RETURN v_reg_id;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: event_cancel_admin
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.event_cancel_admin(p_registration_id uuid, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_reg public.event_registrations%ROWTYPE;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'forbidden'; END IF;
  SELECT * INTO v_reg FROM public.event_registrations WHERE id = p_registration_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'registration_not_found'; END IF;

  UPDATE public.event_registrations
    SET status = 'cancelled_admin',
        cancelled_at = now(),
        cancel_reason = p_reason
    WHERE id = p_registration_id;

  INSERT INTO public.event_payment_logs (registration_id, action, amount, note, performed_by)
  VALUES (p_registration_id, 'cancel', v_reg.fee_amount, p_reason, auth.uid());
END;
$function$

-- ----------------------------------------------------------------
-- 함수: event_cancel_my_registration
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.event_cancel_my_registration(p_registration_id uuid, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_reg public.event_registrations%ROWTYPE;
  v_event public.events%ROWTYPE;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'auth_required'; END IF;

  SELECT * INTO v_reg FROM public.event_registrations
    WHERE id = p_registration_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'registration_not_found'; END IF;
  IF v_reg.user_id != v_user_id THEN RAISE EXCEPTION 'not_owner'; END IF;
  IF v_reg.status NOT IN ('pending','paid','waitlisted') THEN
    RAISE EXCEPTION 'cannot_cancel_in_status';
  END IF;

  SELECT * INTO v_event FROM public.events WHERE id = v_reg.event_id;
  IF v_event.event_start_at <= now() THEN
    RAISE EXCEPTION 'event_already_started';
  END IF;

  UPDATE public.event_registrations
    SET status = 'cancelled_self',
        cancelled_at = now(),
        cancel_reason = p_reason
    WHERE id = p_registration_id;

  -- 팀장이 취소하면 팀 status를 cancelled로 변경 (팀원도 모두 취소될지는 운영판단)
  IF v_reg.team_id IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM public.event_teams WHERE id = v_reg.team_id AND leader_user_id = v_user_id) THEN
      UPDATE public.event_teams SET status = 'cancelled' WHERE id = v_reg.team_id;
    END IF;
  END IF;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: event_check_in
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.event_check_in(p_registration_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'forbidden'; END IF;
  UPDATE public.event_registrations
    SET checked_in_at = now()
    WHERE id = p_registration_id
      AND status = 'paid';
  IF NOT FOUND THEN RAISE EXCEPTION 'cannot_check_in'; END IF;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: event_create_team
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.event_create_team(p_event_id uuid, p_team_name text, p_size_target integer, p_extra_answers jsonb DEFAULT '{}'::jsonb, p_photo_consent boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_event public.events%ROWTYPE;
  v_profile public.profiles%ROWTYPE;
  v_tier text;
  v_fee int;
  v_full bool;
  v_invite_code text;
  v_team_id uuid;
  v_reg_id uuid;
  v_depositor text;
  v_status text;
  v_deadline timestamptz;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'auth_required'; END IF;
  IF length(COALESCE(p_extra_answers::text,'')) > 4096 THEN
    RAISE EXCEPTION 'extra_answers_too_large';
  END IF;
  IF p_team_name IS NULL OR btrim(p_team_name) = '' THEN RAISE EXCEPTION 'team_name_required'; END IF;
  IF length(p_team_name) > 50 THEN RAISE EXCEPTION 'team_name_too_long'; END IF;
  IF p_size_target IS NULL OR p_size_target < 1 THEN RAISE EXCEPTION 'team_size_invalid'; END IF;

  SELECT * INTO v_event FROM public.events WHERE id = p_event_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'event_not_found'; END IF;
  IF v_event.deleted_at IS NOT NULL THEN RAISE EXCEPTION 'event_deleted'; END IF;
  IF v_event.status != 'recruiting' THEN RAISE EXCEPTION 'event_not_recruiting'; END IF;
  IF now() < v_event.recruit_start_at OR now() > v_event.recruit_end_at THEN
    RAISE EXCEPTION 'event_recruit_window_closed';
  END IF;
  IF v_event.participation_mode = 'individual' THEN
    RAISE EXCEPTION 'event_individual_only';
  END IF;
  IF v_event.team_size_min IS NOT NULL AND p_size_target < v_event.team_size_min THEN
    RAISE EXCEPTION 'team_size_below_min';
  END IF;
  IF v_event.team_size_max IS NOT NULL AND p_size_target > v_event.team_size_max THEN
    RAISE EXCEPTION 'team_size_above_max';
  END IF;

  IF EXISTS (SELECT 1 FROM public.event_registrations
             WHERE event_id = p_event_id AND user_id = v_user_id
               AND status NOT IN ('cancelled_unpaid','cancelled_self','cancelled_admin','refunded'))
  THEN
    RAISE EXCEPTION 'duplicate_registration';
  END IF;

  SELECT * INTO v_profile FROM public.profiles WHERE id = v_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'profile_not_found'; END IF;

  v_tier := public.resolve_membership_tier(v_user_id);
  v_fee := public._event_calc_fee(v_event.pricing, v_tier);

  v_full := public._event_is_full(p_event_id);
  IF v_full THEN
    IF v_event.waitlist_enabled THEN
      v_status := 'waitlisted';
      v_deadline := NULL;
    ELSE
      RAISE EXCEPTION 'event_full';
    END IF;
  ELSE
    v_status := 'pending';
    v_deadline := now() + (v_event.payment_deadline_hours || ' hours')::interval;
  END IF;

  v_invite_code := public._event_generate_invite_code();

  INSERT INTO public.event_teams (event_id, team_name, invite_code, leader_user_id, size_target)
  VALUES (p_event_id, btrim(p_team_name), v_invite_code, v_user_id, p_size_target)
  RETURNING id INTO v_team_id;

  v_depositor := public._event_make_depositor_name(v_event.slug, v_profile.name);

  INSERT INTO public.event_registrations (
    event_id, team_id, user_id,
    applicant_name, applicant_student_id, applicant_phone,
    membership_tier, fee_amount, status,
    payment_deadline_at, expected_depositor_name,
    extra_answers, privacy_consent_at, photo_consent
  ) VALUES (
    p_event_id, v_team_id, v_user_id,
    v_profile.name, v_profile.student_id, v_profile.phone,
    v_tier, v_fee, v_status,
    v_deadline, v_depositor,
    COALESCE(p_extra_answers, '{}'::jsonb),
    CASE WHEN v_event.require_privacy_consent THEN now() ELSE NULL END,
    p_photo_consent
  ) RETURNING id INTO v_reg_id;

  RETURN jsonb_build_object(
    'team_id', v_team_id,
    'invite_code', v_invite_code,
    'registration_id', v_reg_id
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: event_expire_unpaid
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.event_expire_unpaid(p_event_id uuid DEFAULT NULL::uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_count int := 0;
  v_reg record;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'forbidden'; END IF;

  FOR v_reg IN
    SELECT id, fee_amount FROM public.event_registrations
    WHERE status = 'pending'
      AND payment_deadline_at IS NOT NULL
      AND payment_deadline_at < now()
      AND (p_event_id IS NULL OR event_id = p_event_id)
    FOR UPDATE
  LOOP
    UPDATE public.event_registrations
      SET status = 'cancelled_unpaid',
          cancelled_at = now(),
          cancel_reason = 'payment_deadline_exceeded'
      WHERE id = v_reg.id;

    INSERT INTO public.event_payment_logs (registration_id, action, amount, note, performed_by)
    VALUES (v_reg.id, 'expire_unpaid', v_reg.fee_amount, 'auto-expired', auth.uid());

    v_count := v_count + 1;
  END LOOP;

  RETURN v_count;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: event_invite_user
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.event_invite_user(p_event_id uuid, p_user_id uuid, p_note text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_event public.events%ROWTYPE;
  v_profile public.profiles%ROWTYPE;
  v_reg_id uuid;
  v_depositor text;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'forbidden'; END IF;

  SELECT * INTO v_event FROM public.events WHERE id = p_event_id;
  IF NOT FOUND OR v_event.deleted_at IS NOT NULL THEN RAISE EXCEPTION 'event_not_found'; END IF;

  SELECT * INTO v_profile FROM public.profiles WHERE id = p_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'profile_not_found'; END IF;

  IF EXISTS (SELECT 1 FROM public.event_registrations
             WHERE event_id = p_event_id AND user_id = p_user_id
               AND status NOT IN ('cancelled_unpaid','cancelled_self','cancelled_admin','refunded'))
  THEN
    RAISE EXCEPTION 'duplicate_registration';
  END IF;

  v_depositor := public._event_make_depositor_name(v_event.slug, v_profile.name);

  INSERT INTO public.event_registrations (
    event_id, team_id, user_id,
    applicant_name, applicant_student_id, applicant_phone,
    membership_tier, fee_amount, is_invited, status,
    expected_depositor_name,
    privacy_consent_at
  ) VALUES (
    p_event_id, NULL, p_user_id,
    v_profile.name, v_profile.student_id, v_profile.phone,
    'invited', 0, true, 'paid',
    v_depositor,
    now()
  ) RETURNING id INTO v_reg_id;

  INSERT INTO public.event_payment_logs (registration_id, action, amount, note, performed_by)
  VALUES (v_reg_id, 'invite', 0, p_note, auth.uid());

  RETURN v_reg_id;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: event_join_team
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.event_join_team(p_invite_code text, p_extra_answers jsonb DEFAULT '{}'::jsonb, p_photo_consent boolean DEFAULT false)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_team public.event_teams%ROWTYPE;
  v_event public.events%ROWTYPE;
  v_profile public.profiles%ROWTYPE;
  v_tier text;
  v_fee int;
  v_member_count int;
  v_reg_id uuid;
  v_depositor text;
  v_status text;
  v_deadline timestamptz;
  v_full bool;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'auth_required'; END IF;
  IF length(COALESCE(p_extra_answers::text,'')) > 4096 THEN
    RAISE EXCEPTION 'extra_answers_too_large';
  END IF;

  SELECT * INTO v_team FROM public.event_teams
    WHERE invite_code = upper(btrim(p_invite_code)) FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'team_not_found'; END IF;
  IF v_team.status != 'forming' THEN RAISE EXCEPTION 'team_closed'; END IF;

  -- [PATCH] events도 FOR UPDATE 잠금
  SELECT * INTO v_event FROM public.events WHERE id = v_team.event_id FOR UPDATE;
  IF v_event.deleted_at IS NOT NULL THEN RAISE EXCEPTION 'event_deleted'; END IF;
  IF v_event.status != 'recruiting' THEN RAISE EXCEPTION 'event_not_recruiting'; END IF;
  IF now() > v_event.recruit_end_at THEN RAISE EXCEPTION 'event_recruit_window_closed'; END IF;

  IF EXISTS (SELECT 1 FROM public.event_registrations
             WHERE event_id = v_team.event_id AND user_id = v_user_id
               AND status NOT IN ('cancelled_unpaid','cancelled_self','cancelled_admin','refunded'))
  THEN
    RAISE EXCEPTION 'duplicate_registration';
  END IF;

  SELECT count(*) INTO v_member_count FROM public.event_registrations
    WHERE team_id = v_team.id
      AND status NOT IN ('cancelled_unpaid','cancelled_self','cancelled_admin','refunded');
  IF v_member_count >= v_team.size_target THEN RAISE EXCEPTION 'team_full'; END IF;

  SELECT * INTO v_profile FROM public.profiles WHERE id = v_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'profile_not_found'; END IF;

  v_tier := public.resolve_membership_tier(v_user_id);
  v_fee := public._event_calc_fee(v_event.pricing, v_tier);
  v_depositor := public._event_make_depositor_name(v_event.slug, v_profile.name);

  -- [PATCH] 행사 전체 정원 체크 (capacity_unit=person 기준에서 의미; team이면 팀 단위라 신규 인원 추가는 영향 없음)
  IF v_event.capacity_unit = 'person' THEN
    v_full := public._event_is_full(v_team.event_id);
    IF v_full THEN
      IF v_event.waitlist_enabled THEN
        v_status := 'waitlisted';
        v_deadline := NULL;
      ELSE
        RAISE EXCEPTION 'event_full';
      END IF;
    ELSE
      v_status := 'pending';
      v_deadline := now() + (v_event.payment_deadline_hours || ' hours')::interval;
    END IF;
  ELSE
    -- 팀 단위 정원이면 팀 자체는 이미 등록 시점에 정원 체크됨 → 신규 팀원은 항상 pending
    v_status := 'pending';
    v_deadline := now() + (v_event.payment_deadline_hours || ' hours')::interval;
  END IF;

  INSERT INTO public.event_registrations (
    event_id, team_id, user_id,
    applicant_name, applicant_student_id, applicant_phone,
    membership_tier, fee_amount, status,
    payment_deadline_at, expected_depositor_name,
    extra_answers, privacy_consent_at, photo_consent
  ) VALUES (
    v_team.event_id, v_team.id, v_user_id,
    v_profile.name, v_profile.student_id, v_profile.phone,
    v_tier, v_fee, v_status,
    v_deadline, v_depositor,
    COALESCE(p_extra_answers, '{}'::jsonb),
    CASE WHEN v_event.require_privacy_consent THEN now() ELSE NULL END,
    p_photo_consent
  ) RETURNING id INTO v_reg_id;

  IF v_member_count + 1 >= v_team.size_target THEN
    UPDATE public.event_teams SET status = 'complete' WHERE id = v_team.id;
  END IF;

  RETURN v_reg_id;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: event_mark_paid
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.event_mark_paid(p_registration_id uuid, p_actual_depositor_name text DEFAULT NULL::text, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_reg public.event_registrations%ROWTYPE;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'forbidden'; END IF;
  SELECT * INTO v_reg FROM public.event_registrations WHERE id = p_registration_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'registration_not_found'; END IF;
  IF v_reg.status NOT IN ('pending','paid') THEN
    RAISE EXCEPTION 'cannot_mark_paid_in_status';
  END IF;

  UPDATE public.event_registrations
    SET status = 'paid',
        payment_received_at = now(),
        actual_depositor_name = COALESCE(p_actual_depositor_name, actual_depositor_name)
    WHERE id = p_registration_id;

  INSERT INTO public.event_payment_logs (registration_id, action, amount, note, performed_by)
  VALUES (p_registration_id, 'mark_paid', v_reg.fee_amount, p_note, auth.uid());
END;
$function$

-- ----------------------------------------------------------------
-- 함수: event_promote_waitlist
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.event_promote_waitlist(p_registration_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_reg public.event_registrations%ROWTYPE;
  v_event public.events%ROWTYPE;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'forbidden'; END IF;
  SELECT * INTO v_reg FROM public.event_registrations WHERE id = p_registration_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'registration_not_found'; END IF;
  IF v_reg.status != 'waitlisted' THEN RAISE EXCEPTION 'not_waitlisted'; END IF;

  SELECT * INTO v_event FROM public.events WHERE id = v_reg.event_id;

  UPDATE public.event_registrations
    SET status = 'pending',
        payment_deadline_at = now() + (v_event.payment_deadline_hours || ' hours')::interval
    WHERE id = p_registration_id;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: event_public_counts
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.event_public_counts(p_event_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_event      public.events%ROWTYPE;
  v_paid       int := 0;
  v_pending    int := 0;
  v_waitlisted int := 0;
  v_teams      int := 0;
  v_total      int := 0;
BEGIN
  SELECT * INTO v_event FROM public.events WHERE id = p_event_id;
  IF NOT FOUND
     OR (NOT public.is_admin()
         AND (v_event.deleted_at IS NOT NULL OR v_event.status IN ('draft','archived'))) THEN
    RETURN jsonb_build_object('total', 0, 'paid', 0, 'pending', 0, 'waitlisted', 0);
  END IF;

  SELECT
    count(*) FILTER (WHERE status = 'paid'),
    count(*) FILTER (WHERE status = 'pending'),
    count(*) FILTER (WHERE status = 'waitlisted')
  INTO v_paid, v_pending, v_waitlisted
  FROM public.event_registrations
  WHERE event_id = p_event_id;

  -- 정원 단위가 팀이면 진행률 분자는 팀 수 (_event_is_full 과 같은 기준)
  IF v_event.capacity_unit = 'team' THEN
    SELECT count(*) INTO v_teams FROM public.event_teams
      WHERE event_id = p_event_id AND status != 'cancelled';
    v_total := v_teams;
  ELSE
    v_total := v_paid + v_pending;
  END IF;

  RETURN jsonb_build_object(
    'total', v_total, 'paid', v_paid, 'pending', v_pending, 'waitlisted', v_waitlisted
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: event_refund
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.event_refund(p_registration_id uuid, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE v_reg public.event_registrations%ROWTYPE;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'forbidden'; END IF;
  SELECT * INTO v_reg FROM public.event_registrations WHERE id = p_registration_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'registration_not_found'; END IF;
  IF v_reg.status = 'refunded' THEN RAISE EXCEPTION 'already_refunded'; END IF;
  -- 결제 사실은 상태가 아니라 결제 수령 시각으로 판정한다 (결제 → 취소 → 환불 흐름 연결)
  IF v_reg.payment_received_at IS NULL
     OR v_reg.status NOT IN ('paid','cancelled_self','cancelled_admin') THEN
    RAISE EXCEPTION 'not_paid_status';
  END IF;

  UPDATE public.event_registrations
    SET status = 'refunded',
        cancelled_at = COALESCE(cancelled_at, now()),
        cancel_reason = COALESCE(p_note, cancel_reason)
    WHERE id = p_registration_id;

  INSERT INTO public.event_payment_logs (registration_id, action, amount, note, performed_by)
  VALUES (p_registration_id, 'refund', v_reg.fee_amount, p_note, auth.uid());
END;
$function$

-- ----------------------------------------------------------------
-- 함수: event_register_individual
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.event_register_individual(p_event_id uuid, p_extra_answers jsonb DEFAULT '{}'::jsonb, p_photo_consent boolean DEFAULT false)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_event public.events%ROWTYPE;
  v_profile public.profiles%ROWTYPE;
  v_tier text;
  v_fee int;
  v_full bool;
  v_status text;
  v_deadline timestamptz;
  v_reg_id uuid;
  v_depositor text;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'auth_required'; END IF;
  IF length(COALESCE(p_extra_answers::text,'')) > 4096 THEN
    RAISE EXCEPTION 'extra_answers_too_large';
  END IF;

  SELECT * INTO v_event FROM public.events WHERE id = p_event_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'event_not_found'; END IF;
  IF v_event.deleted_at IS NOT NULL THEN RAISE EXCEPTION 'event_deleted'; END IF;
  IF v_event.status != 'recruiting' THEN RAISE EXCEPTION 'event_not_recruiting'; END IF;
  IF now() < v_event.recruit_start_at OR now() > v_event.recruit_end_at THEN
    RAISE EXCEPTION 'event_recruit_window_closed';
  END IF;
  IF v_event.participation_mode = 'team' THEN
    RAISE EXCEPTION 'event_team_only';
  END IF;

  IF EXISTS (SELECT 1 FROM public.event_registrations
             WHERE event_id = p_event_id AND user_id = v_user_id
               AND status NOT IN ('cancelled_unpaid','cancelled_self','cancelled_admin','refunded'))
  THEN
    RAISE EXCEPTION 'duplicate_registration';
  END IF;

  SELECT * INTO v_profile FROM public.profiles WHERE id = v_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'profile_not_found'; END IF;

  v_tier := public.resolve_membership_tier(v_user_id);
  v_fee := public._event_calc_fee(v_event.pricing, v_tier);

  v_full := public._event_is_full(p_event_id);
  IF v_full THEN
    IF v_event.waitlist_enabled THEN
      v_status := 'waitlisted';
      v_deadline := NULL;
    ELSE
      RAISE EXCEPTION 'event_full';
    END IF;
  ELSE
    v_status := 'pending';
    v_deadline := now() + (v_event.payment_deadline_hours || ' hours')::interval;
  END IF;

  v_depositor := public._event_make_depositor_name(v_event.slug, v_profile.name);

  INSERT INTO public.event_registrations (
    event_id, team_id, user_id,
    applicant_name, applicant_student_id, applicant_phone,
    membership_tier, fee_amount, status,
    payment_deadline_at, expected_depositor_name,
    extra_answers, privacy_consent_at, photo_consent
  ) VALUES (
    p_event_id, NULL, v_user_id,
    v_profile.name, v_profile.student_id, v_profile.phone,
    v_tier, v_fee, v_status,
    v_deadline, v_depositor,
    COALESCE(p_extra_answers, '{}'::jsonb),
    CASE WHEN v_event.require_privacy_consent THEN now() ELSE NULL END,
    p_photo_consent
  ) RETURNING id INTO v_reg_id;

  RETURN v_reg_id;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: event_team_preview
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.event_team_preview(p_invite_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_team  public.event_teams%ROWTYPE;
  v_count int;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'auth_required'; END IF;

  SELECT * INTO v_team FROM public.event_teams
    WHERE invite_code = upper(btrim(COALESCE(p_invite_code, '')));
  IF NOT FOUND THEN RETURN NULL; END IF;

  SELECT count(*) INTO v_count FROM public.event_registrations
    WHERE team_id = v_team.id
      AND status NOT IN ('cancelled_unpaid','cancelled_self','cancelled_admin','refunded');

  RETURN jsonb_build_object(
    'id',           v_team.id,
    'event_id',     v_team.event_id,
    'team_name',    v_team.team_name,
    'invite_code',  v_team.invite_code,
    'size_target',  v_team.size_target,
    'status',       v_team.status,
    'member_count', v_count
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: event_unmark_paid
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.event_unmark_paid(p_registration_id uuid, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_reg public.event_registrations%ROWTYPE;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'forbidden'; END IF;
  SELECT * INTO v_reg FROM public.event_registrations WHERE id = p_registration_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'registration_not_found'; END IF;
  IF v_reg.status != 'paid' THEN RAISE EXCEPTION 'not_paid_status'; END IF;

  UPDATE public.event_registrations
    SET status = 'pending',
        payment_received_at = NULL
    WHERE id = p_registration_id;

  INSERT INTO public.event_payment_logs (registration_id, action, amount, note, performed_by)
  VALUES (p_registration_id, 'unmark_paid', v_reg.fee_amount, p_note, auth.uid());
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fix_rental_data_consistency
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fix_rental_data_consistency()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_expired_dibs  INTEGER := 0;
    v_expired_holds INTEGER := 0;
    v_recalced      INTEGER := 0;
    v_dup_active    INTEGER := 0;
BEGIN
    IF NOT public.is_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '관리자 권한이 필요합니다.');
    END IF;

    WITH e AS (
        UPDATE public.rentals SET returned_at = now()
        WHERE type = 'DIBS' AND returned_at IS NULL AND due_date < now()
        RETURNING rental_id
    ) SELECT COUNT(*) INTO v_expired_dibs FROM e;

    -- 2026-10-11: 기한 지난 HOLD 자동 종료 제거 (관리자 반납 처리 전까지 점유). expired_holds_closed 는 0

    v_recalced := public.recalc_all_game_availability();

    -- 같은 사람이 같은 게임을 같은 타입으로 중복 점유한 건 — 보고만 한다
    SELECT COUNT(*) INTO v_dup_active FROM (
        SELECT game_id, user_id, type
        FROM public.rentals
        WHERE returned_at IS NULL AND user_id IS NOT NULL
        GROUP BY game_id, user_id, type
        HAVING COUNT(*) > 1
    ) d;

    RETURN jsonb_build_object(
        'success', true,
        'message', '데이터 정합성 정리 완료',
        'details', jsonb_build_object(
            'expired_dibs_closed', v_expired_dibs,
            'expired_holds_closed', v_expired_holds,
            'availability_recalculated', v_recalced,
            'duplicate_active_groups_found', v_dup_active
        )
    );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_quiz_admin_stats
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_quiz_admin_stats(p_from timestamp with time zone DEFAULT NULL::timestamp with time zone, p_to timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;

  RETURN (
    WITH ranged AS (
      SELECT * FROM public.fun_quiz_responses
      WHERE (p_from IS NULL OR created_at >= p_from) AND (p_to IS NULL OR created_at < p_to)
    ),
    latest AS (
      SELECT DISTINCT ON (user_id) * FROM ranged ORDER BY user_id, created_at DESC
    )
    SELECT jsonb_build_object(
      'responses', (SELECT count(*) FROM ranged),
      'members', (SELECT count(*) FROM latest),
      'by_code', coalesce((SELECT jsonb_object_agg(code, n) FROM (SELECT code, count(*) n FROM latest GROUP BY code) c), '{}'::jsonb),
      'four_avg', (SELECT jsonb_agg(round(avg_v, 3) ORDER BY i) FROM (
          SELECT i, avg(four[i]) avg_v FROM latest, generate_series(1, 4) i GROUP BY i) a),
      'eight_avg', (SELECT jsonb_agg(round(avg_v, 3) ORDER BY i) FROM (
          SELECT i, avg(eight[i]) avg_v FROM latest, generate_series(1, 8) i GROUP BY i) a)
    )
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_quiz_delete_all_mine
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_quiz_delete_all_mine()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_n integer;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  DELETE FROM public.fun_quiz_responses WHERE user_id = v_uid;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  DELETE FROM public.fun_quiz_public WHERE user_id = v_uid;
  RETURN v_n;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_quiz_delete_result
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_quiz_delete_result(p_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  DELETE FROM public.fun_quiz_responses WHERE id = p_id AND user_id = v_uid;
  RETURN FOUND;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_quiz_get_result
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_quiz_get_result(p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_row public.fun_quiz_responses;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  SELECT * INTO v_row FROM public.fun_quiz_responses WHERE id = p_id AND user_id = v_uid;
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN public.fun_quiz_result_json(v_row);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_quiz_my_public
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_quiz_my_public()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  RETURN jsonb_build_object(
    'is_public', coalesce((SELECT is_public FROM public.fun_quiz_public WHERE user_id = v_uid), false),
    'latest', (
      SELECT jsonb_build_object('id', id, 'code', code, 'four', to_jsonb(four), 'created_at', created_at)
      FROM public.fun_quiz_responses WHERE user_id = v_uid ORDER BY created_at DESC LIMIT 1
    )
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_quiz_my_results
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_quiz_my_results()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object('id', id, 'code', code, 'four', to_jsonb(four), 'created_at', created_at)
                     ORDER BY created_at DESC)
    FROM public.fun_quiz_responses WHERE user_id = v_uid
  ), '[]'::jsonb);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_quiz_public_badges
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_quiz_public_badges(p_user_ids uuid[])
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF p_user_ids IS NULL OR cardinality(p_user_ids) = 0 THEN RETURN '{}'::jsonb; END IF;
  IF cardinality(p_user_ids) > 100 THEN RAISE EXCEPTION '한 번에 100명까지만 조회할 수 있습니다.'; END IF;
  RETURN coalesce((
    SELECT jsonb_object_agg(l.user_id::text, jsonb_build_object('code', l.code, 'four', to_jsonb(l.four)))
    FROM (
      SELECT DISTINCT ON (r.user_id) r.user_id, r.code, r.four
      FROM public.fun_quiz_responses r
      JOIN public.fun_quiz_public p ON p.user_id = r.user_id AND p.is_public
      WHERE r.user_id = ANY (p_user_ids)
      ORDER BY r.user_id, r.created_at DESC
    ) l
  ), '{}'::jsonb);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_quiz_result_json
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_quiz_result_json(p_row fun_quiz_responses)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT jsonb_build_object(
    'id', p_row.id,
    'code', p_row.code,
    'four', to_jsonb(p_row.four),
    'eight', to_jsonb(p_row.eight),
    'answers', to_jsonb(p_row.answers),
    'created_at', p_row.created_at,
    'previous', (
      SELECT jsonb_build_object('id', p.id, 'code', p.code, 'four', to_jsonb(p.four), 'created_at', p.created_at)
      FROM public.fun_quiz_responses p
      WHERE p.user_id = p_row.user_id AND p.created_at < p_row.created_at
      ORDER BY p.created_at DESC
      LIMIT 1
    )
  );
$function$

-- ----------------------------------------------------------------
-- 함수: fun_quiz_score
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_quiz_score(p_answers smallint[])
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  -- 문항 19 × 8축(통제·정보·상호작용·편·속도·흐름·몰입·답). 원본 items-easy.csv
  w numeric[] := ARRAY[ARRAY[0,0,0,2,0,0,0,0],ARRAY[0,0,0,0,0,0,2,0],ARRAY[-1,0,0,0,-2,0,0,0],ARRAY[0,0,0,-2,0,0,0,0],ARRAY[0,0,0,0,1,2,0,0],ARRAY[0,2,0,0,0,0,0,0],ARRAY[0,0,0,2,0,0,0,0],ARRAY[0,0,0,0,0,0,0,2],ARRAY[0,0,0,0,0,0,-2,0],ARRAY[-2,0,0,0,0,-2,0,0],ARRAY[0,0,2,0,0,0,0,0],ARRAY[0,0,0,-2,0,0,0,0],ARRAY[0,0,0,0,0,0,0,-2],ARRAY[2,0,0,0,0,0,0,0],ARRAY[1,0,0,0,2,0,0,0],ARRAY[0,-2,0,0,0,0,0,0],ARRAY[0,0,0,0,0,0,0,2],ARRAY[0,0,-2,0,-1,0,0,0],ARRAY[0,0,0,0,0,0,0,-2]]::numeric[];
  -- 표시 4축 × 8축. 가볍게/진지하게 · 사람/판 · 함께/대결 · 정답/창작. 원본 axes.py
  d numeric[] := ARRAY[ARRAY[0.5,0,0,0,1,1,0,0],ARRAY[0,1,1,0,0,0,0,0],ARRAY[0,0,0,1,0,0,0.5,0],ARRAY[0,0,0,0,0,0,0,1]]::numeric[];
  lo text[] := ARRAY['L','P','T','S'];
  hi text[] := ARRAY['D','B','V','C'];
  eight numeric[] := '{}';
  four numeric[] := '{}';
  code text := '';
  s numeric; t numeric; i int; k int;
BEGIN
  IF p_answers IS NULL OR cardinality(p_answers) <> 19 THEN
    RAISE EXCEPTION '응답은 19개여야 합니다.';
  END IF;
  FOR i IN 1..19 LOOP
    IF p_answers[i] IS NULL OR p_answers[i] NOT BETWEEN -2 AND 2 THEN
      RAISE EXCEPTION '응답 값은 -2에서 2 사이여야 합니다.';
    END IF;
  END LOOP;

  FOR k IN 1..8 LOOP
    s := 0; t := 0;
    FOR i IN 1..19 LOOP
      s := s + p_answers[i] * w[i][k];
      t := t + abs(w[i][k]);
    END LOOP;
    eight := eight || CASE WHEN t = 0 THEN 0 ELSE s / (2 * t) END;  -- 응답이 ±2 라 2로 나눈다 → −1~+1
  END LOOP;

  FOR i IN 1..4 LOOP
    s := 0; t := 0;
    FOR k IN 1..8 LOOP
      s := s + d[i][k] * eight[k];
      t := t + abs(d[i][k]);
    END LOOP;
    four := four || (s / t);
    -- 항상 네 글자. 정가운데(0)는 L·P·T·S. 1/3 같은 나눗셈 반올림 오차가 0을 양수로 만들지 않게 1e-9 안쪽은 0으로 본다(웹·설계와 같은 규칙)
    code := code || CASE WHEN s / t > 0.000000001 THEN hi[i] ELSE lo[i] END;
  END LOOP;

  RETURN jsonb_build_object(
    'eight', (SELECT jsonb_agg(round(x, 4)) FROM unnest(eight) x),
    'four',  (SELECT jsonb_agg(round(x, 4)) FROM unnest(four) x),
    'code',  code
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_quiz_set_public
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_quiz_set_public(p_public boolean)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  IF p_public IS NULL THEN RAISE EXCEPTION '공개 여부가 필요합니다.'; END IF;
  INSERT INTO public.fun_quiz_public (user_id, is_public, updated_at)
  VALUES (v_uid, p_public, now())
  ON CONFLICT (user_id) DO UPDATE SET is_public = EXCLUDED.is_public, updated_at = now();
  RETURN p_public;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_quiz_submit
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_quiz_submit(p_answers smallint[], p_consent boolean, p_version text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_score jsonb;
  v_row public.fun_quiz_responses;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  IF p_consent IS NOT TRUE THEN RAISE EXCEPTION '저장 동의가 필요합니다.'; END IF;
  IF EXISTS (SELECT 1 FROM public.fun_quiz_responses
             WHERE user_id = v_uid AND created_at > now() - interval '1 minute') THEN
    RAISE EXCEPTION '잠시 후 다시 제출해 주세요.';
  END IF;

  v_score := public.fun_quiz_score(p_answers);

  INSERT INTO public.fun_quiz_responses (user_id, answers, eight, four, code, version, consented_at)
  VALUES (
    v_uid, p_answers,
    ARRAY(SELECT x::numeric FROM jsonb_array_elements_text(v_score->'eight') x),
    ARRAY(SELECT x::numeric FROM jsonb_array_elements_text(v_score->'four') x),
    v_score->>'code', left(coalesce(p_version, ''), 40), now()
  )
  RETURNING * INTO v_row;

  RETURN public.fun_quiz_result_json(v_row);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_rating_board
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_rating_board()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  WITH pool AS (
    SELECT p.game_id, p.honor, g.name, g.difficulty, g.is_rentable
    FROM public._fun_rating_pool() p JOIN public.games g ON g.id = p.game_id
  ), s AS (
    SELECT r.* FROM public.fun_rating_scores r
    WHERE r.game_id IN (SELECT game_id FROM pool)
      AND NOT EXISTS (SELECT 1 FROM public.user_roles ur WHERE ur.user_id = r.user_id AND ur.role_key = 'tester')
  ), agg AS (
    SELECT game_id,
      count(control) n1, avg(control) a1, count(downtime) n2, avg(downtime) a2,
      count(autonomy) n3, avg(autonomy) a3, count(interaction) n4, avg(interaction) a4,
      count(intuition) n5, avg(intuition) a5, count(design) n6, avg(design) a6,
      count(*) n
    FROM s GROUP BY game_id
  )
  SELECT jsonb_build_object(
    'raters', (SELECT count(DISTINCT user_id) FROM s),
    'min_count', 3,
    'games', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', p.game_id, 'name', p.name, 'weight', p.difficulty,
        'rank', p.rk, 'rentable', COALESCE(p.is_rentable, true), 'honor', p.honor,
        'raters', COALESCE(a.n, 0),
        'n', jsonb_build_object('control', COALESCE(a.n1,0), 'downtime', COALESCE(a.n2,0), 'autonomy', COALESCE(a.n3,0),
                                'interaction', COALESCE(a.n4,0), 'intuition', COALESCE(a.n5,0), 'design', COALESCE(a.n6,0)),
        'avg', jsonb_build_object(
          'control',     CASE WHEN a.n1 >= 3 THEN round(a.a1, 2) END,
          'downtime',    CASE WHEN a.n2 >= 3 THEN round(a.a2, 2) END,
          'autonomy',    CASE WHEN a.n3 >= 3 THEN round(a.a3, 2) END,
          'interaction', CASE WHEN a.n4 >= 3 THEN round(a.a4, 2) END,
          'intuition',   CASE WHEN a.n5 >= 3 THEN round(a.a5, 2) END,
          'design',      CASE WHEN a.n6 >= 3 THEN round(a.a6, 2) END)
      ) ORDER BY p.rk)
      FROM (SELECT pool.*, row_number() OVER (ORDER BY difficulty DESC NULLS LAST, game_id) rk FROM pool) p
      LEFT JOIN agg a ON a.game_id = p.game_id
    ), '[]'::jsonb)
  )
$function$

-- ----------------------------------------------------------------
-- 함수: fun_rating_delete
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_rating_delete(p_game_id integer)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  DELETE FROM public.fun_rating_scores WHERE user_id = v_uid AND game_id = p_game_id;
  DELETE FROM public.user_game_marks WHERE user_id = v_uid AND game_id = p_game_id AND source = 'rating';
  RETURN true;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_rating_my
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_rating_my()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  RETURN COALESCE((
    SELECT jsonb_object_agg(r.game_id::text, jsonb_build_object(
      'control', r.control, 'downtime', r.downtime, 'autonomy', r.autonomy,
      'interaction', r.interaction, 'intuition', r.intuition, 'design', r.design,
      'updated_at', r.updated_at))
    FROM public.fun_rating_scores r WHERE r.user_id = v_uid
  ), '{}'::jsonb);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_rating_save
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_rating_save(p_game_id integer, p_scores jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid  uuid := auth.uid();
  v_keys text[] := ARRAY['control', 'downtime', 'autonomy', 'interaction', 'intuition', 'design'];
  v_k    text;
  v_v    jsonb;
  v_row  public.fun_rating_scores%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  IF jsonb_typeof(p_scores) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION '평가 형식이 올바르지 않습니다.'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public._fun_rating_pool() p WHERE p.game_id = p_game_id) THEN
    RAISE EXCEPTION '평가 대상 게임이 아닙니다.';
  END IF;
  FOR v_k, v_v IN SELECT key, value FROM jsonb_each(p_scores) LOOP
    IF NOT (v_k = ANY (v_keys)) THEN RAISE EXCEPTION '알 수 없는 평가 항목입니다.'; END IF;
    IF jsonb_typeof(v_v) NOT IN ('null', 'number') THEN RAISE EXCEPTION '점수 형식이 올바르지 않습니다.'; END IF;
    IF jsonb_typeof(v_v) = 'number' AND (v_v::numeric NOT IN (1, 2, 3, 4, 5)) THEN
      RAISE EXCEPTION '점수는 1~5 사이여야 합니다.';
    END IF;
  END LOOP;

  IF NOT EXISTS (SELECT 1 FROM jsonb_each(p_scores) WHERE jsonb_typeof(value) = 'number') THEN
    PERFORM public.fun_rating_delete(p_game_id);
    RETURN jsonb_build_object('ok', true, 'mine', NULL);
  END IF;

  INSERT INTO public.fun_rating_scores AS r (user_id, game_id, control, downtime, autonomy, interaction, intuition, design)
  VALUES (v_uid, p_game_id,
    (p_scores ->> 'control')::smallint, (p_scores ->> 'downtime')::smallint, (p_scores ->> 'autonomy')::smallint,
    (p_scores ->> 'interaction')::smallint, (p_scores ->> 'intuition')::smallint, (p_scores ->> 'design')::smallint)
  ON CONFLICT (user_id, game_id) DO UPDATE SET
    control = EXCLUDED.control, downtime = EXCLUDED.downtime, autonomy = EXCLUDED.autonomy,
    interaction = EXCLUDED.interaction, intuition = EXCLUDED.intuition, design = EXCLUDED.design,
    updated_at = now()
  RETURNING * INTO v_row;

  -- 해봄: 이미 played 면 출처를 덮지 않는다. unplayed·없음은 played(rating) 로.
  INSERT INTO public.user_game_marks AS um (user_id, game_id, status, source)
  VALUES (v_uid, p_game_id, 'played', 'rating')
  ON CONFLICT (user_id, game_id) DO UPDATE
    SET status = 'played', source = 'rating', run_id = NULL, updated_at = now()
    WHERE um.status <> 'played';

  RETURN jsonb_build_object('ok', true, 'mine', jsonb_build_object(
    'control', v_row.control, 'downtime', v_row.downtime, 'autonomy', v_row.autonomy,
    'interaction', v_row.interaction, 'intuition', v_row.intuition, 'design', v_row.design,
    'updated_at', v_row.updated_at));
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_tier_admin_reset_labels
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_tier_admin_reset_labels(p_slug text, p_user_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  UPDATE public.fun_tier_lists l
  SET labels = ARRAY['', '', '', '', '']::text[], updated_at = now()
  FROM public.fun_tier_templates t
  WHERE t.slug = p_slug AND l.template_id = t.id AND l.user_id = p_user_id;
  RETURN FOUND;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_tier_admin_stats
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_tier_admin_stats(p_slug text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_t public.fun_tier_templates%ROWTYPE;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  SELECT * INTO v_t FROM public.fun_tier_templates WHERE slug = p_slug;
  IF NOT FOUND THEN RAISE EXCEPTION '티어표를 찾을 수 없습니다.'; END IF;
  RETURN jsonb_build_object(
    'lists', (SELECT count(*) FROM public.fun_tier_lists WHERE template_id = v_t.id),
    'participants', (SELECT count(DISTINCT user_id) FROM public.fun_tier_placements WHERE template_id = v_t.id),
    'public', (SELECT count(*) FROM public.fun_tier_lists WHERE template_id = v_t.id AND is_public),
    'community', CASE WHEN v_t.is_active THEN public.fun_tier_community(p_slug) END
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_tier_community
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_tier_community(p_slug text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_t   public.fun_tier_templates%ROWTYPE;
BEGIN
  SELECT * INTO v_t FROM public.fun_tier_templates WHERE slug = p_slug AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION '티어표를 찾을 수 없습니다.'; END IF;

  RETURN (
    WITH pool AS (
      SELECT pool.id FROM public._fun_tier_pool(v_t.filter) pool
    ),
    votes AS (
      SELECT pl.user_id, pl.game_id, pl.tier,
             (CASE pl.tier WHEN 'S' THEN 5 WHEN 'A' THEN 4 WHEN 'B' THEN 3 WHEN 'C' THEN 2 ELSE 1 END)::numeric AS score
      FROM public.fun_tier_placements pl
      JOIN pool ON pool.id = pl.game_id
      JOIN public.profiles pr ON pr.id = pl.user_id
      WHERE pl.template_id = v_t.id
        AND NOT EXISTS (SELECT 1 FROM public.user_roles ur WHERE ur.user_id = pl.user_id AND ur.role_key = 'tester')
    ),
    mu AS (SELECT COALESCE(avg(score), 3) AS m FROM votes),
    raters AS (
      SELECT v.user_id, count(*) AS n, (avg(v.score) - mu.m) * count(*) / (count(*) + 3.0) AS off
      FROM votes v CROSS JOIN mu GROUP BY v.user_id, mu.m
    ),
    per_game AS (
      SELECT v.game_id, count(*) AS n,
             count(*) FILTER (WHERE v.tier = 'S') AS s, count(*) FILTER (WHERE v.tier = 'A') AS a,
             count(*) FILTER (WHERE v.tier = 'B') AS b, count(*) FILTER (WHERE v.tier = 'C') AS c,
             count(*) FILTER (WHERE v.tier = 'D') AS d,
             avg(v.score) AS raw_avg, avg(v.score - r.off) AS adj_avg
      FROM votes v JOIN raters r ON r.user_id = v.user_id
      GROUP BY v.game_id
    ),
    items AS (
      SELECT g.id, g.name, g.image, g.min_players, g.max_players, g.playingtime,
             COALESCE(pg.n, 0) AS n, pg.s, pg.a, pg.b, pg.c, pg.d, pg.raw_avg, pg.adj_avg,
             CASE WHEN pg.adj_avg IS NULL THEN NULL
                  WHEN pg.adj_avg >= 4.5 THEN 'S' WHEN pg.adj_avg >= 3.5 THEN 'A'
                  WHEN pg.adj_avg >= 2.5 THEN 'B' WHEN pg.adj_avg >= 1.5 THEN 'C' ELSE 'D' END AS tier,
             COALESCE(pg.n, 0) >= v_t.min_sample
               AND (pg.s + pg.a)::numeric / pg.n >= 0.25
               AND (pg.c + pg.d)::numeric / pg.n >= 0.25 AS split
      FROM pool JOIN public.games g ON g.id = pool.id
      LEFT JOIN per_game pg ON pg.game_id = pool.id
    )
    SELECT jsonb_build_object(
      'slug', v_t.slug,
      'title', v_t.title,
      'min_sample', v_t.min_sample,
      'shrink_k', 3,
      'split_share', 0.25,
      'raters', (SELECT count(*) FROM raters),
      'global_mean', (SELECT round(m, 3) FROM mu),
      'my_offset', (SELECT round(off, 3) FROM raters WHERE user_id = v_uid),
      'my_count', (SELECT n FROM raters WHERE user_id = v_uid),
      'items', COALESCE(jsonb_agg(jsonb_build_object(
        'id', i.id, 'name', i.name, 'image', i.image,
        'min_players', i.min_players, 'max_players', i.max_players, 'playingtime', i.playingtime,
        'n', i.n, 'tier', i.tier, 'split', COALESCE(i.split, false),
        'avg', round(i.adj_avg, 3), 'raw_avg', round(i.raw_avg, 3),
        'dist', jsonb_build_object('S', COALESCE(i.s, 0), 'A', COALESCE(i.a, 0), 'B', COALESCE(i.b, 0),
                                   'C', COALESCE(i.c, 0), 'D', COALESCE(i.d, 0))
      ) ORDER BY i.adj_avg DESC NULLS LAST, i.n DESC, i.name), '[]'::jsonb)
    )
    FROM items i
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_tier_get_public
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_tier_get_public(p_slug text, p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid  uuid := auth.uid();
  v_t    public.fun_tier_templates%ROWTYPE;
  v_list public.fun_tier_lists%ROWTYPE;
  v_name text;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  SELECT * INTO v_t FROM public.fun_tier_templates WHERE slug = p_slug AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION '티어표를 찾을 수 없습니다.'; END IF;

  SELECT l.* INTO v_list FROM public.fun_tier_lists l
  WHERE l.user_id = p_user_id AND l.template_id = v_t.id AND (l.is_public OR l.user_id = v_uid);
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT name INTO v_name FROM public.profiles WHERE id = p_user_id;
  IF NOT FOUND THEN RETURN NULL; END IF;

  RETURN jsonb_build_object(
    'user_id', v_list.user_id, 'name', v_name, 'is_me', v_list.user_id = v_uid,
    'is_public', v_list.is_public, 'labels', to_jsonb(v_list.labels), 'updated_at', v_list.updated_at,
    'placements', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('game_id', p.game_id, 'tier', p.tier, 'pos', p.pos)
                       ORDER BY p.tier, p.pos, p.game_id)
      FROM public.fun_tier_placements p
      JOIN public._fun_tier_pool(v_t.filter) pool ON pool.id = p.game_id
      WHERE p.user_id = v_list.user_id AND p.template_id = v_t.id
    ), '[]'::jsonb)
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_tier_get_template
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_tier_get_template(p_slug text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_t public.fun_tier_templates%ROWTYPE;
BEGIN
  SELECT * INTO v_t FROM public.fun_tier_templates WHERE slug = p_slug AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION '티어표를 찾을 수 없습니다.'; END IF;
  RETURN jsonb_build_object(
    'slug', v_t.slug, 'title', v_t.title, 'description', v_t.description, 'min_sample', v_t.min_sample,
    'games', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'id', g.id, 'name', g.name, 'image', g.image,
               'min_players', g.min_players, 'max_players', g.max_players, 'playingtime', g.playingtime)
             ORDER BY g.name)
      FROM public._fun_tier_pool(v_t.filter) pool JOIN public.games g ON g.id = pool.id
    ), '[]'::jsonb)
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_tier_my
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_tier_my(p_slug text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_t   public.fun_tier_templates%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  SELECT * INTO v_t FROM public.fun_tier_templates WHERE slug = p_slug AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION '티어표를 찾을 수 없습니다.'; END IF;
  RETURN public._fun_tier_my_json(v_uid, v_t);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_tier_public_badges
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_tier_public_badges(p_game_id integer, p_user_ids uuid[])
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  IF p_user_ids IS NULL OR cardinality(p_user_ids) = 0 THEN RETURN '{}'::jsonb; END IF;
  IF cardinality(p_user_ids) > 100 THEN RAISE EXCEPTION '한 번에 100명까지만 조회할 수 있습니다.'; END IF;
  RETURN COALESCE((
    SELECT jsonb_object_agg(x.user_id::text, x.tier)
    FROM (
      SELECT DISTINCT ON (p.user_id) p.user_id, p.tier
      FROM public.fun_tier_placements p
      JOIN public.fun_tier_lists l ON l.user_id = p.user_id AND l.template_id = p.template_id AND l.is_public
      JOIN public.fun_tier_templates t ON t.id = p.template_id AND t.is_active
      WHERE p.game_id = p_game_id AND p.user_id = ANY (p_user_ids)
      ORDER BY p.user_id, t.sort_order
    ) x
  ), '{}'::jsonb);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_tier_public_lists
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_tier_public_lists(p_slug text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_t public.fun_tier_templates%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  SELECT * INTO v_t FROM public.fun_tier_templates WHERE slug = p_slug AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION '티어표를 찾을 수 없습니다.'; END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object('user_id', x.user_id, 'name', x.name, 'count', x.cnt, 'updated_at', x.updated_at)
                     ORDER BY x.updated_at DESC)
    FROM (
      SELECT l.user_id, pr.name, l.updated_at,
             (SELECT count(*) FROM public.fun_tier_placements p
              WHERE p.user_id = l.user_id AND p.template_id = l.template_id) AS cnt
      FROM public.fun_tier_lists l
      JOIN public.profiles pr ON pr.id = l.user_id
      WHERE l.template_id = v_t.id AND l.is_public
      ORDER BY l.updated_at DESC
      LIMIT 200
    ) x
    WHERE x.cnt > 0
  ), '[]'::jsonb);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_tier_save
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_tier_save(p_slug text, p_placements jsonb, p_labels text[] DEFAULT NULL::text[], p_seq bigint DEFAULT NULL::bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid     uuid := auth.uid();
  v_t       public.fun_tier_templates%ROWTYPE;
  v_list    public.fun_tier_lists%ROWTYPE;
  v_gids    integer[];
  v_tiers   text[];
  v_pos     integer[];
  v_labels  text[];
  v_removed integer[];
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  SELECT * INTO v_t FROM public.fun_tier_templates WHERE slug = p_slug AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION '티어표를 찾을 수 없습니다.'; END IF;

  IF jsonb_typeof(p_placements) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION '배치 형식이 올바르지 않습니다.'; END IF;
  IF jsonb_array_length(p_placements) > 500 THEN RAISE EXCEPTION '배치가 너무 많습니다.'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_placements) e
             WHERE jsonb_typeof(e) IS DISTINCT FROM 'object'
                OR jsonb_typeof(e -> 'g') IS DISTINCT FROM 'number'
                OR jsonb_typeof(e -> 'p') IS DISTINCT FROM 'number'
                OR (e ->> 't') IS NULL
                OR (e ->> 't') NOT IN ('S', 'A', 'B', 'C', 'D')) THEN
    RAISE EXCEPTION '배치 형식이 올바르지 않습니다.';
  END IF;

  SELECT array_agg((e ->> 'g')::integer ORDER BY o), array_agg(e ->> 't' ORDER BY o), array_agg((e ->> 'p')::integer ORDER BY o)
  INTO v_gids, v_tiers, v_pos
  FROM jsonb_array_elements(p_placements) WITH ORDINALITY AS a(e, o);
  v_gids := COALESCE(v_gids, '{}'); v_tiers := COALESCE(v_tiers, '{}'); v_pos := COALESCE(v_pos, '{}');

  IF cardinality(v_gids) <> (SELECT count(DISTINCT x) FROM unnest(v_gids) x) THEN
    RAISE EXCEPTION '같은 게임이 두 번 들어 있습니다.';
  END IF;
  IF EXISTS (SELECT 1 FROM unnest(v_pos) x WHERE x < 0 OR x > 999) THEN RAISE EXCEPTION '순서 값이 올바르지 않습니다.'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(v_gids) x
             WHERE x NOT IN (SELECT pool.id FROM public._fun_tier_pool(v_t.filter) pool)) THEN
    RAISE EXCEPTION '이 티어표에 없는 게임이 들어 있습니다.';
  END IF;

  IF p_labels IS NOT NULL THEN
    IF cardinality(p_labels) <> 5 THEN RAISE EXCEPTION '티어 이름은 5개여야 합니다.'; END IF;
    SELECT array_agg(btrim(COALESCE(x, '')) ORDER BY o) INTO v_labels FROM unnest(p_labels) WITH ORDINALITY AS u(x, o);
    IF EXISTS (SELECT 1 FROM unnest(v_labels) x WHERE char_length(x) > 10) THEN
      RAISE EXCEPTION '티어 이름은 10자까지 쓸 수 있어요.';
    END IF;
  END IF;

  INSERT INTO public.fun_tier_lists (user_id, template_id) VALUES (v_uid, v_t.id) ON CONFLICT DO NOTHING;
  SELECT * INTO v_list FROM public.fun_tier_lists WHERE user_id = v_uid AND template_id = v_t.id FOR UPDATE;

  IF p_seq IS NOT NULL AND v_list.last_seq IS NOT NULL AND p_seq < v_list.last_seq THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'stale', 'mine', public._fun_tier_my_json(v_uid, v_t));
  END IF;

  SELECT array_agg(p.game_id) INTO v_removed
  FROM public.fun_tier_placements p
  WHERE p.user_id = v_uid AND p.template_id = v_t.id AND NOT (p.game_id = ANY (v_gids));
  v_removed := COALESCE(v_removed, '{}');

  DELETE FROM public.fun_tier_placements
  WHERE user_id = v_uid AND template_id = v_t.id AND game_id = ANY (v_removed);

  INSERT INTO public.fun_tier_placements AS tp (user_id, template_id, game_id, tier, pos)
  SELECT v_uid, v_t.id, u.g, u.t, u.p FROM unnest(v_gids, v_tiers, v_pos) AS u(g, t, p)
  ON CONFLICT (user_id, template_id, game_id) DO UPDATE
    SET tier = EXCLUDED.tier, pos = EXCLUDED.pos, updated_at = now()
    WHERE tp.tier <> EXCLUDED.tier OR tp.pos <> EXCLUDED.pos;

  INSERT INTO public.user_game_marks AS um (user_id, game_id, status, source)
  SELECT v_uid, g, 'played', 'tier' FROM unnest(v_gids) g
  ON CONFLICT (user_id, game_id) DO UPDATE
    SET status = 'played', source = 'tier', run_id = NULL, updated_at = now()
    WHERE um.status <> 'played' OR um.source <> 'tier';

  DELETE FROM public.user_game_marks um
  WHERE um.user_id = v_uid AND um.game_id = ANY (v_removed) AND um.source = 'tier'
    AND EXISTS (SELECT 1 FROM public.rentals r
                WHERE r.user_id = v_uid AND r.game_id = um.game_id AND r.type = 'RENT' AND r.borrowed_at IS NOT NULL);
  UPDATE public.user_game_marks um
  SET status = 'unplayed', updated_at = now()
  WHERE um.user_id = v_uid AND um.game_id = ANY (v_removed) AND um.source = 'tier' AND um.status <> 'unplayed';

  INSERT INTO public.user_game_marks (user_id, game_id, status, source)
  SELECT v_uid, pool.id, 'unplayed', 'tier'
  FROM public._fun_tier_pool(v_t.filter) pool
  WHERE NOT (pool.id = ANY (v_gids))
    AND NOT EXISTS (SELECT 1 FROM public.rentals r
                    WHERE r.user_id = v_uid AND r.game_id = pool.id AND r.type = 'RENT' AND r.borrowed_at IS NOT NULL)
  ON CONFLICT (user_id, game_id) DO NOTHING;

  UPDATE public.fun_tier_lists
  SET labels = COALESCE(v_labels, labels),
      started_at = COALESCE(started_at, now()),
      last_seq = GREATEST(COALESCE(last_seq, 0), COALESCE(p_seq, 0)),
      updated_at = now()
  WHERE user_id = v_uid AND template_id = v_t.id;

  RETURN jsonb_build_object('ok', true, 'mine', public._fun_tier_my_json(v_uid, v_t));
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_tier_set_public
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_tier_set_public(p_slug text, p_public boolean)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_t   public.fun_tier_templates%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;
  IF p_public IS NULL THEN RAISE EXCEPTION '공개 여부가 필요합니다.'; END IF;
  SELECT * INTO v_t FROM public.fun_tier_templates WHERE slug = p_slug AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION '티어표를 찾을 수 없습니다.'; END IF;
  INSERT INTO public.fun_tier_lists (user_id, template_id, is_public) VALUES (v_uid, v_t.id, p_public)
  ON CONFLICT (user_id, template_id) DO UPDATE SET is_public = EXCLUDED.is_public, updated_at = now();
  RETURN p_public;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_abuse_check
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_abuse_check(p_hours integer DEFAULT 24, p_device_threshold integer DEFAULT 40)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_window interval;
BEGIN
  IF NOT (public.is_admin() OR auth.role() = 'service_role') THEN
    RAISE EXCEPTION '관리자 권한이 필요합니다.';
  END IF;
  IF p_hours IS NULL OR p_hours < 1 OR p_hours > 24 * 30 THEN RAISE EXCEPTION 'p_hours 범위가 올바르지 않습니다.'; END IF;
  v_window := make_interval(hours => p_hours);

  RETURN (
    WITH cur AS (
      SELECT * FROM public.fun_worldcup_runs WHERE started_at >= now() - v_window
    ),
    prev AS (
      SELECT count(*) n FROM public.fun_worldcup_runs
      WHERE started_at >= now() - 2 * v_window AND started_at < now() - v_window
    ),
    heavy AS (
      SELECT left(anon_id::text, 8) AS device, count(*) AS runs
      FROM cur WHERE NOT is_member
      GROUP BY anon_id HAVING count(*) >= p_device_threshold
    )
    SELECT jsonb_build_object(
      'window_hours', p_hours,
      'runs', (SELECT count(*) FROM cur),
      'nonmember_runs', (SELECT count(*) FROM cur WHERE NOT is_member),
      'prev_window_runs', (SELECT n FROM prev),
      'heavy_devices', (SELECT COALESCE(jsonb_agg(jsonb_build_object('device', device, 'runs', runs) ORDER BY runs DESC), '[]'::jsonb) FROM heavy),
      'alert', EXISTS (SELECT 1 FROM heavy)
               OR ((SELECT count(*) FROM cur) >= 200
                   AND (SELECT count(*) FROM cur) > 5 * GREATEST((SELECT n FROM prev), 1))
    )
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_admin_list_themes
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_admin_list_themes()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;

  RETURN (
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
             'id', t.id, 'slug', t.slug, 'title', t.title, 'description', t.description,
             'filter', t.filter, 'allowed_sizes', to_jsonb(t.allowed_sizes),
             'is_active', t.is_active, 'sort_order', t.sort_order, 'updated_at', t.updated_at,
             'pool_count', (SELECT count(*) FROM public._fun_wc_pool(t.filter)),
             'play_count', (SELECT count(*) FROM public.fun_worldcup_runs r
                             WHERE r.theme_id = t.id AND r.status = 'finished')
           ) ORDER BY t.sort_order, t.created_at), '[]'::jsonb)
    FROM public.fun_worldcup_themes t
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_admin_preview_pool
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_admin_preview_pool(p_filter jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  RETURN (SELECT count(*) FROM public._fun_wc_pool(COALESCE(p_filter, '{}'::jsonb)));
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_admin_stats
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_admin_stats(p_slug text DEFAULT NULL::text, p_from timestamp with time zone DEFAULT (now() - '30 days'::interval), p_to timestamp with time zone DEFAULT now())
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN RAISE EXCEPTION '조회 기간이 올바르지 않습니다.'; END IF;

  RETURN (
    WITH r AS (
      SELECT r.*
      FROM public.fun_worldcup_runs r
      JOIN public.fun_worldcup_themes t ON t.id = r.theme_id
      WHERE (p_slug IS NULL OR t.slug = p_slug)
        AND r.started_at >= p_from AND r.started_at < p_to
        AND NOT EXISTS (SELECT 1 FROM public.user_roles ur
                        WHERE ur.user_id = r.user_id AND ur.role_key = 'tester')
    ),
    m AS (
      SELECT m.* FROM public.fun_worldcup_matches m JOIN r ON r.id = m.run_id
    ),
    dropped AS (
      SELECT r.size, COALESCE(min(m.round_size), r.size) AS reached_round, count(m.*) AS played
      FROM r LEFT JOIN m ON m.run_id = r.id
      WHERE r.status = 'abandoned'
      GROUP BY r.id, r.size
    )
    SELECT jsonb_build_object(
      'runs', jsonb_build_object(
        'member',    (SELECT jsonb_object_agg(status, n) FROM (SELECT status, count(*) n FROM r WHERE is_member GROUP BY status) x),
        'nonmember', (SELECT jsonb_object_agg(status, n) FROM (SELECT status, count(*) n FROM r WHERE NOT is_member GROUP BY status) x)
      ),
      'distinct_members', (SELECT count(DISTINCT user_id) FROM r WHERE is_member),
      'distinct_devices', (SELECT count(DISTINCT anon_id) FROM r WHERE NOT is_member),
      'completion_by_size', (
        SELECT COALESCE(jsonb_agg(jsonb_build_object(
                 'size', size, 'started', n, 'finished', f,
                 'rate', round(f::numeric / NULLIF(n, 0), 4)) ORDER BY size), '[]'::jsonb)
        FROM (SELECT size, count(*) n, count(*) FILTER (WHERE status = 'finished') f FROM r GROUP BY size) x
      ),
      'dropoff', (
        SELECT COALESCE(jsonb_agg(jsonb_build_object(
                 'size', size, 'reached_round', reached_round, 'runs', n, 'avg_played', avg_played)
                 ORDER BY size, reached_round DESC), '[]'::jsonb)
        FROM (SELECT size, reached_round, count(*) n, round(avg(played), 1) avg_played
              FROM dropped GROUP BY size, reached_round) x
      ),
      'matches', (SELECT count(*) FROM m),
      'matches_from_unfinished', (SELECT count(*) FROM m JOIN r ON r.id = m.run_id WHERE r.status <> 'finished'),
      'top_pick_rate', (SELECT round(avg(picked_top::int)::numeric, 4) FROM m),
      'median_decide_ms', (SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY decide_ms) FROM m WHERE decide_ms IS NOT NULL)
    )
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_admin_upsert_theme
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_admin_upsert_theme(p_id uuid, p_slug text, p_title text, p_description text, p_filter jsonb, p_allowed_sizes integer[], p_is_active boolean, p_sort_order integer DEFAULT 0)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_id uuid;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  IF NULLIF(btrim(p_title), '') IS NULL THEN RAISE EXCEPTION '제목을 입력해 주세요.'; END IF;
  IF p_filter IS NULL OR jsonb_typeof(p_filter) <> 'object' THEN RAISE EXCEPTION '필터 형식이 올바르지 않습니다.'; END IF;

  IF p_id IS NULL THEN
    INSERT INTO public.fun_worldcup_themes (slug, title, description, filter, allowed_sizes, is_active, sort_order)
    VALUES (p_slug, btrim(p_title), NULLIF(btrim(p_description), ''), p_filter,
            COALESCE(p_allowed_sizes, '{8,16,32,64}'), COALESCE(p_is_active, true), COALESCE(p_sort_order, 0))
    RETURNING id INTO v_id;
  ELSE
    UPDATE public.fun_worldcup_themes
    SET slug = p_slug,
        title = btrim(p_title),
        description = NULLIF(btrim(p_description), ''),
        filter = p_filter,
        allowed_sizes = COALESCE(p_allowed_sizes, allowed_sizes),
        is_active = COALESCE(p_is_active, is_active),
        sort_order = COALESCE(p_sort_order, sort_order),
        updated_at = now()
    WHERE id = p_id
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION '테마를 찾을 수 없습니다.'; END IF;
  END IF;

  RETURN v_id;
EXCEPTION
  WHEN unique_violation THEN RAISE EXCEPTION '이미 쓰고 있는 주소(slug)입니다.';
  WHEN check_violation THEN RAISE EXCEPTION '주소(slug)나 강수 설정이 올바르지 않습니다.';
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_finish
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_finish(p_run_id uuid, p_picks jsonb, p_anon_id uuid DEFAULT NULL::uuid, p_seq bigint DEFAULT NULL::bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid   uuid := auth.uid();
  v_run   public.fun_worldcup_runs%ROWTYPE;
  v_final integer[];
BEGIN
  SELECT * INTO v_run FROM public.fun_worldcup_runs WHERE id = p_run_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION '판을 찾을 수 없습니다.'; END IF;

  IF NOT ((v_uid IS NOT NULL AND v_run.user_id = v_uid)
       OR (p_anon_id IS NOT NULL AND v_run.anon_id = p_anon_id)) THEN
    RAISE EXCEPTION '이 판을 제출할 권한이 없습니다.';
  END IF;

  IF v_run.status <> 'started' THEN RAISE EXCEPTION '이미 끝난 판입니다.'; END IF;

  IF jsonb_typeof(p_picks) IS DISTINCT FROM 'array'
     OR jsonb_array_length(p_picks) <> (SELECT count(*) FROM unnest(v_run.bracket) x WHERE x IS NOT NULL) - 1 THEN
    RAISE EXCEPTION '선택 기록이 올바르지 않습니다.';
  END IF;

  v_final := public._fun_wc_apply_picks(v_run, p_picks);
  IF cardinality(v_final) <> 1 OR v_final[1] IS NULL THEN
    RAISE EXCEPTION '선택 기록이 올바르지 않습니다.';
  END IF;

  UPDATE public.fun_worldcup_runs
  SET status = 'finished', champion_game_id = v_final[1], finished_at = now(),
      last_seq = GREATEST(COALESCE(last_seq, 0), COALESCE(p_seq, 0))
  WHERE id = v_run.id;

  RETURN public.fun_wc_get_run(v_run.id);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_get_run
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_get_run(p_run_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_run    public.fun_worldcup_runs%ROWTYPE;
  v_theme  public.fun_worldcup_themes%ROWTYPE;
  v_total  bigint;
  v_stats  record;
BEGIN
  SELECT * INTO v_run FROM public.fun_worldcup_runs WHERE id = p_run_id AND status = 'finished';
  IF NOT FOUND THEN RETURN NULL; END IF;

  SELECT * INTO v_theme FROM public.fun_worldcup_themes WHERE id = v_run.theme_id;

  SELECT count(*) INTO v_total FROM public._fun_wc_eligible_runs(v_run.theme_id, 'all');
  SELECT * INTO v_stats FROM public._fun_wc_game_stats(v_run.theme_id, 'all') s
  WHERE s.game_id = v_run.champion_game_id;

  RETURN jsonb_build_object(
    'run_id', v_run.id,
    'slug', v_theme.slug,
    'title', v_theme.title,
    'size', v_run.size,
    'players', v_run.players,
    'weights', to_jsonb(v_run.weights),
    'entrants', (SELECT count(*) FROM unnest(v_run.bracket) x WHERE x IS NOT NULL),
    'finished_at', v_run.finished_at,
    'champion', (
      SELECT jsonb_build_object(
        'id', v_run.champion_game_id, 'name', g.name, 'image', g.image,
        'min_players', g.min_players, 'max_players', g.max_players, 'playingtime', g.playingtime)
      FROM (SELECT 1) one LEFT JOIN public.games g ON g.id = v_run.champion_game_id
    ),
    'champion_unplayed', EXISTS (
      SELECT 1 FROM public.fun_worldcup_matches m
      WHERE m.run_id = v_run.id
        AND ((m.top_game_id = v_run.champion_game_id AND m.top_unplayed)
          OR (m.bottom_game_id = v_run.champion_game_id AND m.bottom_unplayed))
    ),
    'champion_stats', jsonb_build_object(
      'total_runs', v_total,
      'championships', COALESCE(v_stats.championships, 0),
      'wins', COALESCE(v_stats.wins, 0),
      'losses', COALESCE(v_stats.losses, 0)
    ),
    'path', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
               'round_size', m.round_size,
               'opponent', jsonb_build_object('id', o.id, 'name', o.name, 'image', o.image)
             ) ORDER BY m.round_size DESC), '[]'::jsonb)
      FROM public.fun_worldcup_matches m
      LEFT JOIN public.games o ON o.id = CASE WHEN m.winner_game_id = m.top_game_id
                                              THEN m.bottom_game_id ELSE m.top_game_id END
      WHERE m.run_id = v_run.id AND m.winner_game_id = v_run.champion_game_id
    )
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_insights
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_insights(p_slug text, p_scope text DEFAULT 'all'::text, p_min integer DEFAULT 5)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_theme public.fun_worldcup_themes%ROWTYPE;
BEGIN
  IF p_scope NOT IN ('member', 'all') THEN RAISE EXCEPTION '집계 범위가 올바르지 않습니다.'; END IF;
  IF p_min IS NULL OR p_min < 1 OR p_min > 100 THEN RAISE EXCEPTION 'p_min 범위가 올바르지 않습니다.'; END IF;

  SELECT * INTO v_theme FROM public.fun_worldcup_themes WHERE slug = p_slug AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION '월드컵을 찾을 수 없습니다.'; END IF;

  RETURN (
    WITH runs AS (
      SELECT r.id
      FROM public.fun_worldcup_runs r
      WHERE r.theme_id = v_theme.id
        AND (p_scope = 'all' OR r.is_member)
        AND NOT EXISTS (SELECT 1 FROM public.user_roles ur WHERE ur.user_id = r.user_id AND ur.role_key = 'tester')
        AND EXISTS (SELECT 1 FROM public.fun_worldcup_matches m
                    WHERE m.run_id = r.id AND (m.top_unplayed OR m.bottom_unplayed))
    ),
    sides AS (
      SELECT m.run_id, m.top_game_id AS gid, m.winner_game_id = m.top_game_id AS won, m.top_unplayed AS unplayed
      FROM public.fun_worldcup_matches m JOIN runs ON runs.id = m.run_id
      UNION ALL
      SELECT m.run_id, m.bottom_game_id, m.winner_game_id = m.bottom_game_id, m.bottom_unplayed
      FROM public.fun_worldcup_matches m JOIN runs ON runs.id = m.run_id
    ),
    per_run AS (
      SELECT gid, run_id, bool_or(unplayed) AS unplayed FROM sides GROUP BY gid, run_id
    ),
    g AS (
      SELECT s.gid,
             (SELECT count(*) FROM per_run p WHERE p.gid = s.gid) AS seen_runs,
             (SELECT count(*) FROM per_run p WHERE p.gid = s.gid AND p.unplayed) AS unplayed_runs,
             count(*) FILTER (WHERE s.unplayed AND s.won) AS u_wins,
             count(*) FILTER (WHERE s.unplayed AND NOT s.won) AS u_losses,
             count(*) FILTER (WHERE NOT s.unplayed AND s.won) AS p_wins,
             count(*) FILTER (WHERE NOT s.unplayed AND NOT s.won) AS p_losses
      FROM sides s GROUP BY s.gid
    ),
    m AS (
      SELECT g.*,
             CASE WHEN seen_runs >= p_min THEN round(1 - unplayed_runs::numeric / seen_runs, 4) END AS familiarity,
             CASE WHEN u_wins + u_losses >= p_min THEN round(u_wins::numeric / (u_wins + u_losses), 4) END AS curiosity_rate,
             CASE WHEN p_wins + p_losses >= p_min THEN round(p_wins::numeric / (p_wins + p_losses), 4) END AS experienced_rate
      FROM g
    )
    SELECT jsonb_build_object(
      'slug', v_theme.slug,
      'scope', p_scope,
      'min_sample', p_min,
      'marking_runs', (SELECT count(*) FROM runs),
      'items', COALESCE(jsonb_agg(jsonb_build_object(
        'id', m.gid, 'name', gm.name, 'image', gm.image,
        'seen_runs', m.seen_runs, 'unplayed_runs', m.unplayed_runs,
        'unplayed_wins', m.u_wins, 'unplayed_losses', m.u_losses,
        'played_wins', m.p_wins, 'played_losses', m.p_losses,
        'familiarity', m.familiarity,
        'curiosity_rate', m.curiosity_rate,
        'experienced_rate', m.experienced_rate,
        'signal', CASE
          WHEN m.curiosity_rate >= 0.6 AND m.experienced_rate < 0.4 THEN 'first_impression'
          WHEN m.experienced_rate >= 0.6 AND m.familiarity >= 0.6 THEN 'classic'
          WHEN m.curiosity_rate >= 0.6 THEN 'curious'
        END
      ) ORDER BY m.curiosity_rate DESC NULLS LAST, m.u_wins DESC), '[]'::jsonb)
    )
    FROM m JOIN public.games gm ON gm.id = m.gid
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_list_themes
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_list_themes(p_players integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(jsonb_agg(
           jsonb_build_object(
             'slug', x.slug, 'title', x.title, 'description', x.description,
             'players', p_players,
             'allowed_sizes', (SELECT COALESCE(jsonb_agg(n ORDER BY n), '[]'::jsonb)
                               FROM unnest(x.allowed_sizes) n WHERE x.pool_count * 2 > n),
             'all_sizes', to_jsonb(x.allowed_sizes),
             'weight_counts', x.weight_counts,
             'pool_count', x.pool_count, 'total_pool_count', x.total_pool_count, 'play_count', x.play_count
           ) ORDER BY x.sort_order, x.created_at), '[]'::jsonb)
  FROM (
    SELECT t.*,
      (SELECT count(*) FROM public._fun_wc_pool_for(t.filter, p_players)) AS pool_count,
      (SELECT count(*) FROM public._fun_wc_pool(t.filter)) AS total_pool_count,
      -- 웨이트 범위 체크용: 인원 조건까지 적용한 구간별 후보 수 (none = 웨이트 없음, 전부 체크일 때만 후보)
      (SELECT COALESCE(jsonb_object_agg(k, n), '{}'::jsonb) FROM (
         SELECT public._fun_wc_weight_key(g.difficulty) k, count(*) n
         FROM public._fun_wc_pool_for(t.filter, p_players) AS p(id) JOIN public.games g ON g.id = p.id
         GROUP BY 1) w) AS weight_counts,
      (SELECT count(*) FROM public.fun_worldcup_runs r
        WHERE r.theme_id = t.id AND r.status = 'finished') AS play_count
    FROM public.fun_worldcup_themes t
    WHERE t.is_active
  ) x
  WHERE x.total_pool_count >= 16
    AND (p_players IS NULL OR p_players BETWEEN 1 AND 30)
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_mark_abandoned
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_mark_abandoned()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_count integer;
BEGIN
  UPDATE public.fun_worldcup_runs
  SET status = 'abandoned'
  WHERE status = 'started'
    AND started_at < now() - CASE WHEN user_id IS NOT NULL THEN interval '3 days' ELSE interval '6 hours' END;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_my_open_run
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_my_open_run(p_slug text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid    uuid := auth.uid();
  v_run    public.fun_worldcup_runs%ROWTYPE;
  v_theme  public.fun_worldcup_themes%ROWTYPE;
  v_cur    integer[];
  v_next   integer[];
  v_len    integer;
  v_a      integer;
  v_b      integer;
  v_m      public.fun_worldcup_matches%ROWTYPE;
  v_picks  jsonb := '[]';
  v_stop   boolean := false;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;

  SELECT r.* INTO v_run
  FROM public.fun_worldcup_runs r
  JOIN public.fun_worldcup_themes t ON t.id = r.theme_id AND t.is_active
  WHERE r.user_id = v_uid AND r.status = 'started'
    AND r.started_at > now() - interval '3 days'
    AND (p_slug IS NULL OR t.slug = p_slug)
  ORDER BY r.started_at DESC
  LIMIT 1;
  IF NOT FOUND THEN RETURN NULL; END IF;

  SELECT * INTO v_theme FROM public.fun_worldcup_themes WHERE id = v_run.theme_id;

  v_cur := v_run.bracket;
  WHILE cardinality(v_cur) > 1 AND NOT v_stop LOOP
    v_len := cardinality(v_cur);
    v_next := '{}';
    FOR i IN 1 .. v_len / 2 LOOP
      v_a := v_cur[2 * i - 1];
      v_b := v_cur[2 * i];
      IF v_a IS NULL OR v_b IS NULL THEN
        v_next := array_append(v_next, COALESCE(v_a, v_b));
        CONTINUE;
      END IF;
      SELECT * INTO v_m FROM public.fun_worldcup_matches
      WHERE run_id = v_run.id AND round_size = v_len AND match_no = i;
      IF NOT FOUND THEN v_stop := true; EXIT; END IF;
      v_picks := v_picks || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
        'w', v_m.winner_game_id,
        'ms', v_m.decide_ms,
        'u', NULLIF((SELECT COALESCE(jsonb_agg(x), '[]'::jsonb) FROM (
               SELECT v_m.top_game_id AS x WHERE v_m.top_unplayed
               UNION ALL SELECT v_m.bottom_game_id WHERE v_m.bottom_unplayed) u), '[]'::jsonb)
      )));
      v_next := array_append(v_next, v_m.winner_game_id);
    END LOOP;
    IF NOT v_stop THEN v_cur := v_next; END IF;
  END LOOP;

  RETURN jsonb_build_object(
    'run', jsonb_build_object(
      'run_id', v_run.id,
      'slug', v_theme.slug,
      'title', v_theme.title,
      'size', v_run.size,
      'players', v_run.players,
      'entrants', (SELECT count(*) FROM unnest(v_run.bracket) x WHERE x IS NOT NULL),
      'top_first', to_jsonb(v_run.top_first),
      'candidates', (
        SELECT jsonb_agg(
                 CASE WHEN b.id IS NULL THEN 'null'::jsonb
                      ELSE jsonb_build_object(
                        'id', g.id, 'name', g.name, 'image', g.image,
                        'min_players', g.min_players, 'max_players', g.max_players,
                        'playingtime', g.playingtime)
                 END ORDER BY b.ord)
        FROM unnest(v_run.bracket) WITH ORDINALITY AS b(id, ord)
        LEFT JOIN public.games g ON g.id = b.id
      )
    ),
    'picks', v_picks,
    'unplayed', (
      SELECT COALESCE(jsonb_agg(DISTINCT x), '[]'::jsonb) FROM (
        SELECT top_game_id AS x FROM public.fun_worldcup_matches WHERE run_id = v_run.id AND top_unplayed
        UNION ALL
        SELECT bottom_game_id FROM public.fun_worldcup_matches WHERE run_id = v_run.id AND bottom_unplayed
      ) u
    ),
    'last_activity', GREATEST(v_run.started_at,
      (SELECT max(created_at) FROM public.fun_worldcup_matches WHERE run_id = v_run.id))
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_my_prefill
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_my_prefill(p_run_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid     uuid := auth.uid();
  v_bracket integer[];
BEGIN
  IF v_uid IS NULL THEN RETURN '[]'::jsonb; END IF;

  SELECT bracket INTO v_bracket FROM public.fun_worldcup_runs WHERE id = p_run_id AND user_id = v_uid;
  IF NOT FOUND THEN RETURN '[]'::jsonb; END IF;

  RETURN (
    SELECT COALESCE(jsonb_agg(s.game_id ORDER BY s.game_id), '[]'::jsonb)
    FROM public._fun_my_game_status(v_uid) s
    WHERE s.status = 'unplayed' AND s.game_id = ANY (v_bracket)
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_my_profile
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_my_profile()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION '로그인이 필요합니다.'; END IF;

  RETURN (
    WITH my_runs AS (
      SELECT * FROM public.fun_worldcup_runs WHERE user_id = v_uid
    ),
    sides AS (
      SELECT m.top_game_id AS gid, m.winner_game_id = m.top_game_id AS won, m.top_unplayed AS unplayed
      FROM public.fun_worldcup_matches m JOIN my_runs r ON r.id = m.run_id
      UNION ALL
      SELECT m.bottom_game_id, m.winner_game_id = m.bottom_game_id, m.bottom_unplayed
      FROM public.fun_worldcup_matches m JOIN my_runs r ON r.id = m.run_id
    ),
    per_game AS (
      SELECT gid,
             count(*) FILTER (WHERE won) AS wins,
             count(*) FILTER (WHERE NOT won) AS losses,
             bool_or(unplayed) AS ever_unplayed,
             count(*) FILTER (WHERE won AND unplayed) AS unplayed_wins
      FROM sides GROUP BY gid
    ),
    genre_sides AS (
      SELECT btrim(gen) AS genre, s.won
      FROM sides s JOIN public.games g ON g.id = s.gid, unnest(g.genres) AS gen
      WHERE btrim(gen) <> ''
    ),
    genres AS (
      SELECT genre, count(*) FILTER (WHERE won) AS wins, count(*) AS total
      FROM genre_sides GROUP BY genre HAVING count(*) >= 3
    ),
    champs AS (
      SELECT champion_game_id AS gid, count(*) AS n, max(finished_at) AS last_at
      FROM my_runs WHERE status = 'finished' AND champion_game_id IS NOT NULL
      GROUP BY champion_game_id
    )
    SELECT jsonb_build_object(
      'runs_finished', (SELECT count(*) FROM my_runs WHERE status = 'finished'),
      'runs_total', (SELECT count(*) FROM my_runs),
      'matches', (SELECT count(*) FROM sides) / 2,
      'unplayed_marks', (SELECT count(*) FROM sides WHERE unplayed),
      'top_picks', (
        SELECT COALESCE(jsonb_agg(jsonb_build_object(
                 'id', p.gid, 'name', g.name, 'image', g.image, 'wins', p.wins, 'losses', p.losses
               ) ORDER BY p.wins DESC, p.wins::numeric / (p.wins + p.losses) DESC), '[]'::jsonb)
        FROM (SELECT * FROM per_game WHERE wins > 0 ORDER BY wins DESC, wins::numeric / (wins + losses) DESC LIMIT 10) p
        JOIN public.games g ON g.id = p.gid
      ),
      'champions', (
        SELECT COALESCE(jsonb_agg(jsonb_build_object(
                 'id', c.gid, 'name', g.name, 'image', g.image, 'times', c.n
               ) ORDER BY c.last_at DESC), '[]'::jsonb)
        FROM (SELECT * FROM champs ORDER BY last_at DESC LIMIT 10) c
        JOIN public.games g ON g.id = c.gid
      ),
      'curious', (
        SELECT COALESCE(jsonb_agg(jsonb_build_object(
                 'id', p.gid, 'name', g.name, 'image', g.image, 'wins', p.unplayed_wins
               ) ORDER BY p.unplayed_wins DESC), '[]'::jsonb)
        FROM (SELECT * FROM per_game WHERE unplayed_wins > 0 ORDER BY unplayed_wins DESC LIMIT 10) p
        JOIN public.games g ON g.id = p.gid
      ),
      'genres', (
        SELECT COALESCE(jsonb_agg(jsonb_build_object(
                 'genre', genre, 'pick_rate', round(wins::numeric / total, 4), 'seen', total
               ) ORDER BY (wins + 1)::numeric / (total + 2) DESC, total DESC), '[]'::jsonb)
        FROM (SELECT * FROM genres ORDER BY (wins + 1)::numeric / (total + 2) DESC, total DESC LIMIT 8) x
      )
    )
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_ranking
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_ranking(p_slug text, p_scope text DEFAULT 'member'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_theme public.fun_worldcup_themes%ROWTYPE;
  v_total bigint;
  c_min_matches constant integer := 10;
BEGIN
  IF p_scope NOT IN ('member', 'all') THEN RAISE EXCEPTION '집계 범위가 올바르지 않습니다.'; END IF;

  SELECT * INTO v_theme FROM public.fun_worldcup_themes WHERE slug = p_slug AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION '월드컵을 찾을 수 없습니다.'; END IF;

  SELECT count(*) INTO v_total FROM public._fun_wc_eligible_runs(v_theme.id, p_scope);

  RETURN jsonb_build_object(
    'slug', v_theme.slug,
    'title', v_theme.title,
    'scope', p_scope,
    'total_runs', v_total,
    'min_matches', c_min_matches,
    'items', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
               'id', s.game_id, 'name', g.name, 'image', g.image,
               'wins', s.wins, 'losses', s.losses,
               'win_rate', CASE WHEN s.wins + s.losses > 0
                                THEN round(s.wins::numeric / (s.wins + s.losses), 4) END,
               'appearances', s.appearances,
               'championships', s.championships,
               'champion_rate', CASE WHEN s.appearances > 0
                                     THEN round(s.championships::numeric / s.appearances, 4) END,
               'unplayed_wins', s.unplayed_wins,
               'unplayed_losses', s.unplayed_losses,
               'ranked', s.wins + s.losses >= c_min_matches
             ) ORDER BY (s.wins + s.losses >= c_min_matches) DESC,
                        s.wins::numeric / NULLIF(s.wins + s.losses, 0) DESC NULLS LAST,
                        s.wins DESC), '[]'::jsonb)
      FROM public._fun_wc_game_stats(v_theme.id, p_scope) s
      JOIN public.games g ON g.id = s.game_id
      WHERE g.base_game_id IS NULL  -- 과거 판의 확장판 전적은 보존하되 랭킹에는 노출하지 않는다
        AND s.game_id IN (SELECT p.id FROM public._fun_wc_pool(v_theme.filter) AS p(id))  -- 후보에서 뺀 게임은 전적만 남기고 숨긴다 (10/26 대화 카드)
    )
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_record
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_record(p_run_id uuid, p_picks jsonb, p_anon_id uuid DEFAULT NULL::uuid, p_seq bigint DEFAULT NULL::bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_run public.fun_worldcup_runs%ROWTYPE;
BEGIN
  SELECT * INTO v_run FROM public.fun_worldcup_runs WHERE id = p_run_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION '판을 찾을 수 없습니다.'; END IF;

  IF NOT ((v_uid IS NOT NULL AND v_run.user_id = v_uid)
       OR (p_anon_id IS NOT NULL AND v_run.anon_id = p_anon_id)) THEN
    RAISE EXCEPTION '이 판을 제출할 권한이 없습니다.';
  END IF;

  IF v_run.status <> 'started' THEN
    RETURN jsonb_build_object('ok', false, 'reason', v_run.status);
  END IF;

  IF p_seq IS NOT NULL AND v_run.last_seq IS NOT NULL AND p_seq < v_run.last_seq THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'stale');
  END IF;

  PERFORM public._fun_wc_apply_picks(v_run, p_picks);
  IF p_seq IS NOT NULL THEN
    UPDATE public.fun_worldcup_runs SET last_seq = p_seq WHERE id = v_run.id;
  END IF;
  RETURN jsonb_build_object('ok', true, 'recorded', jsonb_array_length(p_picks));
END;
$function$

-- ----------------------------------------------------------------
-- 함수: fun_wc_start
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fun_wc_start(p_slug text, p_size integer, p_anon_id uuid DEFAULT NULL::uuid, p_players integer DEFAULT NULL::integer, p_weights text[] DEFAULT NULL::text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid       uuid := auth.uid();
  v_theme     public.fun_worldcup_themes%ROWTYPE;
  v_recent    integer;
  v_pool      integer;
  v_n         integer;
  v_pairs     integer;
  v_ids       integer[];
  v_bye_pairs integer[];
  v_bracket   integer[] := '{}';
  v_k         integer := 1;
  v_top       boolean[];
  v_run_id    uuid;
  v_weights   text[] := public._fun_wc_norm_weights(p_weights);
BEGIN
  IF v_uid IS NULL AND p_anon_id IS NULL THEN
    RAISE EXCEPTION '기기 식별자가 필요합니다.';
  END IF;
  IF p_players IS NOT NULL AND (p_players < 1 OR p_players > 30) THEN
    RAISE EXCEPTION '인원이 올바르지 않습니다.';
  END IF;

  SELECT * INTO v_theme FROM public.fun_worldcup_themes WHERE slug = p_slug AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION '월드컵을 찾을 수 없습니다.'; END IF;

  IF p_size IS NULL OR NOT (p_size = ANY (v_theme.allowed_sizes)) THEN
    RAISE EXCEPTION '지원하지 않는 강수입니다.';
  END IF;

  SELECT count(*) INTO v_recent
  FROM public.fun_worldcup_runs
  WHERE started_at > now() - interval '1 hour'
    AND ((v_uid IS NOT NULL AND user_id = v_uid)
      OR (p_anon_id IS NOT NULL AND anon_id = p_anon_id));
  IF v_recent >= 20 THEN
    RAISE EXCEPTION '너무 많이 시작했어요. 잠시 후 다시 해 주세요.';
  END IF;

  SELECT count(*) INTO v_pool FROM public._fun_wc_pool_for(v_theme.filter, p_players, v_weights);
  IF v_pool * 2 <= p_size THEN
    RAISE EXCEPTION '후보가 부족합니다.';
  END IF;

  v_n := LEAST(p_size, v_pool);
  v_pairs := p_size / 2;

  SELECT array_agg(p.id) INTO v_ids
  FROM (
    SELECT id FROM public._fun_wc_pool_for(v_theme.filter, p_players, v_weights) AS pool(id)
    ORDER BY random()
    LIMIT v_n
  ) p;

  SELECT COALESCE(array_agg(g), '{}') INTO v_bye_pairs
  FROM (SELECT g FROM generate_series(1, v_pairs) g ORDER BY random() LIMIT p_size - v_n) s;

  FOR p IN 1 .. v_pairs LOOP
    IF p = ANY (v_bye_pairs) THEN
      v_bracket := array_append(array_append(v_bracket, v_ids[v_k]), NULL::integer);
      v_k := v_k + 1;
    ELSE
      v_bracket := array_append(array_append(v_bracket, v_ids[v_k]), v_ids[v_k + 1]);
      v_k := v_k + 2;
    END IF;
  END LOOP;

  SELECT array_agg(random() < 0.5) INTO v_top FROM generate_series(1, p_size - 1);

  INSERT INTO public.fun_worldcup_runs (theme_id, size, bracket, top_first, user_id, anon_id, is_member, players, weights)
  VALUES (v_theme.id, p_size, v_bracket, v_top, v_uid, p_anon_id, v_uid IS NOT NULL, p_players, v_weights)
  RETURNING id INTO v_run_id;

  RETURN jsonb_build_object(
    'run_id', v_run_id,
    'slug', v_theme.slug,
    'title', v_theme.title,
    'size', p_size,
    'players', p_players,
    'weights', to_jsonb(v_weights),
    'entrants', v_n,
    'top_first', to_jsonb(v_top),
    'candidates', (
      SELECT jsonb_agg(
               CASE WHEN b.id IS NULL THEN 'null'::jsonb
                    ELSE jsonb_build_object(
                      'id', g.id, 'name', g.name, 'image', g.image,
                      'min_players', g.min_players, 'max_players', g.max_players,
                      'playingtime', g.playingtime)
               END ORDER BY b.ord)
      FROM unnest(v_bracket) WITH ORDINALITY AS b(id, ord)
      LEFT JOIN public.games g ON g.id = b.id
    )
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_admin_analytics_activity
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_admin_analytics_activity(p_start_date date, p_end_date date, p_user_id uuid DEFAULT NULL::uuid, p_game_id integer DEFAULT NULL::integer, p_action_types text[] DEFAULT NULL::text[], p_limit integer DEFAULT 100)
 RETURNS TABLE(occurred_at timestamp with time zone, action_type text, user_id uuid, user_name text, game_id integer, game_name text, source text, details jsonb)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  IF p_start_date IS NULL OR p_end_date IS NULL OR p_start_date > p_end_date OR p_end_date - p_start_date > 365 THEN
    RAISE EXCEPTION '조회 기간이 올바르지 않습니다.';
  END IF;
  IF p_limit < 1 OR p_limit > 500 THEN RAISE EXCEPTION 'p_limit는 1~500 범위여야 합니다.'; END IF;

  RETURN QUERY
  WITH params AS (SELECT COALESCE(cardinality(p_action_types), 0) = 0 AS all_actions),
  activity(occurred_at, action_type, user_id, user_name, game_id, game_name, source, details) AS (
    SELECT r.borrowed_at,
      CASE WHEN r.type = 'DIBS' THEN 'DIBS' ELSE 'RENT' END,
      r.user_id,
      COALESCE(p.name, r.renter_name),
      r.game_id,
      COALESCE(g.name, r.game_name),
      r.source,
      jsonb_build_object('due_date', r.due_date, 'rental_id', r.rental_id)
    FROM public.rentals r
    LEFT JOIN public.profiles p ON p.id = r.user_id
    LEFT JOIN public.games g ON g.id = r.game_id
    -- 소유자 보관(OWNER)은 대여가 아니다 — 회수·복귀는 logs(OWNER_RECLAIM/OWNER_RETURN) 쪽으로 나온다
    WHERE r.type <> 'OWNER' AND r.borrowed_at >= p_start_date AND r.borrowed_at < p_end_date + 1
      AND (p_game_id IS NULL OR r.game_id = p_game_id) AND (p_user_id IS NULL OR r.user_id = p_user_id)
      AND NOT EXISTS (SELECT 1 FROM public.user_roles ur WHERE ur.user_id = r.user_id AND ur.role_key = 'tester')
    UNION ALL
    SELECT r.returned_at,
      CASE WHEN r.type = 'DIBS' THEN 'DIBS_END' ELSE 'RETURN' END,
      r.user_id,
      COALESCE(p.name, r.renter_name),
      r.game_id,
      COALESCE(g.name, r.game_name),
      r.source,
      jsonb_build_object('rental_id', r.rental_id, 'overdue', r.type = 'RENT' AND r.returned_at > r.due_date)
    FROM public.rentals r
    LEFT JOIN public.profiles p ON p.id = r.user_id
    LEFT JOIN public.games g ON g.id = r.game_id
    WHERE r.type <> 'OWNER' AND r.returned_at >= p_start_date AND r.returned_at < p_end_date + 1
      AND (p_game_id IS NULL OR r.game_id = p_game_id) AND (p_user_id IS NULL OR r.user_id = p_user_id)
      AND NOT EXISTS (SELECT 1 FROM public.user_roles ur WHERE ur.user_id = r.user_id AND ur.role_key = 'tester')
    UNION ALL
    SELECT l.created_at, l.action_type, l.user_id, p.name, l.game_id, g.name, 'log', l.details
    FROM public.logs l
    LEFT JOIN public.profiles p ON p.id = l.user_id
    LEFT JOIN public.games g ON g.id = l.game_id
    WHERE l.created_at >= p_start_date AND l.created_at < p_end_date + 1
      AND l.action_type NOT IN ('RENT', 'RETURN', 'DIBS', 'CANCEL_DIBS')
      AND (p_game_id IS NULL OR l.game_id = p_game_id) AND (p_user_id IS NULL OR l.user_id = p_user_id)
      AND NOT EXISTS (SELECT 1 FROM public.user_roles ur WHERE ur.user_id = l.user_id AND ur.role_key = 'tester')
  )
  SELECT a.*
  FROM activity a
  CROSS JOIN params
  WHERE params.all_actions OR a.action_type = ANY(p_action_types)
  ORDER BY a.occurred_at DESC
  LIMIT p_limit;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_admin_analytics_rankings
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_admin_analytics_rankings(p_start_date date, p_end_date date, p_user_id uuid DEFAULT NULL::uuid, p_game_id integer DEFAULT NULL::integer, p_action_types text[] DEFAULT NULL::text[], p_limit integer DEFAULT 10)
 RETURNS TABLE(kind text, entity_id text, entity_name text, rent_count bigint, dibs_count bigint, return_count bigint, avg_duration_hours numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  IF p_start_date IS NULL OR p_end_date IS NULL OR p_start_date > p_end_date OR p_end_date - p_start_date > 365 THEN RAISE EXCEPTION '조회 기간이 올바르지 않습니다.'; END IF;
  IF p_limit < 1 OR p_limit > 50 THEN RAISE EXCEPTION 'p_limit는 1~50 범위여야 합니다.'; END IF;

  RETURN QUERY
  WITH params AS (SELECT COALESCE(cardinality(p_action_types), 0) = 0 AS all_actions),
  rentals AS (
    SELECT r.* FROM public.rentals r
    WHERE (p_game_id IS NULL OR r.game_id = p_game_id)
      AND (p_user_id IS NULL OR r.user_id = p_user_id)
      AND NOT EXISTS (SELECT 1 FROM public.user_roles ur WHERE ur.user_id = r.user_id AND ur.role_key = 'tester')
  ),
  borrower_rows(kind, entity_id, entity_name, rent_count, dibs_count, return_count, avg_duration_hours) AS (
    SELECT 'borrower'::text, COALESCE(r.user_id::text, 'external:' || COALESCE(NULLIF(r.renter_name, ''), 'unknown')), COALESCE(p.name, r.renter_name, '이름 없음'),
      COUNT(*) FILTER (WHERE r.type = 'RENT' AND r.borrowed_at >= p_start_date AND r.borrowed_at < p_end_date + 1 AND (params.all_actions OR 'RENT' = ANY(p_action_types))),
      COUNT(*) FILTER (WHERE r.type = 'DIBS' AND r.borrowed_at >= p_start_date AND r.borrowed_at < p_end_date + 1 AND (params.all_actions OR 'DIBS' = ANY(p_action_types))),
      COUNT(*) FILTER (WHERE r.type = 'RENT' AND r.returned_at >= p_start_date AND r.returned_at < p_end_date + 1 AND (params.all_actions OR 'RETURN' = ANY(p_action_types))),
      ROUND((AVG(EXTRACT(EPOCH FROM (r.returned_at - r.borrowed_at)) / 3600) FILTER (WHERE r.type = 'RENT' AND r.returned_at >= p_start_date AND r.returned_at < p_end_date + 1))::numeric, 1)
    FROM rentals r CROSS JOIN params LEFT JOIN public.profiles p ON p.id = r.user_id
    GROUP BY r.user_id, p.name, r.renter_name
  ),
  game_rows(kind, entity_id, entity_name, rent_count, dibs_count, return_count, avg_duration_hours) AS (
    SELECT 'game'::text, r.game_id::text, COALESCE(g.name, r.game_name, '알 수 없는 게임'),
      COUNT(*) FILTER (WHERE r.type = 'RENT' AND r.borrowed_at >= p_start_date AND r.borrowed_at < p_end_date + 1 AND (params.all_actions OR 'RENT' = ANY(p_action_types))),
      COUNT(*) FILTER (WHERE r.type = 'DIBS' AND r.borrowed_at >= p_start_date AND r.borrowed_at < p_end_date + 1 AND (params.all_actions OR 'DIBS' = ANY(p_action_types))),
      COUNT(*) FILTER (WHERE r.type = 'RENT' AND r.returned_at >= p_start_date AND r.returned_at < p_end_date + 1 AND (params.all_actions OR 'RETURN' = ANY(p_action_types))),
      ROUND((AVG(EXTRACT(EPOCH FROM (r.returned_at - r.borrowed_at)) / 3600) FILTER (WHERE r.type = 'RENT' AND r.returned_at >= p_start_date AND r.returned_at < p_end_date + 1))::numeric, 1)
    FROM rentals r CROSS JOIN params LEFT JOIN public.games g ON g.id = r.game_id
    GROUP BY r.game_id, g.name, r.game_name
  )
  SELECT * FROM (
    SELECT br.* FROM borrower_rows br
    ORDER BY (br.rent_count + br.dibs_count + br.return_count) DESC, br.entity_name
    LIMIT p_limit
  ) borrowers
  UNION ALL
  SELECT * FROM (
    SELECT gr.* FROM game_rows gr
    ORDER BY (gr.rent_count + gr.dibs_count + gr.return_count) DESC, gr.entity_name
    LIMIT p_limit
  ) games;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_admin_analytics_summary
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_admin_analytics_summary(p_start_date date, p_end_date date, p_user_id uuid DEFAULT NULL::uuid, p_game_id integer DEFAULT NULL::integer, p_action_types text[] DEFAULT NULL::text[])
 RETURNS TABLE(rent_count bigint, return_count bigint, dibs_count bigint, search_count bigint, view_count bigint, unique_borrower_count bigint, avg_duration_hours numeric, overdue_return_count bigint)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  IF p_start_date IS NULL OR p_end_date IS NULL OR p_start_date > p_end_date THEN
    RAISE EXCEPTION '올바른 조회 기간을 선택하세요.';
  END IF;
  IF p_end_date - p_start_date > 365 THEN
    RAISE EXCEPTION '조회 기간은 최대 366일입니다.';
  END IF;

  RETURN QUERY
  WITH params AS (
    SELECT COALESCE(cardinality(p_action_types), 0) = 0 AS all_actions
  ),
  scoped_rentals AS (
    SELECT r.*
    FROM public.rentals r
    WHERE (p_game_id IS NULL OR r.game_id = p_game_id)
      AND (p_user_id IS NULL OR r.user_id = p_user_id)
      AND NOT EXISTS (
        SELECT 1 FROM public.user_roles ur
        WHERE ur.user_id = r.user_id AND ur.role_key = 'tester'
      )
  ),
  scoped_logs AS (
    SELECT l.*
    FROM public.logs l
    WHERE (p_game_id IS NULL OR l.game_id = p_game_id)
      AND (p_user_id IS NULL OR l.user_id = p_user_id)
      AND NOT EXISTS (
        SELECT 1 FROM public.user_roles ur
        WHERE ur.user_id = l.user_id AND ur.role_key = 'tester'
      )
  )
  SELECT
    (SELECT COUNT(*) FROM scoped_rentals r, params
      WHERE r.type = 'RENT'
        AND r.borrowed_at >= p_start_date AND r.borrowed_at < p_end_date + 1
        AND (params.all_actions OR 'RENT' = ANY(p_action_types))),
    (SELECT COUNT(*) FROM scoped_rentals r, params
      WHERE r.type = 'RENT' AND r.returned_at IS NOT NULL
        AND r.returned_at >= p_start_date AND r.returned_at < p_end_date + 1
        AND (params.all_actions OR 'RETURN' = ANY(p_action_types))),
    (SELECT COUNT(*) FROM scoped_rentals r, params
      WHERE r.type = 'DIBS'
        AND r.borrowed_at >= p_start_date AND r.borrowed_at < p_end_date + 1
        AND (params.all_actions OR 'DIBS' = ANY(p_action_types))),
    (SELECT COUNT(*) FROM scoped_logs l, params
      WHERE l.action_type = 'SEARCH'
        AND l.created_at >= p_start_date AND l.created_at < p_end_date + 1
        AND (params.all_actions OR 'SEARCH' = ANY(p_action_types))),
    (SELECT COUNT(*) FROM scoped_logs l, params
      WHERE l.action_type = 'VIEW'
        AND l.created_at >= p_start_date AND l.created_at < p_end_date + 1
        AND (params.all_actions OR 'VIEW' = ANY(p_action_types))),
    -- 비회원/수기 대여는 user_id 대신 renter_name으로 한 명으로 집계합니다.
    (SELECT COUNT(DISTINCT COALESCE(r.user_id::text, NULLIF(r.renter_name, ''))) FROM scoped_rentals r, params
      WHERE r.type = 'RENT'
        AND r.borrowed_at >= p_start_date AND r.borrowed_at < p_end_date + 1
        AND (params.all_actions OR 'RENT' = ANY(p_action_types))),
    (SELECT ROUND(AVG(EXTRACT(EPOCH FROM (r.returned_at - r.borrowed_at)) / 3600)::numeric, 1)
      FROM scoped_rentals r, params
      WHERE r.type = 'RENT' AND r.returned_at IS NOT NULL
        AND r.returned_at >= p_start_date AND r.returned_at < p_end_date + 1
        AND (params.all_actions OR 'RETURN' = ANY(p_action_types))),
    (SELECT COUNT(*) FROM scoped_rentals r, params
      WHERE r.type = 'RENT' AND r.returned_at > r.due_date
        AND r.returned_at >= p_start_date AND r.returned_at < p_end_date + 1
        AND (params.all_actions OR 'RETURN' = ANY(p_action_types)));
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_admin_analytics_timeline
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_admin_analytics_timeline(p_start_date date, p_end_date date, p_user_id uuid DEFAULT NULL::uuid, p_game_id integer DEFAULT NULL::integer, p_action_types text[] DEFAULT NULL::text[])
 RETURNS TABLE(date date, rent_count bigint, return_count bigint, dibs_count bigint, search_count bigint, view_count bigint)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  IF p_start_date IS NULL OR p_end_date IS NULL OR p_start_date > p_end_date OR p_end_date - p_start_date > 365 THEN
    RAISE EXCEPTION '조회 기간은 올바른 날짜 범위(최대 366일)여야 합니다.';
  END IF;

  RETURN QUERY
  WITH params AS (SELECT COALESCE(cardinality(p_action_types), 0) = 0 AS all_actions),
  days AS (SELECT generate_series(p_start_date, p_end_date, interval '1 day')::date AS day),
  rentals AS (
    SELECT r.* FROM public.rentals r
    WHERE (p_game_id IS NULL OR r.game_id = p_game_id)
      AND (p_user_id IS NULL OR r.user_id = p_user_id)
      AND NOT EXISTS (SELECT 1 FROM public.user_roles ur WHERE ur.user_id = r.user_id AND ur.role_key = 'tester')
  ),
  logs AS (
    SELECT l.* FROM public.logs l
    WHERE (p_game_id IS NULL OR l.game_id = p_game_id)
      AND (p_user_id IS NULL OR l.user_id = p_user_id)
      AND NOT EXISTS (SELECT 1 FROM public.user_roles ur WHERE ur.user_id = l.user_id AND ur.role_key = 'tester')
  )
  -- rentals와 logs를 같은 날에 직접 조인하면 행 수가 서로 곱해지므로,
  -- 각 날짜별 집계를 LATERAL 서브쿼리로 분리합니다.
  SELECT d.day,
    rc.rent_count,
    rc.return_count,
    rc.dibs_count,
    lc.search_count,
    lc.view_count
  FROM days d
  CROSS JOIN params
  CROSS JOIN LATERAL (
    SELECT
      COUNT(*) FILTER (WHERE r.type = 'RENT' AND r.borrowed_at >= d.day AND r.borrowed_at < d.day + 1
        AND (params.all_actions OR 'RENT' = ANY(p_action_types)))::bigint AS rent_count,
      COUNT(*) FILTER (WHERE r.type = 'RENT' AND r.returned_at >= d.day AND r.returned_at < d.day + 1
        AND (params.all_actions OR 'RETURN' = ANY(p_action_types)))::bigint AS return_count,
      COUNT(*) FILTER (WHERE r.type = 'DIBS' AND r.borrowed_at >= d.day AND r.borrowed_at < d.day + 1
        AND (params.all_actions OR 'DIBS' = ANY(p_action_types)))::bigint AS dibs_count
    FROM rentals r
    WHERE (r.borrowed_at >= d.day AND r.borrowed_at < d.day + 1)
       OR (r.returned_at >= d.day AND r.returned_at < d.day + 1)
  ) rc
  CROSS JOIN LATERAL (
    SELECT
      COUNT(*) FILTER (WHERE l.action_type = 'SEARCH' AND (params.all_actions OR 'SEARCH' = ANY(p_action_types)))::bigint AS search_count,
      COUNT(*) FILTER (WHERE l.action_type = 'VIEW' AND (params.all_actions OR 'VIEW' = ANY(p_action_types)))::bigint AS view_count
    FROM logs l
    WHERE l.created_at >= d.day AND l.created_at < d.day + 1
  ) lc
  ORDER BY d.day;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_admin_game_purchase_requests
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_admin_game_purchase_requests(p_start_date date, p_end_date date, p_user_id uuid DEFAULT NULL::uuid, p_game_id integer DEFAULT NULL::integer, p_limit integer DEFAULT 100)
 RETURNS TABLE(request_id uuid, created_at timestamp with time zone, user_id uuid, user_name text, game_title text, description text, status text, total_count bigint)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  IF p_start_date IS NULL OR p_end_date IS NULL OR p_start_date > p_end_date OR p_end_date - p_start_date > 365 THEN
    RAISE EXCEPTION '조회 기간은 올바른 날짜 범위(최대 366일)여야 합니다.';
  END IF;
  IF p_limit < 1 OR p_limit > 500 THEN RAISE EXCEPTION 'p_limit는 1~500 범위여야 합니다.'; END IF;

  RETURN QUERY
  SELECT q.id,
    q.created_at,
    q.user_id,
    COALESCE(p.name, '탈퇴 회원'),
    q.game_title,
    q.description,
    COALESCE(q.status, 'pending'),
    COUNT(*) OVER ()::bigint
  FROM public.game_requests q
  LEFT JOIN public.profiles p ON p.id = q.user_id
  WHERE q.created_at >= p_start_date
    AND q.created_at < p_end_date + 1
    AND (p_user_id IS NULL OR q.user_id = p_user_id)
    -- 게임 필터는 신청 제목과 현재 게임명이 정확히 일치하는 요청에만 적용합니다.
    AND (
      p_game_id IS NULL
      OR EXISTS (
        SELECT 1 FROM public.games g
        WHERE g.id = p_game_id AND lower(trim(g.name)) = lower(trim(q.game_title))
      )
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = q.user_id AND ur.role_key = 'tester'
    )
  ORDER BY q.created_at DESC
  LIMIT p_limit;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_admin_unavailable_game_views
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_admin_unavailable_game_views(p_start_date date, p_end_date date, p_user_id uuid DEFAULT NULL::uuid, p_game_id integer DEFAULT NULL::integer, p_limit integer DEFAULT 20)
 RETURNS TABLE(game_id integer, game_name text, unavailable_click_count bigint, last_clicked_at timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
  IF p_start_date IS NULL OR p_end_date IS NULL OR p_start_date > p_end_date OR p_end_date - p_start_date > 365 THEN
    RAISE EXCEPTION '조회 기간은 올바른 날짜 범위(최대 366일)여야 합니다.';
  END IF;
  IF p_limit < 1 OR p_limit > 100 THEN RAISE EXCEPTION 'p_limit는 1~100 범위여야 합니다.'; END IF;

  RETURN QUERY
  SELECT l.game_id,
    COALESCE(g.name, '알 수 없는 게임'),
    COUNT(*)::bigint,
    MAX(l.created_at)
  FROM public.logs l
  LEFT JOIN public.games g ON g.id = l.game_id
  WHERE l.action_type = 'VIEW'
    AND l.details ->> 'availability' = 'unavailable'
    AND l.created_at >= p_start_date
    AND l.created_at < p_end_date + 1
    AND (p_user_id IS NULL OR l.user_id = p_user_id)
    AND (p_game_id IS NULL OR l.game_id = p_game_id)
    AND NOT EXISTS (
      SELECT 1 FROM public.user_roles ur
      WHERE ur.user_id = l.user_id AND ur.role_key = 'tester'
    )
  GROUP BY l.game_id, g.name
  ORDER BY unavailable_click_count DESC, last_clicked_at DESC
  LIMIT p_limit;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_external_rental_stats
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_external_rental_stats(p_start_date date, p_end_date date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
-- 외부(단체) 대여 통계 — 관리자 전용 읽기. 회원 대여 통계(type=RENT)와 섞지 않는다.
-- 기간은 KST 날짜, 양끝 포함.
--   신청 건수(requests·by_status): 접수일(received_at) 기준, 현재 상태별
--   대여 지표(rentals 이하): 수령일(pickup_at) 기준, 현재 확정·반납 완료 건
--     (재확정은 옛 HOLD 를 닫고 새로 만들므로 게임 수는 HOLD 행이 아니라 최종 matched_game_ids 로 센다)
--   연체: 반납 시각(미반납이면 지금)이 기한 다음 날(KST) 이후
DECLARE
    v_from timestamptz := (p_start_date::timestamp) AT TIME ZONE 'Asia/Seoul';
    v_to   timestamptz := ((p_end_date + 1)::timestamp) AT TIME ZONE 'Asia/Seoul';
    v_result jsonb;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION '관리자 권한이 필요합니다.';
    END IF;
    IF p_start_date IS NULL OR p_end_date IS NULL OR p_end_date < p_start_date THEN
        RAISE EXCEPTION '기간이 올바르지 않습니다.';
    END IF;

    WITH req AS (
        SELECT * FROM public.rental_requests
        WHERE received_at >= v_from AND received_at < v_to
    ),
    rent AS (
        SELECT q.*,
               q.pickup_at + make_interval(days => q.duration_days) AS due_at,
               (SELECT MAX(r.returned_at) FROM public.rentals r
                 WHERE r.rental_id = ANY(q.hold_rental_ids)) AS returned_at,
               EXISTS (SELECT 1 FROM public.rentals r
                        WHERE r.rental_id = ANY(q.hold_rental_ids) AND r.returned_at IS NULL) AS is_open
        FROM public.rental_requests q
        WHERE q.status IN ('auto_confirmed', 'manual_confirmed', 'returned')
          AND q.pickup_at >= v_from AND q.pickup_at < v_to
          AND q.duration_days IS NOT NULL
    ),
    rent_x AS (
        SELECT rent.*,
               ((CASE WHEN is_open THEN now() ELSE returned_at END) AT TIME ZONE 'Asia/Seoul')::date
                 > ((due_at - interval '1 millisecond') AT TIME ZONE 'Asia/Seoul')::date AS overdue
        FROM rent
    ),
    top AS (
        SELECT g.id, g.name, COUNT(*)::int AS copies, COUNT(DISTINCT x.id)::int AS requests
        FROM rent_x x
        CROSS JOIN LATERAL unnest(x.matched_game_ids) AS m(gid)
        JOIN public.games g ON g.id = m.gid
        GROUP BY g.id, g.name
        ORDER BY copies DESC, requests DESC, g.name
        LIMIT 10
    )
    SELECT jsonb_build_object(
        'period', jsonb_build_object('start', p_start_date, 'end', p_end_date),
        'requests', (SELECT COUNT(*) FROM req),
        'by_status', COALESCE((SELECT jsonb_object_agg(status, n)
                               FROM (SELECT status, COUNT(*)::int AS n FROM req GROUP BY status) s), '{}'::jsonb),
        'rentals', (SELECT COUNT(*) FROM rent_x),
        'rentals_open', (SELECT COUNT(*) FROM rent_x WHERE is_open),
        'rentals_returned', (SELECT COUNT(*) FROM rent_x WHERE status = 'returned'),
        'game_copies', COALESCE((SELECT SUM(cardinality(matched_game_ids)) FROM rent_x), 0),
        'avg_duration_days', (SELECT ROUND(AVG(duration_days)::numeric, 1) FROM rent_x),
        'overdue', (SELECT COUNT(*) FROM rent_x WHERE overdue),
        'overdue_open', (SELECT COUNT(*) FROM rent_x WHERE overdue AND is_open),
        'top_games', COALESCE((SELECT jsonb_agg(jsonb_build_object('game_id', id, 'name', name,
                                                                  'copies', copies, 'requests', requests)
                                                ORDER BY copies DESC, requests DESC, name)
                               FROM top), '[]'::jsonb)
    ) INTO v_result;

    RETURN v_result;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_game_with_rentals
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_game_with_rentals(p_game_id integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_uid   uuid    := auth.uid();
    v_admin boolean := public.is_admin();
    v_row   jsonb;
BEGIN
    SELECT to_jsonb(g.*)
        || jsonb_build_object('rentals', public._active_rentals_json(g.id, v_uid, v_admin))
    INTO v_row
    FROM public.games g
    WHERE g.id = p_game_id;

    RETURN v_row;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_games_with_rentals
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_games_with_rentals()
 RETURNS SETOF jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_uid   uuid    := auth.uid();
    v_admin boolean := public.is_admin();
BEGIN
    RETURN QUERY
    SELECT to_jsonb(g.*)
        || jsonb_build_object('rentals', public._active_rentals_json(g.id, v_uid, v_admin))
    FROM public.games g
    -- 떠난 게임(retired_at)은 관리자에게만 (2026-11-29). 부원·키오스크 상세는 get_game_with_rentals 로 열린다
    WHERE v_admin OR g.retired_at IS NULL
    ORDER BY g.name;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_my_rental_history
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_my_rental_history()
 RETURNS TABLE(rental_id uuid, game_id integer, game_name text, game_image text, borrowed_at timestamp with time zone, returned_at timestamp with time zone, type text, closure_status text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION '로그인이 필요합니다.';
    END IF;

    RETURN QUERY
    SELECT
        r.rental_id,
        r.game_id,
        COALESCE(g.name, r.game_name, '알 수 없는 게임'),
        g.image,
        r.borrowed_at,
        r.returned_at,
        r.type,
        CASE WHEN EXISTS (
            SELECT 1
            FROM public.logs AS l
            WHERE l.action_type = 'LOST'
              AND l.details->>'rental_id' = r.rental_id::text
        ) THEN 'LOST' ELSE 'RETURNED' END
    FROM public.rentals AS r
    LEFT JOIN public.games AS g ON g.id = r.game_id
    WHERE r.user_id = auth.uid()
      AND r.type = 'RENT'
      AND r.returned_at IS NOT NULL
    ORDER BY r.returned_at DESC, r.rental_id DESC
    LIMIT 30;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_my_roles
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_my_roles()
 RETURNS text[]
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  RETURN ARRAY(
    SELECT role_key 
    FROM public.user_roles 
    WHERE user_id = auth.uid()
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_overdue_stats
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_overdue_stats(p_days integer DEFAULT 90)
 RETURNS TABLE(total_rentals bigint, overdue_count bigint, overdue_rate numeric, avg_overdue_hours numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
    IF p_days <= 0 OR p_days > 365 THEN RAISE EXCEPTION 'p_days는 1~365 범위여야 합니다.'; END IF;

    RETURN QUERY
    SELECT COUNT(*),
        COUNT(*) FILTER (WHERE r.returned_at > r.due_date),
        ROUND((COUNT(*) FILTER (WHERE r.returned_at > r.due_date)::numeric / NULLIF(COUNT(*), 0)) * 100, 1),
        ROUND(AVG(CASE WHEN r.returned_at > r.due_date THEN EXTRACT(EPOCH FROM (r.returned_at - r.due_date)) / 3600 END)::numeric, 1)
    FROM public.rentals r
    WHERE r.type = 'RENT' AND r.returned_at IS NOT NULL
      AND r.borrowed_at >= now() - (p_days || ' days')::interval
      AND NOT EXISTS (
        SELECT 1 FROM public.user_roles ur
        WHERE ur.user_id = r.user_id AND ur.role_key = 'tester'
      );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_popular_searches
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_popular_searches(p_limit integer DEFAULT 20, p_days integer DEFAULT 30)
 RETURNS TABLE(query text, search_count bigint)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
    IF p_days <= 0 OR p_days > 365 THEN RAISE EXCEPTION 'p_days는 1~365 범위여야 합니다.'; END IF;
    IF p_limit <= 0 OR p_limit > 100 THEN RAISE EXCEPTION 'p_limit는 1~100 범위여야 합니다.'; END IF;

    RETURN QUERY
    SELECT (l.details->>'query') AS query, COUNT(*) AS search_count
    FROM public.logs l
    WHERE l.action_type = 'SEARCH'
      AND l.created_at >= now() - (p_days || ' days')::interval
      AND l.details->>'query' IS NOT NULL
      AND NOT EXISTS (
        SELECT 1 FROM public.user_roles ur
        WHERE ur.user_id = l.user_id AND ur.role_key = 'tester'
      )
    GROUP BY l.details->>'query'
    ORDER BY search_count DESC
    LIMIT p_limit;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_rental_source_breakdown
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_rental_source_breakdown(p_days integer DEFAULT 30)
 RETURNS TABLE(source text, count bigint, ratio numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
    IF p_days <= 0 OR p_days > 365 THEN RAISE EXCEPTION 'p_days는 1~365 범위여야 합니다.'; END IF;

    RETURN QUERY
    SELECT COALESCE(r.source, 'admin'), COUNT(*),
        ROUND((COUNT(*)::numeric / NULLIF(SUM(COUNT(*)) OVER (), 0)) * 100, 1)
    FROM public.rentals r
    WHERE r.type = 'RENT' AND r.borrowed_at >= now() - (p_days || ' days')::interval
      AND NOT EXISTS (
        SELECT 1 FROM public.user_roles ur
        WHERE ur.user_id = r.user_id AND ur.role_key = 'tester'
      )
    GROUP BY r.source
    ORDER BY count DESC;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_rental_stats
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_rental_stats(p_days integer DEFAULT 30)
 RETURNS TABLE(date date, rent_count bigint, return_count bigint)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
    IF p_days <= 0 OR p_days > 365 THEN RAISE EXCEPTION 'p_days는 1~365 범위여야 합니다.'; END IF;

    RETURN QUERY
    WITH date_series AS (
        SELECT generate_series(current_date - (p_days - 1), current_date, '1 day'::interval)::date AS d
    ),
    rents AS (
        SELECT r.borrowed_at::date AS d, COUNT(*) AS cnt
        FROM public.rentals r
        WHERE r.type = 'RENT' AND r.borrowed_at >= current_date - (p_days - 1)
          AND NOT EXISTS (
            SELECT 1 FROM public.user_roles ur
            WHERE ur.user_id = r.user_id AND ur.role_key = 'tester'
          )
        GROUP BY r.borrowed_at::date
    ),
    returns AS (
        SELECT r.returned_at::date AS d, COUNT(*) AS cnt
        FROM public.rentals r
        WHERE r.type = 'RENT'   -- 찜·HOLD 종료(returned_at)는 반납이 아니다
          AND r.returned_at IS NOT NULL AND r.returned_at >= current_date - (p_days - 1)
          AND NOT EXISTS (
            SELECT 1 FROM public.user_roles ur
            WHERE ur.user_id = r.user_id AND ur.role_key = 'tester'
          )
        GROUP BY r.returned_at::date
    )
    SELECT ds.d, COALESCE(rn.cnt, 0), COALESCE(rt.cnt, 0)
    FROM date_series ds
    LEFT JOIN rents rn ON ds.d = rn.d
    LEFT JOIN returns rt ON ds.d = rt.d
    ORDER BY ds.d;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_top_rented_games
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_top_rented_games(p_limit integer DEFAULT 10, p_days integer DEFAULT 90)
 RETURNS TABLE(game_id integer, game_name text, rent_count bigint, avg_duration_hours numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    IF NOT public.is_admin() THEN RAISE EXCEPTION '관리자 권한이 필요합니다.'; END IF;
    IF p_days <= 0 OR p_days > 365 THEN RAISE EXCEPTION 'p_days는 1~365 범위여야 합니다.'; END IF;
    IF p_limit <= 0 OR p_limit > 100 THEN RAISE EXCEPTION 'p_limit는 1~100 범위여야 합니다.'; END IF;

    RETURN QUERY
    SELECT r.game_id, r.game_name, COUNT(*) AS rent_count,
        ROUND(AVG(EXTRACT(EPOCH FROM (COALESCE(r.returned_at, now()) - r.borrowed_at)) / 3600)::numeric, 1)
    FROM public.rentals r
    WHERE r.type = 'RENT' AND r.borrowed_at >= now() - (p_days || ' days')::interval
      AND NOT EXISTS (
        SELECT 1 FROM public.user_roles ur
        WHERE ur.user_id = r.user_id AND ur.role_key = 'tester'
      )
    GROUP BY r.game_id, r.game_name
    ORDER BY rent_count DESC
    LIMIT p_limit;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: get_trending_games
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_trending_games()
 RETURNS TABLE(id integer, name text, image text, category text, weekly_views bigint)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    RETURN QUERY 
    SELECT 
        g.id, 
        g.name, 
        g.image, 
        g.category, 
        SUM(s.view_count)::bigint as weekly_views 
    FROM public.game_daily_stats s 
    JOIN public.games g ON s.game_id = g.id 
    WHERE s.date >= (current_date - interval '7 days') 
    GROUP BY g.id, g.name, g.image, g.category 
    ORDER BY weekly_views DESC 
    LIMIT 20; -- [여기만 5에서 20으로 바뀌었습니다!]
END;
$function$

-- ----------------------------------------------------------------
-- 함수: guard_rental_return_chronology
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.guard_rental_return_chronology()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF NEW.type IS NOT DISTINCT FROM OLD.type
           AND NEW.borrowed_at IS NOT DISTINCT FROM OLD.borrowed_at
           AND NEW.returned_at IS NOT DISTINCT FROM OLD.returned_at THEN
            RETURN NEW;
        END IF;
    END IF;

    -- An open RENT may have no return time. A closed RENT requires a known
    -- borrowing time and a return at or after it. DIBS/HOLD are not returns.
    IF NEW.type = 'RENT' AND NEW.returned_at IS NOT NULL
       AND (NEW.borrowed_at IS NULL OR NEW.returned_at < NEW.borrowed_at) THEN
        RAISE EXCEPTION '반납 시각은 대여 시각보다 빠를 수 없으며 대여 시각이 필요합니다.'
            USING ERRCODE = '23514', CONSTRAINT = 'rental_return_chronology';
    END IF;
    RETURN NEW;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: handle_new_user
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.handle_new_user()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_allowed_name text;
    v_allowed_role text;
    v_allowed_phone text;
    v_allowed_semester text;
    v_meta_student_id text;
    v_meta_name text;
    v_meta_phone text;
    
    -- [NEW] 자동 학기 계산 변수
    v_month integer;
    v_year text;
    v_auto_semester text;
BEGIN
    -- 메타데이터에서 값 추출
    v_meta_student_id := new.raw_user_meta_data->>'student_id';
    v_meta_name := new.raw_user_meta_data->>'name';
    v_meta_phone := new.raw_user_meta_data->>'phone';
    -- Allowed Users 조회 (화이트리스트)
    SELECT name, role, phone, joined_semester 
    INTO v_allowed_name, v_allowed_role, v_allowed_phone, v_allowed_semester
    FROM public.allowed_users
    WHERE student_id = v_meta_student_id;
    -- [NEW] 가입 학기 자동 계산 로직
    IF v_allowed_semester IS NOT NULL THEN
        v_auto_semester := v_allowed_semester; -- 화이트리스트에 있으면 그거 사용
    ELSE
        v_month := extract(month from now());
        v_year := to_char(now(), 'YYYY');
        IF v_month <= 6 THEN
            v_auto_semester := v_year || '-1';
        ELSE
            v_auto_semester := v_year || '-2';
        END IF;
    END IF;
    -- 프로필 생성
    INSERT INTO public.profiles (id, student_id, name, phone, joined_semester)
    VALUES (
        new.id, 
        COALESCE(v_meta_student_id, 'GUEST_' || substr(new.id::text, 1, 8)),
        COALESCE(v_allowed_name, v_meta_name, 'Unknown'),
        COALESCE(v_allowed_phone, v_meta_phone, ''),
        v_auto_semester -- 자동 계산된 학기
    );
    -- 역할 부여
    INSERT INTO public.user_roles (user_id, role_key)
    VALUES (
        new.id, 
        COALESCE(v_allowed_role, 'member')
    );
    RETURN new;
EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'Profile creation failed: %', SQLERRM;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: increment_view_count
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.increment_view_count(p_game_id integer)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_available_count integer;
  v_is_rentable boolean;
BEGIN
  SELECT
    GREATEST(0, COALESCE(g.quantity, 1) - COUNT(r.rental_id)::integer),
    COALESCE(g.is_rentable, true)
  INTO v_available_count, v_is_rentable
  FROM public.games g
  LEFT JOIN public.rentals r ON r.game_id = g.id
    AND r.returned_at IS NULL
    AND (
      r.type = 'RENT'
      OR (r.type = 'DIBS' AND r.due_date > now())
      OR r.type = 'OWNER'
    )
  WHERE g.id = p_game_id
  GROUP BY g.quantity, g.is_rentable;

  IF NOT FOUND THEN RAISE EXCEPTION '게임을 찾을 수 없습니다.'; END IF;

  UPDATE public.games SET total_views = COALESCE(total_views, 0) + 1 WHERE id = p_game_id;

  INSERT INTO public.game_daily_stats (game_id, date, view_count)
  VALUES (p_game_id, current_date, 1)
  ON CONFLICT (game_id, date)
  DO UPDATE SET view_count = game_daily_stats.view_count + 1;

  INSERT INTO public.logs (game_id, user_id, action_type, details)
  VALUES (
    p_game_id,
    auth.uid(),
    'VIEW',
    jsonb_build_object(
      'value', 'Page view',
      'availability', CASE WHEN NOT v_is_rentable OR v_available_count = 0 THEN 'unavailable' ELSE 'available' END,
      'available_count', v_available_count,
      'is_rentable', v_is_rentable
    )
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: ingest_member_application
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.ingest_member_application(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_expected text;
  v_sid      text := regexp_replace(coalesce(p_payload->>'student_id', ''), '\D', '', 'g');
  v_at       timestamptz;
  v_sem      text;
  v_proof    jsonb := p_payload->'proof';
  v_status   text;
  v_reason   text;
  v_hash     text;
  v_uid      uuid;
  v_paid     boolean := false;
BEGIN
  SELECT value INTO v_expected FROM public.private_config WHERE key = 'gas_shared_secret';
  IF v_expected IS NULL THEN
    RETURN jsonb_build_object('success', false, 'message', '서버 시크릿 미설정');
  END IF;
  IF coalesce(p_payload->>'secret', '') <> v_expected THEN
    RETURN jsonb_build_object('success', false, 'message', '인증 실패');
  END IF;
  IF length(v_sid) < 6 THEN
    RETURN jsonb_build_object('success', false, 'message', '학번 없음');
  END IF;

  BEGIN
    v_at := (p_payload->>'submitted_at')::timestamptz;
  EXCEPTION WHEN others THEN
    v_at := NULL;
  END;
  v_at  := coalesce(v_at, now());
  v_sem := public._dues_semester(v_at);

  INSERT INTO public.member_applications (student_id, name, phone, department, track, semester, submitted_at)
  VALUES (v_sid, nullif(btrim(p_payload->>'name'), ''), nullif(btrim(p_payload->>'phone'), ''),
          nullif(btrim(p_payload->>'department'), ''), nullif(btrim(p_payload->>'track'), ''), v_sem, v_at)
  ON CONFLICT (student_id, semester) DO UPDATE
    SET name = EXCLUDED.name, phone = EXCLUDED.phone, department = EXCLUDED.department,
        track = EXCLUDED.track, submitted_at = EXCLUDED.submitted_at, received_at = now();

  -- 폼에 캡처가 같이 왔으면 같은 판정 결과를 기록한다 (이번 학기 제출분만)
  IF v_proof IS NOT NULL AND jsonb_typeof(v_proof) = 'object' AND v_sem = public._dues_semester() THEN
    v_status := v_proof->>'status';
    v_reason := v_proof->>'reason';
    v_hash   := nullif(v_proof->>'file_hash', '');
    IF v_status IN ('approved', 'pending_review', 'rejected') THEN
      IF EXISTS (
        SELECT 1 FROM public.dues_proofs d
         WHERE d.student_id = v_sid AND d.semester = v_sem
           AND (d.status IN ('approved', 'pending_review', 'revoked')
                OR (nullif(v_proof->>'file_ref', '') IS NOT NULL AND d.image_path = v_proof->>'file_ref'))
      ) OR EXISTS (
        SELECT 1 FROM public.profiles pr
         WHERE regexp_replace(pr.student_id, '\D', '', 'g') = v_sid
           AND pr.is_paid IS TRUE AND pr.last_paid_semester = v_sem
      ) THEN
        -- 이미 판정된 건 — 다시 넣으면 「중복」 반려 기록만 쌓인다
        v_status := 'already_judged';
      ELSE
        IF v_status = 'approved' AND v_hash IS NOT NULL
           AND EXISTS (SELECT 1 FROM public.dues_proofs WHERE file_hash = v_hash AND status IN ('approved', 'revoked')) THEN
          v_status := 'rejected'; v_reason := 'duplicate';
        END IF;
        SELECT id INTO v_uid FROM public.profiles
         WHERE regexp_replace(student_id, '\D', '', 'g') = v_sid LIMIT 1;
        INSERT INTO public.dues_proofs (user_id, student_id, semester, source, status, reason, amount, account_tail, image_path, file_hash)
        VALUES (v_uid, v_sid, v_sem, 'form', v_status, v_reason,
                nullif(v_proof->>'amount', '')::int, nullif(v_proof->>'account_tail', ''),
                nullif(v_proof->>'file_ref', ''), v_hash);
        IF v_status = 'approved' AND v_uid IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM public.dues_proofs WHERE user_id = v_uid AND semester = v_sem AND status = 'revoked') THEN
          UPDATE public.profiles SET is_paid = true, last_paid_semester = v_sem WHERE id = v_uid;
          INSERT INTO public.logs (user_id, action_type, details)
          VALUES (v_uid, 'DUES_PROOF', jsonb_build_object('status', 'approved', 'reason', v_reason, 'semester', v_sem, 'source', 'form'));
          v_paid := true;
        END IF;
      END IF;
    END IF;
  END IF;

  RETURN jsonb_build_object('success', true, 'semester', v_sem, 'proof_status', v_status, 'paid', v_paid);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: ingest_rental_request
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.ingest_rental_request(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_expected_secret text;
    v_secret          text;

    v_submitted_at    timestamptz;
    v_requester_name  text;
    v_requester_phone text;
    v_games_raw       text;
    v_game_count_raw  text;
    v_duration_raw    text;
    v_pickup_raw      text;

    v_is_free         boolean;
    v_matched_ids     int[];
    v_pickup_at       timestamptz;
    v_duration_days   int;
    v_fee             int;
    v_game_count      int;

    v_request_id      uuid;
    v_auto_ok         boolean;

    v_gid             int;
    v_needed          int;
    v_i               int;
    v_hold_ids        uuid[] := '{}';
    v_hold_id         uuid;
    v_note            text;
    v_borrowed_at     timestamptz;
    v_due_date        timestamptz;
    v_quantity        int;
    v_conflict_count  int;
    v_any_conflict    boolean := false;
    v_conflict_names  text[] := '{}';
    v_game_name       text;
    v_match           jsonb;
    v_unmatched       text[];
    v_count_min       int;
    v_count_match     int;
    v_reasons         text[] := '{}';
    v_status          text;
    v_dup_id          uuid;
BEGIN
    -- 1) 시크릿 검증
    SELECT value INTO v_expected_secret
    FROM public.private_config
    WHERE key = 'gas_shared_secret';

    v_secret := p_payload->>'_secret';

    IF v_expected_secret IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '서버 시크릿 미설정');
    END IF;
    IF v_secret IS NULL OR v_secret <> v_expected_secret THEN
        RETURN jsonb_build_object('success', false, 'message', '인증 실패');
    END IF;

    -- 2) 필드 추출
    v_submitted_at := COALESCE(
        (p_payload->>'submitted_at')::timestamptz,
        now()
    );
    v_requester_name  := btrim(COALESCE(p_payload->>'requester_name', ''));
    v_requester_phone := btrim(COALESCE(p_payload->>'requester_phone', ''));
    v_games_raw       := btrim(COALESCE(p_payload->>'requested_games_raw', ''));
    v_game_count_raw  := COALESCE(p_payload->>'game_count_raw', '');
    v_duration_raw    := COALESCE(p_payload->>'rental_duration_raw', '');
    v_pickup_raw      := COALESCE(p_payload->>'pickup_raw', '');

    IF v_requester_name = '' OR v_requester_phone = '' OR v_games_raw = '' THEN
        RETURN jsonb_build_object('success', false, 'message', '필수 필드 누락');
    END IF;

    -- 3) dedupe: 같은 제출시각+전화+게임원문 3중 일치 → 기존 id 반환
    SELECT id INTO v_dup_id
    FROM public.rental_requests
    WHERE submitted_at = v_submitted_at
      AND requester_phone = v_requester_phone
      AND requested_games_raw = v_games_raw
    LIMIT 1;

    IF v_dup_id IS NOT NULL THEN
        RETURN jsonb_build_object(
            'success', true,
            'duplicate', true,
            'request_id', v_dup_id
        );
    END IF;

    -- 4) 파싱
    -- 단체 성격 「학교 공식 행사단체 (비용 면제 가능)」 (2026-10-12, 일정계획 질문 삭제로 교체)
    v_is_free := COALESCE(p_payload->>'org_type', '') LIKE '%학교 공식%';
    v_match         := public._match_requested_games(v_games_raw);
    SELECT COALESCE(array_agg(x::int), '{}') INTO v_matched_ids
      FROM jsonb_array_elements_text(v_match -> 'ids') AS x;
    SELECT COALESCE(array_agg(x), '{}') INTO v_unmatched
      FROM jsonb_array_elements_text(v_match -> 'unmatched') AS x;
    v_count_match   := COALESCE(array_length(v_matched_ids, 1), 0);
    v_pickup_at     := public._parse_pickup(v_pickup_raw);
    v_duration_days := public._parse_duration(v_duration_raw);
    v_fee           := public._parse_fee(v_game_count_raw);
    v_game_count    := public._parse_game_count(v_game_count_raw);

    v_count_min := COALESCE(
        (regexp_match(v_game_count_raw, '(\d+)\s*~\s*\d+\s*개'))[1]::int,
        v_game_count
    );

    IF v_game_count IS NULL THEN
        -- 「직접 협의」: 표시용으로 매칭 수를 넣고, 자동 확정은 하지 않는다
        v_game_count := v_count_match;
    END IF;

    -- 5) rental_requests INSERT
    --    유니크 인덱스(rental_requests_dedupe_key)가 동시 재전송을 막는다.
    --    위 SELECT 검사와 INSERT 사이에 다른 트랜잭션이 먼저 커밋하면 unique_violation → 기존 id 반환
    BEGIN
    INSERT INTO public.rental_requests (
        submitted_at, requester_name, requester_phone,
        org_type, org_name, event_overview, event_schedule, audience_notes,
        requested_games_raw, game_count, rental_fee, rental_duration_raw, pickup_raw,
        is_free, matched_game_ids, pickup_at, duration_days,
        status, raw_payload
    ) VALUES (
        v_submitted_at, v_requester_name, v_requester_phone,
        p_payload->>'org_type', p_payload->>'org_name',
        p_payload->>'event_overview', p_payload->>'event_schedule', p_payload->>'audience_notes',
        v_games_raw, v_game_count, v_fee, v_duration_raw, v_pickup_raw,
        v_is_free, COALESCE(v_matched_ids, '{}'), v_pickup_at, v_duration_days,
        'pending', p_payload - '_secret'   -- 공유 시크릿은 인증에만 쓰고 원문에는 남기지 않는다
    ) RETURNING id INTO v_request_id;
    EXCEPTION WHEN unique_violation THEN
        SELECT id INTO v_dup_id
        FROM public.rental_requests
        WHERE submitted_at = v_submitted_at
          AND requester_phone = v_requester_phone
          AND requested_games_raw = v_games_raw
        LIMIT 1;
        RETURN jsonb_build_object(
            'success', true,
            'duplicate', true,
            'request_id', v_dup_id
        );
    END;

    -- 6) 자동 확정 판정
    -- 2026-10-12: 개수 범위(「1~2개」면 1~2개) + 못 찾은 게임 없음
    IF cardinality(v_unmatched) > 0 THEN
        v_reasons := v_reasons || ('못 찾은 게임: ' || array_to_string(v_unmatched, ', '));
    END IF;
    IF v_count_match = 0 THEN
        v_reasons := v_reasons || '확인된 게임 없음'::text;
    ELSIF v_count_min IS NULL THEN
        v_reasons := v_reasons || '개수 직접 협의'::text;
    ELSIF v_count_match < v_count_min OR v_count_match > v_game_count THEN
        v_reasons := v_reasons || format('게임 %s개 확인 / 선택 「%s」', v_count_match, v_game_count_raw);
    END IF;
    IF v_pickup_at IS NULL THEN
        v_reasons := v_reasons || '수령 일정 해석 불가'::text;
    ELSIF v_pickup_at <= now() THEN
        v_reasons := v_reasons || '수령 일정이 이미 지남'::text;
    END IF;
    IF v_duration_days IS NULL THEN
        v_reasons := v_reasons || '대여 기간 직접 협의'::text;
    END IF;

    v_auto_ok := cardinality(v_reasons) = 0;

    IF v_auto_ok THEN
        v_borrowed_at := v_pickup_at - interval '24 hours';
        v_due_date    := v_pickup_at + (v_duration_days || ' days')::interval;
        v_note        := 'HOLD request:' || v_request_id::text;

        -- 게임별(id 오름차순 락) 재고 검사 → 부족한 게임은 HOLD를 만들지 않는다 (재고 봉쇄 방지)
        FOR v_gid, v_needed IN
            SELECT t.gid, COUNT(*)::int FROM unnest(v_matched_ids) AS t(gid) GROUP BY t.gid ORDER BY t.gid
        LOOP
            SELECT quantity, name INTO v_quantity, v_game_name
            FROM public.games WHERE id = v_gid FOR UPDATE;
            IF NOT FOUND THEN
                v_any_conflict := true;
                CONTINUE;
            END IF;

            SELECT COUNT(*) INTO v_conflict_count
            FROM public.rentals
            WHERE game_id = v_gid
              AND returned_at IS NULL
              AND (
                  type = 'RENT'
                  OR (type = 'DIBS' AND due_date > now())
                  OR type = 'HOLD'
                  -- 소유자 보관(OWNER)도 언제 돌아올지 모르므로 끝을 무기한으로 본다 (2026-11-29)
                  OR type = 'OWNER'
              )
              -- 반납 처리 전 HOLD 는 기한이 지나도 끝을 무기한으로 본다 (confirm_rental_request 와 같은 식)
              AND tstzrange(borrowed_at,
                            CASE WHEN type IN ('HOLD', 'OWNER') AND due_date <= now() THEN 'infinity'::timestamptz ELSE due_date END,
                            '[)')
                  && tstzrange(v_borrowed_at, v_due_date, '[)');

            IF v_conflict_count + v_needed > COALESCE(v_quantity, 0) THEN
                v_any_conflict := true;
                v_conflict_names := array_append(v_conflict_names, v_game_name);
                CONTINUE;
            END IF;

            FOR v_i IN 1..v_needed LOOP
                INSERT INTO public.rentals (
                    game_id, user_id, game_name, renter_name, type,
                    borrowed_at, due_date, source, note
                )
                VALUES (v_gid, NULL, v_game_name, v_requester_name, 'HOLD',
                        v_borrowed_at, v_due_date, 'form', v_note)
                RETURNING rental_id INTO v_hold_id;

                v_hold_ids := array_append(v_hold_ids, v_hold_id);
            END LOOP;

            IF v_borrowed_at <= now() + interval '7 days' AND v_due_date > now() THEN
                PERFORM public.recalc_game_availability(v_gid);
            END IF;
        END LOOP;

        IF v_any_conflict THEN
            v_status := 'needs_review';
            UPDATE public.rental_requests
            SET status = v_status,
                hold_rental_ids = v_hold_ids,
                review_note = '재고 충돌 — HOLD 미생성 게임: '
                              || COALESCE(NULLIF(array_to_string(v_conflict_names, ', '), ''), '(매칭 실패 포함)')
                              || ' / 확보된 게임의 HOLD는 생성됨'
            WHERE id = v_request_id;
        ELSE
            v_status := 'auto_confirmed';
            UPDATE public.rental_requests
            SET status = v_status, hold_rental_ids = v_hold_ids
            WHERE id = v_request_id;
        END IF;
    ELSE
        v_status := 'needs_review';
        UPDATE public.rental_requests
        SET status = v_status,
            review_note = '자동 확정 안 됨 — ' || array_to_string(v_reasons, ' / ')
        WHERE id = v_request_id;
    END IF;

    -- 로그
    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (
        NULL, NULL, 'RENTAL_REQUEST_INGEST',
        jsonb_build_object(
            'request_id', v_request_id,
            'status', v_status,
            'matched', COALESCE(array_length(v_matched_ids, 1), 0),
            'requested_count', v_game_count
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'request_id', v_request_id,
        'status', v_status
    );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: is_admin
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_admin()
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  RETURN EXISTS (
    SELECT 1 FROM public.user_roles
    WHERE user_id = auth.uid()
      AND role_key IN ('admin', 'executive')
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: is_event_team_leader
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_event_team_leader(p_team_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT EXISTS (
    SELECT 1 FROM event_teams
    WHERE id = p_team_id AND leader_user_id = auth.uid()
  );
$function$

-- ----------------------------------------------------------------
-- 함수: is_event_team_member
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_event_team_member(p_team_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT EXISTS (
    SELECT 1 FROM event_registrations
    WHERE team_id = p_team_id AND user_id = auth.uid()
  );
$function$

-- ----------------------------------------------------------------
-- 함수: is_kiosk_or_admin
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_kiosk_or_admin()
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  RETURN EXISTS (
    SELECT 1 FROM public.user_roles
    WHERE user_id = auth.uid()
      AND role_key IN ('admin', 'executive', 'kiosk')
  );
END;
$function$

-- ----------------------------------------------------------------
-- 함수: is_payment_check_enabled
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_payment_check_enabled()
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT COALESCE(
    (
      SELECT CASE jsonb_typeof(c.value)
               WHEN 'boolean' THEN (c.value)::boolean
               WHEN 'string'  THEN lower(c.value #>> '{}') = 'true'
               ELSE true
             END
      FROM public.app_config c
      WHERE c.key = 'payment_check_enabled'
    ),
    true
  );
$function$

-- ----------------------------------------------------------------
-- 함수: is_user_payment_exempt
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_user_payment_exempt(p_user_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$ 
BEGIN RETURN EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = p_user_id AND role_key IN ('admin', 'executive', 'payment_exempt')); END; $function$

-- ----------------------------------------------------------------
-- 함수: kiosk_list_active_rentals
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.kiosk_list_active_rentals()
 RETURNS TABLE(rental_id uuid, user_id uuid, game_id integer, borrowed_at timestamp with time zone, due_date timestamp with time zone, returned_at timestamp with time zone, type text, renter_name text, profile_id uuid, profile_name text, profile_student_id text, game_name text, game_image text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    IF NOT public.is_kiosk_or_admin() THEN
        RAISE EXCEPTION '키오스크 권한이 필요합니다.';
    END IF;

    RETURN QUERY
    SELECT
        r.rental_id,
        r.user_id,
        r.game_id,
        r.borrowed_at,
        r.due_date,
        r.returned_at,
        r.type,
        r.renter_name,
        p.id,
        p.name,
        p.student_id,
        g.name,
        g.image
    FROM public.rentals AS r
    LEFT JOIN public.profiles AS p ON p.id = r.user_id
    INNER JOIN public.games AS g ON g.id = r.game_id
    WHERE r.type = 'RENT'
      AND r.returned_at IS NULL
    ORDER BY p.name NULLS LAST, r.renter_name NULLS LAST, r.borrowed_at ASC, r.rental_id;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: kiosk_list_active_reservations
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.kiosk_list_active_reservations()
 RETURNS TABLE(rental_id uuid, user_id uuid, game_id integer, borrowed_at timestamp with time zone, due_date timestamp with time zone, returned_at timestamp with time zone, type text, renter_name text, profile_id uuid, profile_name text, profile_student_id text, game_name text, game_image text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    IF NOT public.is_kiosk_or_admin() THEN
        RAISE EXCEPTION '키오스크 권한이 필요합니다.';
    END IF;

    RETURN QUERY
    SELECT
        r.rental_id,
        r.user_id,
        r.game_id,
        r.borrowed_at,
        r.due_date,
        r.returned_at,
        r.type,
        r.renter_name,
        p.id,
        p.name,
        p.student_id,
        g.name,
        g.image
    FROM public.rentals AS r
    LEFT JOIN public.profiles AS p ON p.id = r.user_id
    INNER JOIN public.games AS g ON g.id = r.game_id
    WHERE r.type = 'DIBS'
      AND r.returned_at IS NULL
      AND r.due_date > now()
    ORDER BY p.name NULLS LAST, r.due_date ASC, r.rental_id;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: kiosk_list_users
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.kiosk_list_users()
 RETURNS TABLE(id uuid, name text, student_id text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NOT public.is_kiosk_or_admin() THEN
    RAISE EXCEPTION '권한이 없습니다.';
  END IF;

  RETURN QUERY
  SELECT p.id, p.name, p.student_id
  FROM public.profiles p
  ORDER BY p.name;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: kiosk_pickup
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.kiosk_pickup(p_rental_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_game_id      INTEGER;
    v_user_id      UUID;
    v_type         TEXT;
    v_returned     TIMESTAMPTZ;
    v_due          TIMESTAMPTZ;
    v_quantity     INTEGER;
    v_is_rentable  BOOLEAN;
    v_expired      BOOLEAN;
    v_affected     INTEGER;
    v_new_due      TIMESTAMPTZ;
BEGIN
    IF NOT public.is_kiosk_or_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '키오스크 권한이 필요합니다.');
    END IF;

    SELECT game_id, user_id, type, returned_at
    INTO v_game_id, v_user_id, v_type, v_returned
    FROM public.rentals WHERE rental_id = p_rental_id;

    IF v_game_id IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '예약 기록을 찾을 수 없습니다.');
    END IF;
    IF v_type != 'DIBS' THEN
        RETURN jsonb_build_object('success', false, 'message', '예약 상태가 아닙니다.');
    END IF;
    -- 이미 취소/정리된 예약을 되살리지 않는다
    IF v_returned IS NOT NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 취소되었거나 만료 정리된 예약입니다.');
    END IF;

    -- 회비 검사: 간편 대여(kiosk_rental)와 동일 기준. 찜은 허용하되 수령에서 막는다.
    IF v_user_id IS NOT NULL
       AND is_payment_check_enabled() AND NOT is_user_payment_exempt(v_user_id) THEN
        IF NOT COALESCE((SELECT is_paid FROM public.profiles WHERE id = v_user_id), false) THEN
            RETURN jsonb_build_object('success', false, 'message', '회비 납부가 필요합니다.');
        END IF;
    END IF;

    SELECT quantity, is_rentable
    INTO v_quantity, v_is_rentable
    FROM public.games WHERE id = v_game_id FOR UPDATE;

    -- 예약 후 운영진이 대여 불가로 전환한 게임은 새 RENT로 전환하지 않는다.
    IF NOT COALESCE(v_is_rentable, true) THEN
        RETURN jsonb_build_object('success', false, 'message', '현재 대여할 수 없는 게임입니다. 운영진에게 문의해주세요.');
    END IF;

    -- [운영 방침] 같은 게임은 1인 1부 — 이미 대여 중이면 수령 거부 (찜은 정리)
    IF v_user_id IS NOT NULL AND EXISTS (
        SELECT 1 FROM public.rentals
        WHERE game_id = v_game_id AND user_id = v_user_id
          AND returned_at IS NULL AND type = 'RENT'
    ) THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 이 게임을 대여 중입니다. 추가 대여는 운영진에게 문의해주세요.');
    END IF;

    -- 만료 판정은 games 락을 잡은 뒤에 한다.
    -- 락 대기 중 찜이 만료되면 count_active_occupancy가 이 찜을 점유로 세지 않으므로,
    -- 락 이전 값으로 판정하면 재고 검사를 건너뛰어 수량을 초과할 수 있다.
    SELECT due_date INTO v_due FROM public.rentals WHERE rental_id = p_rental_id;
    v_expired := (v_due IS NULL OR v_due <= now());

    -- 만료된 예약이어도 지금 재고가 남아 있으면 수령을 허용한다(사실상 일반 대여).
    IF v_expired AND COALESCE(v_quantity, 0) - public.count_active_occupancy(v_game_id) <= 0 THEN
        PERFORM public.recalc_game_availability(v_game_id);
        RETURN jsonb_build_object('success', false, 'message', '예약 시간이 지났고 남은 재고가 없습니다. 운영진에게 문의해주세요.');
    END IF;

    UPDATE public.rentals
    SET type = 'RENT', borrowed_at = now(), due_date = public.rental_due_date(), source = 'kiosk'
    WHERE rental_id = p_rental_id
      AND type = 'DIBS' AND returned_at IS NULL
    RETURNING due_date INTO v_new_due;
    GET DIAGNOSTICS v_affected = ROW_COUNT;

    IF v_affected = 0 THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 처리된 예약입니다.');
    END IF;

    PERFORM public.recalc_game_availability(v_game_id);

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (v_game_id, v_user_id, 'RENT',
            jsonb_build_object('action', 'Kiosk Pickup', 'from_expired_dibs', v_expired));

    -- 키오스크 결과 화면이 실제 반납 기한을 보여줄 수 있게 돌려준다 (2026-10-04)
    RETURN jsonb_build_object('success', true, 'due_date', v_new_due);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: kiosk_rental
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.kiosk_rental(p_game_id integer, p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_game_name   TEXT;
    v_quantity    INTEGER;
    v_is_rentable BOOLEAN;
BEGIN
    IF NOT public.is_kiosk_or_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '키오스크 권한이 필요합니다.');
    END IF;

    -- 키오스크 대여는 반드시 회원 계정에 귀속한다.
    -- 비회원·수기 대여는 관리자 경로(admin_rent_game)로만 처리한다.
    IF p_user_id IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '회원을 선택해주세요. 비회원 대여는 운영진에게 문의해주세요.');
    END IF;

    SELECT name, quantity, is_rentable
    INTO v_game_name, v_quantity, v_is_rentable
    FROM public.games WHERE id = p_game_id FOR UPDATE;

    IF v_game_name IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '존재하지 않는 게임입니다.');
    END IF;

    IF NOT COALESCE(v_is_rentable, true) THEN
        RETURN jsonb_build_object('success', false, 'message', '현재 대여할 수 없는 게임입니다.');
    END IF;

    IF is_payment_check_enabled() AND NOT is_user_payment_exempt(p_user_id) THEN
        IF NOT COALESCE((SELECT is_paid FROM public.profiles WHERE id = p_user_id), false) THEN
            RETURN jsonb_build_object('success', false, 'message', '회비 납부가 필요합니다.');
        END IF;
    END IF;

    -- [운영 방침] 같은 게임은 1인 1부. 예외 대여는 관리자 경로(admin_rent_game)로만.
    IF EXISTS (
        SELECT 1 FROM public.rentals
        WHERE game_id = p_game_id AND user_id = p_user_id
          AND returned_at IS NULL AND type = 'RENT'
    ) THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 이 게임을 대여 중입니다. 다른 게임도 만나보세요!');
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.rentals
        WHERE game_id = p_game_id AND user_id = p_user_id
          AND returned_at IS NULL AND type = 'DIBS' AND due_date > now()
    ) THEN
        RETURN jsonb_build_object('success', false, 'message', '이 게임에 예약(찜)이 있습니다. 예약 수령으로 진행해주세요.');
    END IF;

    IF COALESCE(v_quantity, 0) - public.count_active_occupancy(p_game_id) <= 0 THEN
        PERFORM public.recalc_game_availability(p_game_id);
        RETURN jsonb_build_object('success', false, 'message', '재고가 없습니다.');
    END IF;

    INSERT INTO public.rentals (game_id, user_id, game_name, type, borrowed_at, due_date, source)
    VALUES (p_game_id, p_user_id, v_game_name, 'RENT', now(), public.rental_due_date(), 'kiosk');

    PERFORM public.recalc_game_availability(p_game_id);

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (p_game_id, p_user_id, 'RENT', jsonb_build_object('action', 'Kiosk Rental'));

    RETURN jsonb_build_object('success', true);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: kiosk_return
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.kiosk_return(p_game_id integer, p_user_id uuid, p_rental_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_rental public.rentals%ROWTYPE;
    v_returned_at timestamptz;
    v_points integer := 0;
BEGIN
    IF NOT public.is_kiosk_or_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '키오스크 권한이 필요합니다.');
    END IF;

    -- Retain the RPC signature for deployed clients, but never infer a target
    -- from a user/game pair: a retry could otherwise return a different rental.
    IF p_rental_id IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '반납할 대여 건을 선택해주세요.');
    END IF;

    -- Match the games -> rentals lock order used by rental/pickup RPCs.
    PERFORM 1 FROM public.games WHERE id = p_game_id FOR UPDATE;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('success', false, 'message', '존재하지 않는 게임입니다.');
    END IF;

    SELECT * INTO v_rental FROM public.rentals
    WHERE rental_id = p_rental_id AND game_id = p_game_id FOR UPDATE;

    IF NOT FOUND OR v_rental.type IS DISTINCT FROM 'RENT' THEN
        RETURN jsonb_build_object('success', false, 'message', '대여 기록이 없습니다.');
    END IF;
    IF v_rental.returned_at IS NOT NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 반납 처리된 건입니다.', 'points_awarded', 0);
    END IF;

    -- Capture the actual completion time after waiting for the locks.
    v_returned_at := clock_timestamp();
    IF v_rental.borrowed_at IS NULL OR v_rental.borrowed_at > v_returned_at THEN
        RETURN jsonb_build_object('success', false, 'message', '대여 시각을 확인해야 합니다. 관리자에게 문의해주세요.');
    END IF;

    UPDATE public.rentals SET returned_at = v_returned_at
    WHERE rental_id = v_rental.rental_id;
    PERFORM public.recalc_game_availability(v_rental.game_id);

    -- The locked row determines both recipient and deadline, never p_user_id.
    IF v_rental.user_id IS NOT NULL AND v_returned_at <= v_rental.due_date THEN
        v_points := 50;
        PERFORM public.earn_points(v_rental.user_id, v_points, 'RETURN_ON_TIME', '제때 반납 보상');
    END IF;

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (v_rental.game_id, v_rental.user_id, 'RETURN',
        jsonb_build_object('action', 'Kiosk Return', 'rental_id', v_rental.rental_id,
            'returned_at', v_returned_at, 'points_awarded', v_points));

    RETURN jsonb_build_object('success', true, 'points_awarded', v_points);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: recalc_all_game_availability
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.recalc_all_game_availability()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_gid   INTEGER;
    v_fixed INTEGER;
BEGIN
    FOR v_gid IN SELECT id FROM public.games ORDER BY id LOOP
        PERFORM 1 FROM public.games WHERE id = v_gid FOR UPDATE;
    END LOOP;

    WITH want AS (
        SELECT g.id,
               GREATEST(0, COALESCE(g.quantity, 0) - COALESCE(o.cnt, 0)) AS value
        FROM public.games g
        LEFT JOIN LATERAL (
            SELECT COUNT(*)::int AS cnt
            FROM public.rentals r
            WHERE r.game_id = g.id
              AND r.returned_at IS NULL
              AND (
                  r.type = 'RENT'
                  OR (r.type = 'DIBS' AND r.due_date > now())
                  -- HOLD: count_active_occupancy 와 같은 식 (기한이 지나도 반납 처리 전까지 점유)
                  OR (r.type = 'HOLD'
                      AND r.borrowed_at <= now() + interval '7 days')
                  -- OWNER: 소유자 보관 (count_active_occupancy 와 같은 식)
                  OR r.type = 'OWNER'
              )
        ) o ON true
    )
    UPDATE public.games g
    SET available_count = want.value
    FROM want
    WHERE g.id = want.id
      AND g.available_count IS DISTINCT FROM want.value;
    GET DIAGNOSTICS v_fixed = ROW_COUNT;

    RETURN v_fixed;
END;
$function$

-- ----------------------------------------------------------------
-- 함수: recalc_game_availability
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.recalc_game_availability(p_game_id integer)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE v_avail INTEGER;
BEGIN
    UPDATE public.games g
    SET available_count = GREATEST(0, COALESCE(g.quantity, 0) - public.count_active_occupancy(g.id))
    WHERE g.id = p_game_id
    RETURNING g.available_count INTO v_avail;

    RETURN COALESCE(v_avail, 0);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: register_match_result
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.register_match_result(p_game_id integer, p_player_ids uuid[], p_winner_ids uuid[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE v_player_id UUID; v_is_winner BOOLEAN; v_points INTEGER; v_game_name TEXT;
BEGIN
    -- [SECURE] 키오스크 권한 체크 (아무나 호출 못하게)
    IF NOT EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = auth.uid() AND role_key IN ('admin', 'executive', 'kiosk')) THEN
        RETURN jsonb_build_object('success', false, 'message', '키오스크 권한이 필요합니다.');
    END IF;
    SELECT name INTO v_game_name FROM public.games WHERE id = p_game_id;
    INSERT INTO public.matches (game_id, players, winner_id, verified_at) VALUES (p_game_id, to_jsonb(p_player_ids), p_winner_ids[1], now());
    FOREACH v_player_id IN ARRAY p_player_ids LOOP
        v_is_winner := (v_player_id = ANY(p_winner_ids));
        v_points := CASE WHEN v_is_winner THEN 200 ELSE 50 END;
        PERFORM public.earn_points(v_player_id, v_points, 'MATCH_REWARD', COALESCE(v_game_name, '보드게임') || (CASE WHEN v_is_winner THEN ' 승리' ELSE ' 참여' END));
    END LOOP;
    RETURN jsonb_build_object('success', true);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: reject_rental_request
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.reject_rental_request(p_request_id uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v_hold_ids uuid[];
    v_hold_row uuid;
    v_gid      int;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION '관리자 권한이 필요합니다.';
    END IF;

    UPDATE public.rental_requests
    SET status = 'rejected',
        review_note = p_reason,
        reviewed_by = auth.uid(),
        reviewed_at = now()
    WHERE id = p_request_id AND status NOT IN ('rejected', 'cancelled', 'returned')
    RETURNING hold_rental_ids INTO v_hold_ids;

    IF NOT FOUND THEN
        RETURN jsonb_build_object('success', false, 'message', '요청이 없거나 이미 처리되었습니다.');
    END IF;

    FOR v_hold_row, v_gid IN
        SELECT r.rental_id, r.game_id FROM public.rentals r
        WHERE r.rental_id = ANY(COALESCE(v_hold_ids, '{}'))
          AND r.returned_at IS NULL
        ORDER BY r.game_id
    LOOP
        PERFORM 1 FROM public.games WHERE id = v_gid FOR UPDATE;
        UPDATE public.rentals SET returned_at = now()
        WHERE rental_id = v_hold_row AND returned_at IS NULL;
        PERFORM public.recalc_game_availability(v_gid);
    END LOOP;

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (
        NULL, auth.uid(), 'RENTAL_REQUEST_REJECT',
        jsonb_build_object('request_id', p_request_id, 'reason', p_reason)
    );

    RETURN jsonb_build_object('success', true);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: rent_any_copy
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.rent_any_copy(p_game_id integer, p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    RETURN public.rent_game(p_game_id, p_user_id, NULL);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: rent_game
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.rent_game(p_game_id integer, p_user_id uuid, p_renter_name text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_game_name   TEXT;
    v_quantity    INTEGER;
    v_is_rentable BOOLEAN;
    v_affected    INTEGER;
BEGIN
    IF auth.uid() IS NULL OR (auth.uid() != p_user_id AND NOT public.is_admin()) THEN
        RETURN jsonb_build_object('success', false, 'message', '권한이 없습니다.');
    END IF;

    SELECT name, quantity, is_rentable
    INTO v_game_name, v_quantity, v_is_rentable
    FROM public.games WHERE id = p_game_id FOR UPDATE;

    IF v_game_name IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '존재하지 않는 게임입니다.');
    END IF;

    IF NOT COALESCE(v_is_rentable, true) THEN
        RETURN jsonb_build_object('success', false, 'message', '현재 대여할 수 없는 게임입니다.');
    END IF;

    -- [운영 방침] 같은 게임은 1인 1부 — 이미 대여 중이면 추가 대여 불가 (예외는 관리자 경로)
    IF EXISTS (
        SELECT 1 FROM public.rentals
        WHERE game_id = p_game_id AND user_id = p_user_id
          AND type = 'RENT' AND returned_at IS NULL
    ) THEN
        RETURN jsonb_build_object('success', false, 'message', '이미 대여 중인 게임입니다.');
    END IF;

    -- 본인의 '유효한' 찜을 대여로 전환 — 이미 점유 중이므로 재고 재검사 불필요.
    -- returned_at IS NULL 필수: 닫힌 행을 되살리지 않는다.
    UPDATE public.rentals
    SET type = 'RENT',
        borrowed_at = now(),
        due_date = now() + interval '7 days',
        renter_name = p_renter_name,
        source = 'app'
    WHERE game_id = p_game_id AND user_id = p_user_id
      AND type = 'DIBS' AND returned_at IS NULL AND due_date > now();
    GET DIAGNOSTICS v_affected = ROW_COUNT;

    IF v_affected = 0 THEN
        -- 새 대여: 재고를 rentals 실측으로 판정한다 (캐시 컬럼 신뢰 금지)
        IF COALESCE(v_quantity, 0) - public.count_active_occupancy(p_game_id) <= 0 THEN
            PERFORM public.recalc_game_availability(p_game_id);
            RETURN jsonb_build_object('success', false, 'message', '재고가 없습니다.');
        END IF;

        -- 만료된 채 열려 있는 본인 찜은 정리하고 넘어간다
        UPDATE public.rentals SET returned_at = now()
        WHERE game_id = p_game_id AND user_id = p_user_id
          AND type = 'DIBS' AND returned_at IS NULL;

        INSERT INTO public.rentals (game_id, user_id, game_name, renter_name, type, borrowed_at, due_date, source)
        VALUES (p_game_id, p_user_id, v_game_name, p_renter_name, 'RENT', now(), now() + interval '7 days', 'app');
    END IF;

    PERFORM public.recalc_game_availability(p_game_id);

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (p_game_id, p_user_id, 'RENT', jsonb_build_object('action', 'RENT'));

    RETURN jsonb_build_object('success', true, 'message', '대여 완료');
END;
$function$

-- ----------------------------------------------------------------
-- 함수: rental_due_date
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.rental_due_date(p_from timestamp with time zone DEFAULT now())
 RETURNS timestamp with time zone
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
  SELECT (date_trunc('day', p_from AT TIME ZONE 'Asia/Seoul') + interval '2 days')
         AT TIME ZONE 'Asia/Seoul';
$function$

-- ----------------------------------------------------------------
-- 함수: report_game_info
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.report_game_info(p_game_id integer, p_field text, p_note text DEFAULT NULL::text, p_shown_value text DEFAULT NULL::text, p_source text DEFAULT 'worldcup'::text, p_anon_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid    uuid := auth.uid();
  v_name   text;
  v_note   text := NULLIF(btrim(p_note), '');
  v_recent integer;
BEGIN
  IF v_uid IS NULL AND p_anon_id IS NULL THEN RAISE EXCEPTION '기기 식별자가 필요합니다.'; END IF;
  IF p_field NOT IN ('players', 'playtime', 'image', 'name', 'other') THEN RAISE EXCEPTION '신고 항목이 올바르지 않습니다.'; END IF;
  IF p_source NOT IN ('worldcup', 'game_detail', 'other') THEN RAISE EXCEPTION '신고 위치가 올바르지 않습니다.'; END IF;
  IF char_length(v_note) > 200 THEN RAISE EXCEPTION '메모는 200자까지 쓸 수 있어요.'; END IF;
  IF p_field = 'other' AND v_note IS NULL THEN RAISE EXCEPTION '기타는 어떤 점이 이상한지 적어 주세요.'; END IF;

  SELECT name INTO v_name FROM public.games WHERE id = p_game_id;
  IF NOT FOUND THEN RAISE EXCEPTION '게임을 찾을 수 없습니다.'; END IF;

  SELECT count(*) INTO v_recent
  FROM public.game_info_reports
  WHERE created_at > now() - interval '1 hour'
    AND ((v_uid IS NOT NULL AND user_id = v_uid) OR (p_anon_id IS NOT NULL AND anon_id = p_anon_id));
  IF v_recent >= 10 THEN RAISE EXCEPTION '신고가 너무 많아요. 잠시 후 다시 해 주세요.'; END IF;

  IF EXISTS (
    SELECT 1 FROM public.game_info_reports
    WHERE game_id = p_game_id AND field = p_field AND status = 'pending'
      AND created_at > now() - interval '1 day'
      AND ((v_uid IS NOT NULL AND user_id = v_uid) OR (p_anon_id IS NOT NULL AND anon_id = p_anon_id))
  ) THEN
    RETURN jsonb_build_object('ok', true, 'duplicate', true);
  END IF;

  INSERT INTO public.game_info_reports (game_id, game_name, field, shown_value, note, source, user_id, anon_id)
  VALUES (p_game_id, v_name, p_field, left(NULLIF(btrim(p_shown_value), ''), 100), v_note, p_source, v_uid,
          CASE WHEN v_uid IS NULL THEN p_anon_id END);

  RETURN jsonb_build_object('ok', true, 'duplicate', false);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: reset_semester_payments
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.reset_semester_payments()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    v_reset_count INTEGER;
BEGIN
    IF NOT public.is_admin() THEN
        RETURN jsonb_build_object('success', false, 'message', '관리자 권한이 필요합니다.');
    END IF;

    UPDATE public.profiles SET is_paid = false
    WHERE id NOT IN (SELECT user_id FROM public.user_roles WHERE role_key IN ('admin', 'executive', 'payment_exempt'));

    GET DIAGNOSTICS v_reset_count = ROW_COUNT;

    INSERT INTO public.logs (user_id, action_type, details)
    VALUES (auth.uid(), 'SEMESTER_RESET', to_jsonb('학기 초기화: ' || v_reset_count || '명의 회비 상태 초기화'));

    RETURN jsonb_build_object('success', true, 'reset_count', v_reset_count, 'message', v_reset_count || '명의 회비 상태가 초기화되었습니다.');
END;
$function$

-- ----------------------------------------------------------------
-- 함수: reset_user_password
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.reset_user_password(target_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'extensions'
AS $function$
DECLARE
    v_operator_id UUID := auth.uid();
    v_target_email text;
    -- 헷갈리는 글자(0/O, 1/l/I) 제외
    v_alphabet constant text := 'abcdefghjkmnpqrstuvwxyz23456789';
    v_bytes bytea;
    v_temp text := '';
    i int;
BEGIN
    -- 1. 권한: admin 만 (executive 제외)
    IF v_operator_id IS NULL OR NOT EXISTS (
        SELECT 1 FROM public.user_roles
        WHERE user_id = v_operator_id AND role_key = 'admin'
    ) THEN
        INSERT INTO public.logs (game_id, user_id, action_type, details)
        VALUES (NULL, v_operator_id, 'SECURITY_ALERT', jsonb_build_object('error', 'Unauthorized password reset attempt', 'target_user_id', target_user_id));
        RETURN jsonb_build_object('success', false, 'message', '접근 권한이 없습니다.');
    END IF;

    -- 2. 대상 확인
    SELECT email INTO v_target_email FROM auth.users WHERE id = target_user_id;
    IF v_target_email IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '존재하지 않는 사용자입니다.');
    END IF;

    -- 3. 무작위 임시 비밀번호 10자
    v_bytes := extensions.gen_random_bytes(10);
    FOR i IN 0..9 LOOP
        v_temp := v_temp || substr(v_alphabet, (get_byte(v_bytes, i) % length(v_alphabet)) + 1, 1);
    END LOOP;

    UPDATE auth.users
    SET encrypted_password = extensions.crypt(v_temp, extensions.gen_salt('bf')),
        updated_at = now()
    WHERE id = target_user_id;

    -- 4. 기존 세션 종료 (refresh_tokens 는 session_id FK 로 함께 지워진다)
    DELETE FROM auth.sessions WHERE user_id = target_user_id;

    -- 5. 로그 (임시 비밀번호는 기록하지 않음)
    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (
        NULL,
        v_operator_id,
        'ADMIN_RESET_PW',
        jsonb_build_object(
            'target_user_id', target_user_id,
            'description', '임시 비밀번호로 초기화하고 기존 세션을 종료함'
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'temp_password', v_temp,
        'message', '임시 비밀번호로 초기화되었습니다.'
    );
EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'reset_user_password failed: %', SQLERRM;
    RETURN jsonb_build_object('success', false, 'message', '비밀번호 초기화 중 오류가 발생했습니다.');
END;
$function$

-- ----------------------------------------------------------------
-- 함수: resolve_membership_tier
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.resolve_membership_tier(p_user_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE v_is_paid bool;
BEGIN
  IF p_user_id IS NULL THEN RETURN 'non_member'; END IF;
  SELECT is_paid INTO v_is_paid FROM public.profiles WHERE id = p_user_id;
  IF NOT FOUND THEN RETURN 'non_member'; END IF;
  IF v_is_paid THEN RETURN 'paid_member'; END IF;
  RETURN 'member';
END;
$function$

-- ----------------------------------------------------------------
-- 함수: return_game
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.return_game(p_game_id integer, p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE v_affected INTEGER;
BEGIN
    IF auth.uid() IS NULL OR (auth.uid() != p_user_id AND NOT public.is_admin()) THEN
        RETURN jsonb_build_object('success', false, 'message', '권한이 없습니다.');
    END IF;

    PERFORM 1 FROM public.games WHERE id = p_game_id FOR UPDATE;

    UPDATE public.rentals SET returned_at = now()
    WHERE game_id = p_game_id AND user_id = p_user_id
      AND type = 'RENT' AND returned_at IS NULL;
    GET DIAGNOSTICS v_affected = ROW_COUNT;

    IF v_affected = 0 THEN
        RETURN jsonb_build_object('success', false, 'message', '대여 내역이 없습니다.');
    END IF;

    PERFORM public.recalc_game_availability(p_game_id);

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (p_game_id, p_user_id, 'RETURN', jsonb_build_object('action', 'USER RETURN'));

    RETURN jsonb_build_object('success', true, 'message', '반납 완료');
END;
$function$

-- ----------------------------------------------------------------
-- 함수: return_rental_request
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.return_rental_request(p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
-- 단체대여 반납 처리 — 신청 단위로 한 번에 (부분 반납 없음). 관리자만, 키오스크는 받지 않는다.
-- 열린 HOLD 를 전부 닫고 재고를 즉시 돌린다. 상태 returned.
DECLARE
    v_req      public.rental_requests%ROWTYPE;
    v_note     text;
    v_row      uuid;
    v_gid      int;
    v_gids     int[] := '{}';
    v_closed   int := 0;
    v_first    timestamptz;
    v_due      timestamptz;
    v_overdue  int;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION '관리자 권한이 필요합니다.';
    END IF;

    -- 락 순서: rental_requests → games
    SELECT * INTO v_req FROM public.rental_requests WHERE id = p_request_id FOR UPDATE;
    IF v_req.id IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '요청을 찾을 수 없습니다.');
    END IF;
    IF v_req.status NOT IN ('auto_confirmed', 'manual_confirmed') THEN
        RETURN jsonb_build_object('success', false, 'message', '확정된 대여만 반납 처리 가능');
    END IF;

    v_note := 'HOLD request:' || v_req.id::text;
    SELECT MIN(r.borrowed_at), MAX(r.due_date) INTO v_first, v_due
    FROM public.rentals r
    WHERE (r.rental_id = ANY(COALESCE(v_req.hold_rental_ids, '{}')) OR r.note = v_note)
      AND r.type = 'HOLD' AND r.returned_at IS NULL;
    IF v_first IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '열린 대여 없음');
    END IF;
    -- borrowed_at = 수령 24시간 전. 그 전이면 아직 아무것도 안 나간 것 → 취소로 처리
    IF now() < v_first THEN
        RETURN jsonb_build_object('success', false, 'message', '수령 전 — 취소로 처리');
    END IF;

    FOR v_row, v_gid IN
        SELECT r.rental_id, r.game_id FROM public.rentals r
        WHERE (r.rental_id = ANY(COALESCE(v_req.hold_rental_ids, '{}')) OR r.note = v_note)
          AND r.type = 'HOLD' AND r.returned_at IS NULL
        ORDER BY r.game_id, r.rental_id
    LOOP
        PERFORM 1 FROM public.games WHERE id = v_gid FOR UPDATE;
        UPDATE public.rentals SET returned_at = now()
        WHERE rental_id = v_row AND returned_at IS NULL;
        v_closed := v_closed + 1;
        v_gids := array_append(v_gids, v_gid);
    END LOOP;

    UPDATE public.rental_requests
    SET status = 'returned',
        reviewed_by = auth.uid(),
        reviewed_at = now()
    WHERE id = p_request_id;

    FOR v_gid IN SELECT DISTINCT g FROM unnest(v_gids) AS t(g) ORDER BY g LOOP
        PERFORM public.recalc_game_availability(v_gid);
    END LOOP;

    -- 단체 연체 일수: 기한 다음 날(KST)부터 1일 (프런트 holdOverdueDays 와 같은 식)
    v_overdue := GREATEST(0,
        (now() AT TIME ZONE 'Asia/Seoul')::date
        - ((v_due - interval '1 millisecond') AT TIME ZONE 'Asia/Seoul')::date);

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (NULL, auth.uid(), 'RENTAL_REQUEST_RETURN',
            jsonb_build_object('request_id', p_request_id, 'closed_holds', v_closed,
                               'due_date', v_due, 'overdue_days', v_overdue));

    RETURN jsonb_build_object('success', true, 'closed_holds', v_closed, 'overdue_days', v_overdue);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: safe_delete_game
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.safe_delete_game(p_game_id integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    -- [SECURE] 권한 체크
    IF NOT EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = auth.uid() AND role_key IN ('admin', 'executive')) THEN
        RETURN jsonb_build_object('success', false, 'message', '접근 권한이 없습니다.');
    END IF;
    IF EXISTS (SELECT 1 FROM public.rentals WHERE game_id = p_game_id AND returned_at IS NULL) THEN
        RETURN jsonb_build_object('success', false, 'message', '대여/찜 중인 내역이 있어 삭제할 수 없습니다.');
    END IF;
    DELETE FROM public.games WHERE id = p_game_id;
    RETURN jsonb_build_object('success', true);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: send_user_log
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.send_user_log(p_game_id integer DEFAULT NULL::integer, p_action_type text DEFAULT 'ACTION'::text, p_details jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    IF auth.uid() IS NULL THEN
        RETURN jsonb_build_object('success', false, 'message', '로그인이 필요합니다.');
    END IF;

    IF p_action_type IS NULL OR p_action_type NOT IN (
        'ACTION', 'VIEW', 'SEARCH', 'FILTER_CHANGE', 'MISS', 'STOCK_REQUEST',
        'OUT_OF_STOCK_VIEW', 'RESOURCE_CLICK', 'STATUS_CHANGE'
    ) THEN
        RETURN jsonb_build_object('success', false, 'message', '허용되지 않은 로그 유형입니다.');
    END IF;

    IF p_details IS NOT NULL AND pg_column_size(p_details) > 4096 THEN
        RETURN jsonb_build_object('success', false, 'message', '로그 상세가 너무 큽니다.');
    END IF;

    INSERT INTO public.logs (game_id, user_id, action_type, details)
    VALUES (p_game_id, auth.uid(), p_action_type, p_details);
    RETURN jsonb_build_object('success', true);
EXCEPTION WHEN OTHERS THEN RETURN jsonb_build_object('success', false, 'message', SQLERRM);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: set_private_config
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.set_private_config(p_key text, p_value text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION '관리자 권한이 필요합니다.';
    END IF;
    INSERT INTO public.private_config (key, value, updated_at)
    VALUES (p_key, p_value, now())
    ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now();
END;
$function$

-- ----------------------------------------------------------------
-- 함수: tg_profiles_guard_columns
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.tg_profiles_guard_columns()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
BEGIN
  IF current_user NOT IN ('authenticated','anon') THEN
    RETURN new;
  END IF;
  IF public.is_admin() THEN
    RETURN new;
  END IF;
  new.is_paid            := old.is_paid;
  new.penalty            := old.penalty;
  new.current_points     := old.current_points;
  new.activity_point     := old.activity_point;
  new.status             := old.status;
  new.student_id         := old.student_id;
  new.is_semester_fixed  := old.is_semester_fixed;
  new.joined_semester    := old.joined_semester;
  new.last_paid_semester := old.last_paid_semester;
  RETURN new;
END
$function$

-- ----------------------------------------------------------------
-- 함수: update_my_semester
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.update_my_semester(new_semester text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_is_fixed boolean;
BEGIN
  -- 1. 현재 고정 여부 확인
  SELECT is_semester_fixed INTO v_is_fixed
  FROM public.profiles
  WHERE id = v_user_id;
  -- 2. 이미 고정된 경우 수정 불가
  IF v_is_fixed THEN
    RETURN json_build_object('success', false, 'message', '이미 가입 학기가 확정되어 수정할 수 없습니다.');
  END IF;
  -- 3. 업데이트 및 고정 (최초 1회만 가능하도록)
  UPDATE public.profiles
  SET joined_semester = new_semester,
      is_semester_fixed = true
  WHERE id = v_user_id;
  RETURN json_build_object('success', true, 'message', '가입 학기가 저장되었습니다.');
EXCEPTION WHEN OTHERS THEN
  RETURN json_build_object('success', false, 'message', SQLERRM);
END;
$function$

-- ----------------------------------------------------------------
-- 함수: withdraw_user
-- ----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.withdraw_user(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE v_penalty INTEGER;
BEGIN
    IF auth.uid() != p_user_id THEN RETURN jsonb_build_object('success', false, 'message', '권한이 없습니다.'); END IF;
    IF EXISTS (SELECT 1 FROM public.rentals WHERE user_id = p_user_id AND returned_at IS NULL) THEN RETURN jsonb_build_object('success', false, 'message', '반납하지 않은 게임이 있습니다.'); END IF;

    SELECT penalty INTO v_penalty FROM public.profiles WHERE id = p_user_id;
    IF v_penalty > 0 THEN RETURN jsonb_build_object('success', false, 'message', '미정산 패널티가 있습니다.'); END IF;
    DELETE FROM public.point_transactions WHERE user_id = p_user_id;
    DELETE FROM public.user_roles WHERE user_id = p_user_id;
    UPDATE public.reviews SET user_id = NULL, author_name = '탈퇴 회원' WHERE user_id = p_user_id;
    UPDATE public.rentals SET user_id = NULL, renter_name = '탈퇴 회원' WHERE user_id = p_user_id;
    DELETE FROM public.profiles WHERE id = p_user_id;
    -- 계정 자체는 남기되 로그인·토큰 갱신을 막는다
    UPDATE auth.users SET banned_until = '9999-12-31'::timestamptz WHERE id = p_user_id;
    DELETE FROM auth.sessions WHERE user_id = p_user_id;
    RETURN jsonb_build_object('success', true);
END;
$function$
