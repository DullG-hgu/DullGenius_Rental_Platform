-- 2026-11-29 (b) rentals.type CHECK 에 'OWNER' 추가
-- 20261129_owner_custody_retired_games 를 적용한 뒤에야 rentals_type_check(RENT/DIBS/HOLD)가 있는 걸 알았다.
-- _LIVE/schema.sql 은 CHECK 제약을 싣지 않아 보이지 않았다. 이 제약이 없으면 admin_owner_reclaim 이 23514 로 실패한다.
ALTER TABLE public.rentals DROP CONSTRAINT IF EXISTS rentals_type_check;
ALTER TABLE public.rentals ADD CONSTRAINT rentals_type_check
  CHECK (type = ANY (ARRAY['RENT'::text, 'DIBS'::text, 'HOLD'::text, 'OWNER'::text]));
