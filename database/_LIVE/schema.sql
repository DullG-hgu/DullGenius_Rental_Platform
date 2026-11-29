-- ================================================================
-- SCHEMA — Tables (public schema 현재 배포 상태)
-- 프로젝트: hptvqangstiaatdtusrg
-- 생성 시각: 2026. 11. 30. AM 2:08:54
-- 생성 스크립트: scripts/pull_schema.js
-- (자동 생성 파일 — 직접 수정하지 마세요)
-- ================================================================

-- 총 40개 테이블

-- ----------------------------------------------------------------
-- 테이블: allowed_users
-- ----------------------------------------------------------------
CREATE TABLE public.allowed_users (
  student_id text NOT NULL PRIMARY KEY,
  name text NOT NULL,
  phone text,
  role text DEFAULT 'member'::text,
  joined_semester text
);

-- ----------------------------------------------------------------
-- 테이블: app_config
-- ----------------------------------------------------------------
CREATE TABLE public.app_config (
  key text NOT NULL PRIMARY KEY,
  value jsonb NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT timezone('utc'::text, now())
);

-- ----------------------------------------------------------------
-- 테이블: bgg_terms
-- ----------------------------------------------------------------
CREATE TABLE public.bgg_terms (
  id int4 NOT NULL PRIMARY KEY,
  kind text NOT NULL,
  name_en text NOT NULL,
  name_ko text,
  created_at timestamptz NOT NULL DEFAULT now(),
  family_group text,
  tag_id int4  -- FK → tags(id)
);

-- ----------------------------------------------------------------
-- 테이블: damage_reports
-- ----------------------------------------------------------------
CREATE TABLE public.damage_reports (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id uuid NOT NULL,  -- FK → profiles(id)
  game_id int8,  -- FK → games(id)
  game_name text NOT NULL,
  content text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  status text DEFAULT 'pending'::text
);

-- ----------------------------------------------------------------
-- 테이블: dues_proofs
-- ----------------------------------------------------------------
CREATE TABLE public.dues_proofs (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id uuid,  -- FK → profiles(id)
  student_id text NOT NULL,
  semester text NOT NULL,
  source text NOT NULL DEFAULT 'site'::text,
  status text NOT NULL,
  reason text,
  amount int4,
  account_tail text,
  image_path text,
  file_hash text,
  created_at timestamptz NOT NULL DEFAULT now(),
  reviewed_by uuid,
  reviewed_at timestamptz
);

-- ----------------------------------------------------------------
-- 테이블: event_payment_logs
-- ----------------------------------------------------------------
CREATE TABLE public.event_payment_logs (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  registration_id uuid NOT NULL,  -- FK → event_registrations(id)
  action text NOT NULL,
  amount int4,
  note text,
  performed_by uuid,  -- FK → profiles(id)
  created_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: event_registrations
-- ----------------------------------------------------------------
CREATE TABLE public.event_registrations (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  event_id uuid NOT NULL,  -- FK → events(id)
  team_id uuid,  -- FK → event_teams(id)
  user_id uuid NOT NULL,  -- FK → profiles(id)
  applicant_name text NOT NULL,
  applicant_student_id text,
  applicant_phone text,
  membership_tier text NOT NULL,
  fee_amount int4 NOT NULL DEFAULT 0,
  is_invited bool NOT NULL DEFAULT false,
  status text NOT NULL DEFAULT 'pending'::text,
  payment_deadline_at timestamptz,
  payment_received_at timestamptz,
  expected_depositor_name text,
  actual_depositor_name text,
  extra_answers jsonb NOT NULL DEFAULT '{}'::jsonb,
  privacy_consent_at timestamptz,
  photo_consent bool NOT NULL DEFAULT false,
  checked_in_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  cancelled_at timestamptz,
  cancel_reason text
);

-- ----------------------------------------------------------------
-- 테이블: event_teams
-- ----------------------------------------------------------------
CREATE TABLE public.event_teams (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  event_id uuid NOT NULL,  -- FK → events(id)
  team_name text NOT NULL,
  invite_code text NOT NULL,
  leader_user_id uuid NOT NULL,  -- FK → profiles(id)
  size_target int4 NOT NULL,
  status text NOT NULL DEFAULT 'forming'::text,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: events
-- ----------------------------------------------------------------
CREATE TABLE public.events (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  slug text NOT NULL,
  title text NOT NULL,
  subtitle text,
  status text NOT NULL DEFAULT 'draft'::text,
  hero_image_url text,
  bg_color text DEFAULT '#1a1a2e'::text,
  accent_color text DEFAULT '#667eea'::text,
  extra_images jsonb NOT NULL DEFAULT '[]'::jsonb,
  recruit_start_at timestamptz NOT NULL,
  recruit_end_at timestamptz NOT NULL,
  event_start_at timestamptz NOT NULL,
  event_end_at timestamptz,
  location text,
  capacity int4,
  capacity_unit text NOT NULL DEFAULT 'person'::text,
  waitlist_enabled bool NOT NULL DEFAULT true,
  participation_mode text NOT NULL DEFAULT 'individual'::text,
  team_size_min int4,
  team_size_max int4,
  pricing jsonb NOT NULL DEFAULT '{}'::jsonb,
  account_bank text,
  account_number text,
  account_holder text,
  toss_send_url text,
  kakaopay_send_url text,
  payment_deadline_hours int4 NOT NULL DEFAULT 48,
  description text,
  schedule_items jsonb NOT NULL DEFAULT '[]'::jsonb,
  faq_items jsonb NOT NULL DEFAULT '[]'::jsonb,
  prize_text text,
  refund_policy text,
  extra_questions jsonb NOT NULL DEFAULT '[]'::jsonb,
  require_privacy_consent bool NOT NULL DEFAULT true,
  require_photo_consent bool NOT NULL DEFAULT false,
  created_by uuid,  -- FK → profiles(id)
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  deleted_at timestamptz,
  allow_walk_in bool NOT NULL DEFAULT true
);

-- ----------------------------------------------------------------
-- 테이블: fun_quiz_public
-- ----------------------------------------------------------------
CREATE TABLE public.fun_quiz_public (
  user_id uuid NOT NULL PRIMARY KEY,
  is_public bool NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: fun_quiz_responses
-- ----------------------------------------------------------------
CREATE TABLE public.fun_quiz_responses (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id uuid NOT NULL,
  answers _int2 NOT NULL,
  eight _numeric NOT NULL,
  four _numeric NOT NULL,
  code text NOT NULL,
  version text NOT NULL,
  consented_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: fun_rating_overrides
-- ----------------------------------------------------------------
CREATE TABLE public.fun_rating_overrides (
  game_id int4 NOT NULL PRIMARY KEY,  -- FK → games(id)
  mode text NOT NULL,
  note text,
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: fun_rating_scores
-- ----------------------------------------------------------------
CREATE TABLE public.fun_rating_scores (
  user_id uuid NOT NULL PRIMARY KEY,  -- FK → users(id)
  game_id int4 NOT NULL PRIMARY KEY,  -- FK → games(id)
  control int2,
  downtime int2,
  autonomy int2,
  interaction int2,
  intuition int2,
  design int2,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: fun_tier_lists
-- ----------------------------------------------------------------
CREATE TABLE public.fun_tier_lists (
  user_id uuid NOT NULL PRIMARY KEY,  -- FK → users(id)
  template_id uuid NOT NULL PRIMARY KEY,  -- FK → fun_tier_templates(id)
  labels _text NOT NULL DEFAULT ARRAY[''::text, ''::text, ''::text, ''::text, ''::text],
  is_public bool NOT NULL DEFAULT false,
  started_at timestamptz,
  last_seq int8,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: fun_tier_placements
-- ----------------------------------------------------------------
CREATE TABLE public.fun_tier_placements (
  user_id uuid NOT NULL PRIMARY KEY,  -- FK → fun_tier_lists(user_id)
  template_id uuid NOT NULL PRIMARY KEY,  -- FK → fun_tier_lists(template_id)
  game_id int4 NOT NULL PRIMARY KEY,  -- FK → games(id)
  tier bpchar(1) NOT NULL,
  pos int2 NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: fun_tier_templates
-- ----------------------------------------------------------------
CREATE TABLE public.fun_tier_templates (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  slug text NOT NULL,
  title text NOT NULL,
  description text,
  filter jsonb NOT NULL DEFAULT '{}'::jsonb,
  min_sample int4 NOT NULL DEFAULT 3,
  is_active bool NOT NULL DEFAULT true,
  sort_order int4 NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: fun_worldcup_matches
-- ----------------------------------------------------------------
CREATE TABLE public.fun_worldcup_matches (
  run_id uuid NOT NULL PRIMARY KEY,  -- FK → fun_worldcup_runs(id)
  round_size int4 NOT NULL PRIMARY KEY,
  match_no int4 NOT NULL PRIMARY KEY,
  top_game_id int4 NOT NULL,
  bottom_game_id int4 NOT NULL,
  winner_game_id int4 NOT NULL,
  picked_top bool NOT NULL,
  decide_ms int4,
  created_at timestamptz NOT NULL DEFAULT now(),
  top_unplayed bool NOT NULL DEFAULT false,
  bottom_unplayed bool NOT NULL DEFAULT false
);

-- ----------------------------------------------------------------
-- 테이블: fun_worldcup_runs
-- ----------------------------------------------------------------
CREATE TABLE public.fun_worldcup_runs (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  theme_id uuid NOT NULL,  -- FK → fun_worldcup_themes(id)
  size int4 NOT NULL,
  bracket _int4 NOT NULL,
  top_first _bool NOT NULL,
  user_id uuid,
  anon_id uuid,
  is_member bool NOT NULL,
  status text NOT NULL DEFAULT 'started'::text,
  champion_game_id int4,
  started_at timestamptz NOT NULL DEFAULT now(),
  finished_at timestamptz,
  players int4,
  last_seq int8,
  weights _text
);

-- ----------------------------------------------------------------
-- 테이블: fun_worldcup_themes
-- ----------------------------------------------------------------
CREATE TABLE public.fun_worldcup_themes (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  slug text NOT NULL,
  title text NOT NULL,
  description text,
  filter jsonb NOT NULL DEFAULT '{}'::jsonb,
  allowed_sizes _int4 NOT NULL DEFAULT '{8,16,32,64}'::integer[],
  is_active bool NOT NULL DEFAULT true,
  sort_order int4 NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: fun_worldcup_undos
-- ----------------------------------------------------------------
CREATE TABLE public.fun_worldcup_undos (
  id int8 NOT NULL PRIMARY KEY,
  run_id uuid NOT NULL,  -- FK → fun_worldcup_runs(id)
  round_size int4 NOT NULL,
  match_no int4 NOT NULL,
  top_game_id int4 NOT NULL,
  bottom_game_id int4 NOT NULL,
  winner_game_id int4 NOT NULL,
  undone_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: game_bgg_terms
-- ----------------------------------------------------------------
CREATE TABLE public.game_bgg_terms (
  game_id int4 NOT NULL PRIMARY KEY,  -- FK → games(id)
  term_id int4 NOT NULL PRIMARY KEY,  -- FK → bgg_terms(id)
  fetched_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: game_daily_stats
-- ----------------------------------------------------------------
CREATE TABLE public.game_daily_stats (
  id int8 NOT NULL PRIMARY KEY,
  game_id int4 NOT NULL,  -- FK → games(id)
  date date NOT NULL DEFAULT CURRENT_DATE,
  view_count int4 DEFAULT 1
);

-- ----------------------------------------------------------------
-- 테이블: game_info_reports
-- ----------------------------------------------------------------
CREATE TABLE public.game_info_reports (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  game_id int4,  -- FK → games(id)
  game_name text NOT NULL,
  field text NOT NULL,
  shown_value text,
  note text,
  source text NOT NULL DEFAULT 'worldcup'::text,
  user_id uuid,
  anon_id uuid,
  status text NOT NULL DEFAULT 'pending'::text,
  created_at timestamptz NOT NULL DEFAULT now(),
  resolved_at timestamptz,
  resolved_by uuid
);

-- ----------------------------------------------------------------
-- 테이블: game_requests
-- ----------------------------------------------------------------
CREATE TABLE public.game_requests (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id uuid NOT NULL,  -- FK → profiles(id)
  game_title text NOT NULL,
  description text,
  created_at timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  status text DEFAULT 'pending'::text
);

-- ----------------------------------------------------------------
-- 테이블: game_tags
-- ----------------------------------------------------------------
CREATE TABLE public.game_tags (
  game_id int4 NOT NULL PRIMARY KEY,  -- FK → games(id)
  tag_id int4 NOT NULL PRIMARY KEY,  -- FK → tags(id)
  is_core bool NOT NULL DEFAULT false,
  source text NOT NULL,
  confirmed bool NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: games
-- ----------------------------------------------------------------
CREATE TABLE public.games (
  id int4 NOT NULL DEFAULT nextval('games_id_seq'::regclass) PRIMARY KEY,
  name text NOT NULL,
  category text,
  image text,
  naver_id text,
  bgg_id text,
  difficulty numeric,
  tags text,
  total_views int4 DEFAULT 0,
  dibs_count int4 DEFAULT 0,
  review_count int4 DEFAULT 0,
  avg_rating numeric DEFAULT 0.0,
  created_at timestamptz DEFAULT now(),
  video_url text,
  manual_url text,
  quantity int4 DEFAULT 1,
  available_count int4,
  recommendation_text text,
  is_rentable bool DEFAULT true,
  owner text,
  playingtime text,
  min_players int4,
  max_players int4,
  genres _text,
  min_playtime int4,
  max_playtime int4,
  base_game_id int4,  -- FK → games(id)
  best_players _int4,
  recommended_players _int4,
  numplayers_votes int4,
  retired_at timestamptz
);

-- ----------------------------------------------------------------
-- 테이블: logs
-- ----------------------------------------------------------------
CREATE TABLE public.logs (
  log_id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  game_id int4,  -- FK → games(id)
  user_id uuid,  -- FK → profiles(id)
  action_type text NOT NULL,
  details jsonb,
  created_at timestamptz DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: matches
-- ----------------------------------------------------------------
CREATE TABLE public.matches (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  game_id int4,  -- FK → games(id)
  played_at timestamptz DEFAULT now(),
  players jsonb NOT NULL,
  winner_id uuid,
  verified_at timestamptz
);

-- ----------------------------------------------------------------
-- 테이블: member_applications
-- ----------------------------------------------------------------
CREATE TABLE public.member_applications (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  student_id text NOT NULL,
  name text,
  phone text,
  department text,
  track text,
  semester text NOT NULL,
  submitted_at timestamptz,
  received_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: point_transactions
-- ----------------------------------------------------------------
CREATE TABLE public.point_transactions (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id uuid,  -- FK → profiles(id)
  amount int4 NOT NULL,
  type text,
  reason text,
  created_at timestamptz DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: private_config
-- ----------------------------------------------------------------
CREATE TABLE public.private_config (
  key text NOT NULL PRIMARY KEY,
  value text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: profiles
-- ----------------------------------------------------------------
CREATE TABLE public.profiles (
  id uuid NOT NULL PRIMARY KEY,  -- FK → users(id)
  student_id text NOT NULL,
  name text NOT NULL,
  phone text,
  is_paid bool DEFAULT false,
  penalty int4 DEFAULT 0,
  joined_semester text,
  activity_point int4 DEFAULT 0,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  current_points int4 DEFAULT 0,
  is_semester_fixed bool DEFAULT false,
  status text DEFAULT 'active'::text,
  last_paid_semester text
);

-- ----------------------------------------------------------------
-- 테이블: rental_requests
-- ----------------------------------------------------------------
CREATE TABLE public.rental_requests (
  id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  submitted_at timestamptz NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  requester_name text NOT NULL,
  requester_phone text NOT NULL,
  org_type text,
  org_name text,
  event_overview text,
  event_schedule text,
  audience_notes text,
  requested_games_raw text NOT NULL,
  game_count int4,
  rental_fee int4,
  rental_duration_raw text,
  pickup_raw text,
  is_free bool NOT NULL DEFAULT false,
  matched_game_ids _int4 NOT NULL DEFAULT '{}'::integer[],
  pickup_at timestamptz,
  duration_days int4,
  status text NOT NULL DEFAULT 'pending'::text,
  review_note text,
  reviewed_by uuid,  -- FK → profiles(id)
  reviewed_at timestamptz,
  hold_rental_ids _uuid NOT NULL DEFAULT '{}'::uuid[],
  raw_payload jsonb
);

-- ----------------------------------------------------------------
-- 테이블: rentals
-- ----------------------------------------------------------------
CREATE TABLE public.rentals (
  rental_id uuid NOT NULL DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id uuid,  -- FK → profiles(id)
  game_name text,
  borrowed_at timestamptz DEFAULT now(),
  due_date timestamptz NOT NULL,
  returned_at timestamptz,
  extension_count int4 DEFAULT 0,
  overdue_fee int4 DEFAULT 0,
  note text,
  type text DEFAULT 'RENT'::text,
  renter_name text,
  game_id int4 NOT NULL,  -- FK → games(id)
  source text DEFAULT 'admin'::text
);

-- ----------------------------------------------------------------
-- 테이블: reviews
-- ----------------------------------------------------------------
CREATE TABLE public.reviews (
  review_id int4 NOT NULL DEFAULT nextval('reviews_review_id_seq'::regclass) PRIMARY KEY,
  game_id int4,  -- FK → games(id)
  user_id uuid,  -- FK → profiles(id)
  author_name text NOT NULL,
  rating int4,
  content text,
  created_at timestamptz DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: roles
-- ----------------------------------------------------------------
CREATE TABLE public.roles (
  role_key text NOT NULL PRIMARY KEY,
  display_name text NOT NULL,
  permissions jsonb DEFAULT '{}'::jsonb
);

-- ----------------------------------------------------------------
-- 테이블: tags
-- ----------------------------------------------------------------
CREATE TABLE public.tags (
  id int4 NOT NULL DEFAULT nextval('tags_id_seq'::regclass) PRIMARY KEY,
  name text NOT NULL,
  layer text NOT NULL,
  grp text,
  sort int4 NOT NULL DEFAULT 0,
  description text,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: user_game_mark_events
-- ----------------------------------------------------------------
CREATE TABLE public.user_game_mark_events (
  id int8 NOT NULL PRIMARY KEY,
  user_id uuid NOT NULL,  -- FK → users(id)
  game_id int4 NOT NULL,  -- FK → games(id)
  status text NOT NULL,
  source text NOT NULL,
  run_id uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: user_game_marks
-- ----------------------------------------------------------------
CREATE TABLE public.user_game_marks (
  user_id uuid NOT NULL PRIMARY KEY,  -- FK → users(id)
  game_id int4 NOT NULL PRIMARY KEY,  -- FK → games(id)
  status text NOT NULL,
  source text NOT NULL,
  run_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------
-- 테이블: user_roles
-- ----------------------------------------------------------------
CREATE TABLE public.user_roles (
  user_id uuid NOT NULL PRIMARY KEY,  -- FK → profiles(id)
  role_key text NOT NULL PRIMARY KEY,  -- FK → roles(role_key)
  assigned_at timestamptz DEFAULT now()
);
