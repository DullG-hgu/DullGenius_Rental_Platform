-- 2026-11-29 데이터 정리: 9/27 키오스크로 「대여」된 소유자 회수 5건을 소유자 보관(OWNER)으로
-- 운영자 확인: 다섯 게임 모두 김강훈 소유, 잠시 가져간 것(돌아올 예정). 9/27 RENT 로그는 실제 찍힌 기록이라 그대로 둔다.
-- admin_owner_reclaim 과 같은 변경을 손으로 한다 (SQL 편집기에는 auth.uid() 가 없어 RPC 가 관리자 검사에서 막힌다).
BEGIN;

-- 소유자 칸이 비어 있던 두 개 (같은 날 등록된 이스터 에그 시리즈·뱀이 죽은 축제)
UPDATE public.games SET owner = '김강훈' WHERE id IN (198, 200) AND owner IS NULL;

WITH target AS (
  SELECT r.rental_id, r.game_id, r.user_id, r.renter_name
  FROM public.rentals r
  WHERE r.rental_id IN (
      '563c88d0-c1d5-4ac5-ab35-92f5d8979eae',  -- 203 이스터 에그 Ver.1
      '716877a2-2501-4e3a-83d9-1151c1764e9c',  -- 160 탁상탐정단 : 얼굴없는 앨리스
      'ba3f0bf5-7421-40b5-9ce1-25384c834b27',  -- 200 이스터 에그 Ver.2
      '9b710f21-5afa-47b5-b803-2b46218bb465',  -- 201 이스터 에그 Ver.3
      '5dab93b1-9cd0-45c1-ae06-7a56438906ee')  -- 198 뱀이 죽은 축제
    AND r.type = 'RENT' AND r.returned_at IS NULL
), upd AS (
  UPDATE public.rentals r
  SET type = 'OWNER', due_date = COALESCE(r.borrowed_at, now()), user_id = NULL, renter_name = '김강훈'
  FROM target t
  WHERE r.rental_id = t.rental_id
  RETURNING r.rental_id, r.game_id
)
INSERT INTO public.logs (game_id, user_id, action_type, details)
SELECT u.game_id, NULL, 'OWNER_RECLAIM',
       jsonb_build_object('rental_id', u.rental_id, 'owner', '김강훈', 'by', 'manual 2026-11-29',
                          'from_rental', true, 'prev_user_id', t.user_id, 'prev_renter', t.renter_name)
FROM upd u JOIN target t ON t.rental_id = u.rental_id;

SELECT public.recalc_game_availability(g) FROM unnest(ARRAY[160, 198, 200, 201, 203]) AS g;

COMMIT;
