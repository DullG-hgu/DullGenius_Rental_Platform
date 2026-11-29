// 게임 폼 안의 「전략게임 평가실」 분류 — spec_fun_records.md §5 fun_rating_overrides
// 자동(웨이트 순위로 결정) / 명예 포함(항상 들어감) / 제외(전략게임 아님).
// 게임 저장 버튼과 별개로 고르는 즉시 저장된다. 등록된 게임(id 있음)에서만 보인다.
import { useEffect, useState } from 'react';
import { useToast } from '../contexts/ToastContext';
import { fetchRatingOverride, setRatingOverride } from '../api_fun';

const OPTIONS = [
  { value: '', label: '자동 (웨이트 상위 50이면 들어감)' },
  { value: 'include', label: '명예 포함 (웨이트와 상관없이 들어감)' },
  { value: 'exclude', label: '제외 (전략게임 아님)' },
];

export default function RatingOverrideField({ gameId, disabled = false }) {
  const { showToast } = useToast();
  const [mode, setMode] = useState(null);
  const [state, setState] = useState('loading'); // loading | ready | error | saving

  useEffect(() => {
    if (!gameId) return undefined;
    let alive = true;
    setState('loading');
    fetchRatingOverride(gameId)
      .then((m) => { if (alive) { setMode(m ?? null); setState('ready'); } })
      .catch((e) => { console.error(e); if (alive) setState('error'); });
    return () => { alive = false; };
  }, [gameId]);

  if (!gameId) return null;

  const change = async (value) => {
    const next = value || null;
    const prev = mode;
    setMode(next);
    setState('saving');
    try {
      await setRatingOverride(gameId, next);
      setState('ready');
      showToast('평가실 분류 저장', { type: 'success' });
    } catch (e) {
      console.error(e);
      setMode(prev);
      setState('ready');
      showToast('평가실 분류를 저장하지 못함', { type: 'error' });
    }
  };

  return (
    <div className="admin-form-group">
      <label className="admin-label" htmlFor="rating-override">놀이터 「전략게임 평가실」</label>
      {state === 'error' ? (
        <div style={{ fontSize: '0.85em', color: 'var(--admin-text-sub)' }}>분류를 불러오지 못함</div>
      ) : (
        <select
          id="rating-override"
          className="admin-input"
          style={{ width: '100%' }}
          value={mode ?? ''}
          disabled={disabled || state === 'loading' || state === 'saving'}
          onChange={(e) => change(e.target.value)}
        >
          {OPTIONS.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
        </select>
      )}
      <div style={{ marginTop: '5px', fontSize: '0.75em', color: 'var(--admin-text-sub)' }}>
        고르는 즉시 저장 · 게임 저장 버튼과 별개
      </div>
    </div>
  );
}
