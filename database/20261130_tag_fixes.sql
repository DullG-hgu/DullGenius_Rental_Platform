-- 2026-11-30 비판적 검증 후속 (사용자 승인)
-- 1) #대인원: 「최대 8인 이상」만으로 붙여 BGG 베스트 인원이 5명 이하인 게임까지 들어갔다(아컴 호러 등).
--    베스트 인원 정보가 있고 그 최댓값이 6 미만인 게임에서 #대인원을 뗀다. 베스트 정보가 없는 대화카드·파티류는 남긴다.
-- 2) 크세르크세스의 그림자(216): 오늘 머더미스터리로 옮김 → 머더 운영 기준 난이도 2.5로, 「26년도 새로 들어온 보드게임」 버튼(#26)에서 뺀다.

UPDATE games
SET tags = btrim(regexp_replace(tags, '(^|\s)#대인원(?=\s|$)', '', 'g'))
WHERE tags ~ '#대인원'
  AND best_players IS NOT NULL AND cardinality(best_players) > 0
  AND (SELECT max(x) FROM unnest(best_players) x) < 6;

UPDATE games
SET difficulty = 2.5,
    tags = NULLIF(btrim(regexp_replace(coalesce(tags, ''), '(^|\s)#26(?=\s|$)', '', 'g')), '')
WHERE id = 216 AND name = '크세르크세스의 그림자';

-- 되돌리기 (적용 직전 값)
-- UPDATE games x SET tags = b.tags FROM (VALUES
--   (38,'#대인원'),(49,'#순발력 #팀모임 #대인원'),(81,'#순발력 #25 #대인원'),(91,'#대인원'),
--   (94,'#2인 #대인원'),(95,'#3학점 #대인원 #협력'),(107,'#팀모임 #대인원'),(127,'#대인원'),
--   (140,'#대인원'),(171,'#대인원'),(186,'#순발력 #20분 #대인원 #협력'),(191,'#순발력 #20분 #대인원'),
--   (254,'#파티 #26 #대인원')
-- ) AS b(id, tags) WHERE x.id = b.id;
-- UPDATE games SET difficulty = 1.94, tags = '#26' WHERE id = 216;
