// 전략게임 평가실 6축 — spec_fun_records.md §2. 전부 높을수록 좋음.
// key 는 DB 칸 이름(fun_rating_scores)과 같다. 바꾸면 RPC 도 함께 바꿔야 한다.
export const AXES = [
    { key: 'control', name: '랜덤 통제성', short: '통제', high: '변수 노출과 대응을 내가 정함', low: '운에 휘둘림' },
    { key: 'downtime', name: '장고 쾌적성', short: '장고', high: '기다리는 동안에도 할 일·계획거리', low: '남의 차례에 멍하니 대기' },
    { key: 'autonomy', name: '전략 자율성', short: '자율', high: '승점 경로를 내가 고름', low: '목표가 뽑기로 정해짐' },
    { key: 'interaction', name: '상호작용 쾌적성', short: '상호', high: '판의 조건을 바꾸는 간접 견제', low: '뺏기·때리기·협상 압박' },
    { key: 'intuition', name: '직관성', short: '직관', high: '테마와 규칙이 맞물려 한 번에 이해', low: '예외 규칙투성이, 룰북 왕복', note: '무거워도 자연스럽게 읽히면 높게' },
    { key: 'design', name: '컨셉 & 디자인', short: '디자인', high: '테마·그림·구성품이 몰입을 끌어올림', low: '테마가 겉돎·구성품 불편' },
];

export const AXIS_KEYS = AXES.map((a) => a.key);

export const emptyScores = () => Object.fromEntries(AXIS_KEYS.map((k) => [k, null]));

export const formatAvg = (v) => (v == null ? '–' : Number(v).toFixed(1));
