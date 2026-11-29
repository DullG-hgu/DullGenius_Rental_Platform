// 전략게임 평가실 — 게임 하나의 조회·평가 모달 (아래에서 올라오는 시트)
// 축별 평균·평가 인원 + 내 평가(1~5 / 모름). 저장·지우기 후 닫힌다.
import React, { useEffect, useId, useState } from 'react';
import { Link } from 'react-router-dom';
import { useFocusTrap } from '../../hooks/useFocusTrap.jsx';
import { useBodyScrollLock } from '../../hooks/useBodyScrollLock.jsx';
import { useToast } from '../../contexts/ToastContext';
import { deleteMyRating, saveMyRating } from '../../api_fun';
import { AXES, emptyScores, formatAvg } from './axes';

export default function RatingModal({ game, image, mine, minCount, loggedIn, onLogin, onClose, onSaved }) {
    const titleId = useId();
    const open = !!game;
    const ref = useFocusTrap({ active: open, onEscape: onClose });
    useBodyScrollLock(open);
    const { showToast } = useToast();
    const [scores, setScores] = useState(emptyScores);
    const [busy, setBusy] = useState(false);

    useEffect(() => { setScores({ ...emptyScores(), ...(mine || {}) }); }, [game?.id, mine]);

    if (!open) return null;

    const hasAny = Object.values(scores).some((v) => v != null);
    const dirty = AXES.some((a) => (scores[a.key] ?? null) !== (mine?.[a.key] ?? null));

    const run = async (fn, okMsg, failMsg) => {
        setBusy(true);
        try {
            const row = await fn();
            onSaved(game.id, row);
            showToast(okMsg(row), { type: 'success' });
            onClose();
        } catch (e) {
            console.error(e);
            showToast(failMsg, { type: 'error' });
        } finally {
            setBusy(false);
        }
    };

    const save = () => run(
        async () => {
            const payload = Object.fromEntries(AXES.map((a) => [a.key, scores[a.key] ?? null]));
            const res = await saveMyRating(game.id, payload);
            return res?.mine ?? null;
        },
        (row) => (row ? '평가 저장' : '평가 지움'),
        '저장하지 못함 — 잠시 뒤 다시 시도',
    );

    const remove = () => run(
        async () => { await deleteMyRating(game.id); return null; },
        () => '평가 지움',
        '지우지 못함 — 잠시 뒤 다시 시도',
    );

    const toggle = (key, value) => setScores((s) => ({ ...s, [key]: s[key] === value ? null : value }));

    return (
        <div className="rc-modal-backdrop" onClick={busy ? undefined : onClose}>
            <div ref={ref} className="rc-modal" role="dialog" aria-modal="true" aria-labelledby={titleId}
                onClick={(e) => e.stopPropagation()}>
                <div className="rc-modal-head">
                    <div className="rc-modal-headline">
                        {image
                            ? <img className="rc-modal-thumb" src={image} alt="" />
                            : <span className="rc-modal-thumb rc-thumb-fallback">{game.name.slice(0, 1)}</span>}
                        <div>
                            <h3 id={titleId}>{game.name}</h3>
                            <div className="rc-modal-sub">
                                <span>{game.rank}위 · 웨이트 {Number(game.weight).toFixed(2)}</span>
                                {game.honor && <span className="rc-badge rc-badge-honor">명예</span>}
                                {!game.rentable && <span className="rc-badge">대여 불가</span>}
                            </div>
                        </div>
                    </div>
                    <button type="button" className="rc-modal-close" onClick={onClose} aria-label="닫기" disabled={busy}>✕</button>
                </div>

                <div className="rc-modal-body">
                    <h4 className="rc-section-title">모두의 평가 <span>{game.raters}명</span></h4>
                    <ul className="rc-avg-list">
                        {AXES.map((a) => {
                            const n = game.n?.[a.key] ?? 0;
                            const avg = game.avg?.[a.key];
                            return (
                                <li key={a.key}>
                                    <span className="rc-avg-name">{a.name}</span>
                                    <span className="rc-avg-value">{formatAvg(avg)}</span>
                                    <span className="rc-avg-n">{avg == null && n < minCount ? `${n}/${minCount}명` : `${n}명`}</span>
                                </li>
                            );
                        })}
                    </ul>

                    {!loggedIn ? (
                        <button type="button" className="fun-secondary-btn rc-full" onClick={onLogin}>로그인하고 평가하기</button>
                    ) : (
                        <>
                            <h4 className="rc-section-title">내 평가 <span>해본 게임만 · 모르는 축은 「모름」</span></h4>
                            {AXES.map((a) => (
                                <fieldset key={a.key} className="rc-axis">
                                    <legend>
                                        <strong>{a.name}</strong>
                                        <span className="rc-axis-range">5 {a.high} · 1 {a.low}</span>
                                        {a.note && <span className="rc-axis-note">{a.note}</span>}
                                    </legend>
                                    <div className="rc-score-row">
                                        {[1, 2, 3, 4, 5].map((v) => (
                                            <button key={v} type="button" aria-pressed={scores[a.key] === v}
                                                className={`rc-score${scores[a.key] === v ? ' is-on' : ''}`}
                                                onClick={() => toggle(a.key, v)} disabled={busy}
                                                aria-label={`${a.name} ${v}점`}>{v}</button>
                                        ))}
                                        <button type="button" aria-pressed={scores[a.key] == null}
                                            className={`rc-score rc-score-none${scores[a.key] == null ? ' is-on' : ''}`}
                                            onClick={() => setScores((s) => ({ ...s, [a.key]: null }))} disabled={busy}>모름</button>
                                    </div>
                                </fieldset>
                            ))}
                            <p className="rc-editor-foot">저장하면 이 게임이 「해봄」으로 표시됨</p>
                        </>
                    )}
                    <Link to={`/game/${game.id}`} className="rc-detail-link">게임 정보 보기 →</Link>
                </div>

                {loggedIn && (
                    <div className="rc-modal-foot">
                        {mine && <button type="button" className="fun-secondary-btn" onClick={remove} disabled={busy}>평가 지우기</button>}
                        <button type="button" className="fun-primary-btn" onClick={save} disabled={busy || !dirty || (!hasAny && !mine)}>
                            {busy ? '저장 중' : '저장'}
                        </button>
                    </div>
                )}
            </div>
        </div>
    );
}
