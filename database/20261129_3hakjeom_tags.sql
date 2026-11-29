-- 2026-11-29 #3학점 태그 정리 (사용자 결정)
-- 추가: 난이도 3.0+ 인데 빠져 있던 26년 신규 3종. 체스(3.64)는 룰이 쉬워 제외.
-- 제거: 「초 고난도」라기엔 가벼운 5종 (BGG 웨이트 1.83~2.39).

-- 적용
UPDATE games SET tags = btrim(coalesce(tags,'') || ' #3학점')
WHERE id IN (262, 264, 275) AND coalesce(tags,'') !~ '#3학점';

UPDATE games SET tags = btrim(regexp_replace(tags, '(^|\s)#3학점(?=\s|$)', '', 'g'))
WHERE id IN (39, 91, 94, 135, 170);

-- 되돌리기 (적용 직전 값)
-- UPDATE games x SET tags = b.tags FROM (VALUES
--   (39, '#3학점 #협력'), (91, '#3학점 #대인원'), (94, '#3학점 #2인 #대인원'),
--   (135, '#3학점 #2인'), (170, '#3학점 #협력'),
--   (262, '#26'), (264, '#26'), (275, '#전쟁 #2차세계대전 #동맹국과연합국 #26')
-- ) AS b(id, tags) WHERE x.id = b.id;
