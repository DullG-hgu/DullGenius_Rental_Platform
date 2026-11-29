-- 2026-11-29 상황별 추천 버튼 확장 (A안: 해시태그 부착)
-- 버튼은 games.tags 해시태그를 글자로 맞춰 찾는다(useGameFilter). 버튼마다 태그를 붙인다.
-- 대상: 대여 가능·안 떠난 게임, 보드게임 분류, 확장판 제외. 트럼프 카드 카지노 칩 세트(id 220) 제외.
-- 기존 태그는 지우지 않고 뒤에 덧붙인다. 이미 같은 태그가 있으면 건너뛴다(재실행해도 안전).
-- 되돌리기: 20261129_recommend_buttons_rollback.sql

-- 1) 해시태그 부착
WITH g AS (
  SELECT * FROM games
  WHERE retired_at IS NULL AND is_rentable AND category = '보드게임' AND base_game_id IS NULL
    AND id <> 220
), t(id, tag) AS (
  SELECT id, '#26'     FROM g WHERE created_at > '2026-02-15'
  UNION ALL SELECT id, '#2인'    FROM g WHERE 2 = ANY(best_players) OR max_players = 2
  UNION ALL SELECT id, '#대인원' FROM g WHERE max_players >= 8
  UNION ALL SELECT id, '#20분'   FROM g WHERE max_playtime <= 20
  UNION ALL SELECT id, '#협력'   FROM g WHERE genres && ARRAY['협력']
  UNION ALL SELECT id, '#방탈출' FROM g WHERE genres && ARRAY['방탈출','시나리오']
), add AS (
  SELECT t.id, string_agg(t.tag, ' ' ORDER BY t.tag) AS new_tags
  FROM t JOIN games x ON x.id = t.id
  WHERE NOT (t.tag = ANY(regexp_split_to_array(coalesce(x.tags, ''), '\s+')))
  GROUP BY t.id
)
UPDATE games x
SET tags = btrim(coalesce(x.tags, '') || ' ' || add.new_tags)
FROM add WHERE x.id = add.id;

-- 2) 추천 버튼: 「25년도 신규」(#25) 내리고 새 버튼 6개를 뒤에 덧붙인다.
--    다른 기존 버튼은 그대로. 같은 value 버튼이 이미 있으면 덧붙이지 않는다.
UPDATE app_config c
SET value = (
  SELECT coalesce(jsonb_agg(e ORDER BY o), '[]'::jsonb)
  FROM (
    SELECT e, o FROM jsonb_array_elements(c.value) WITH ORDINALITY AS a(e, o)
    WHERE e->>'value' <> '#25'
    UNION ALL
    SELECT n.e, 1000 + n.o
    FROM jsonb_array_elements('[
      {"key":"btn_20261129_26",  "color":"#16a085", "label":"🆕 26년도 새로 들어온 보드게임", "value":"#26"},
      {"key":"btn_20261129_2p",  "color":"#e84393", "label":"👫 둘이서 딱 좋은 보드게임",      "value":"#2인"},
      {"key":"btn_20261129_big", "color":"#d35400", "label":"🎉 8명 넘게 모였을 때",           "value":"#대인원"},
      {"key":"btn_20261129_20m", "color":"#2980b9", "label":"⏱️ 20분 안에 끝나는 한 판",       "value":"#20분"},
      {"key":"btn_20261129_coop","color":"#27ae60", "label":"🤝 다 같이 이기는 협력 게임",     "value":"#협력"},
      {"key":"btn_20261129_esc", "color":"#34495e", "label":"🧩 방탈출·시나리오 게임",         "value":"#방탈출"}
    ]'::jsonb) WITH ORDINALITY AS n(e, o)
    WHERE NOT EXISTS (SELECT 1 FROM jsonb_array_elements(c.value) v WHERE v->>'value' = n.e->>'value')
  ) s
)
WHERE c.key = 'recommendations';
