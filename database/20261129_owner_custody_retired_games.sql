-- 2026-11-29 소유자 보관(OWNER)·떠난 게임(retired_at)
--
-- 개인 소유 게임을 주인이 가져갔을 때 연체로 잡히던 문제 (2026-09-27 김강훈 머더 5종).
--   소유자 보관: rentals.type = 'OWNER'. 기한·연체 없음, 관리자가 「돌아옴」을 누를 때까지 재고 1개를 점유.
--                due_date 는 NOT NULL 이라 수령 시각을 넣고 화면에서는 쓰지 않는다.
--                user_id 는 비우고 renter_name 에 소유자(games.owner)를 적는다 — 회원 대여 이력·탈퇴 검사와 떼어 둔다.
--   떠난 게임:   games.retired_at. 졸업 등으로 영영 안 돌아오는 게임. 행은 지우지 않는다(리뷰·통계 보존).
--                마지막 재고가 떠나면 quantity 0 + retired_at. 부원 목록(get_games_with_rentals)에서 빠지고 상세는 열린다.
--                같은 게임을 다시 들이면 admin_restore_game 으로 되살린다.
-- 회원 대여 통계(type='RENT')에는 원래 안 들어간다. 점유 계산·단체대여 충돌·활동 분석만 고친다.

ALTER TABLE public.games ADD COLUMN IF NOT EXISTS retired_at timestamptz;
COMMENT ON COLUMN public.games.retired_at IS '떠난 게임(소유자가 영영 가져감 등) 시각. NULL 이면 보유 중. 행은 지우지 않는다';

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
$function$;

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
$function$;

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
$function$;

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
$function$;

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
$function$;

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
$function$;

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
$function$;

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
$function$;

-- ----------------------------------------------------------------
-- 소유자 회수: 열린 대여(RENT)를 소유자 보관으로 바꾸거나, 남은 재고 1개를 소유자 보관으로 잡는다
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
$function$;

-- ----------------------------------------------------------------
-- 소유자 보관 → 돌아옴 (다시 대여 가능)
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
$function$;

-- ----------------------------------------------------------------
-- 떠난 게임: 재고 1개를 영영 뺀다. 소유자 보관 건(p_rental_id)을 닫으며 빼거나, 남은 재고에서 뺀다.
-- 마지막 1개면 quantity 0 + retired_at. 행·리뷰·통계는 그대로 둔다.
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
$function$;

-- ----------------------------------------------------------------
-- 떠난 게임 되살리기: 같은 게임을 다시 들였을 때 옛 행을 다시 연다 (리뷰·통계가 이어진다)
-- p_owner 가 비면 동아리 소유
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
$function$;

-- 관리자 전용: CREATE FUNCTION 기본값이 PUBLIC EXECUTE 라 PUBLIC 까지 회수한다
REVOKE EXECUTE ON FUNCTION public.admin_owner_reclaim(integer, uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.admin_owner_return(integer, uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.admin_retire_game(integer, uuid, text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.admin_restore_game(integer, text, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_owner_reclaim(integer, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_owner_return(integer, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_retire_game(integer, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_restore_game(integer, text, integer) TO authenticated;
