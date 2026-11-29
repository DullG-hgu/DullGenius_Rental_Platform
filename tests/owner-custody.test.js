// @vitest-environment node
// 소유자 보관(OWNER)·떠난 게임(retired_at) RPC — 2026-11-29 마이그레이션을 격리 PostgreSQL(PGlite)에서 돌린다
import { readFileSync } from 'node:fs';
import { PGlite } from '@electric-sql/pglite';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { calculateGameStatus } from '../src/lib/gameStatus';

const schema = readFileSync(new URL('../database/_LIVE/schema.sql', import.meta.url), 'utf8');
const live = readFileSync(new URL('../database/_LIVE/functions.sql', import.meta.url), 'utf8');
const migration = readFileSync(new URL('../database/20261129_owner_custody_retired_games.sql', import.meta.url), 'utf8');
// _LIVE/schema.sql 에는 CHECK 제약이 없다 — 운영의 rentals_type_check 를 (b) 마이그레이션으로 재현한다
const typeCheck = readFileSync(new URL('../database/20261129b_rentals_type_owner.sql', import.meta.url), 'utf8');
const adminId = '00000000-0000-0000-0000-0000000000aa';
const memberId = '00000000-0000-0000-0000-000000000001';
let db;

const fnFrom = (src, name) => {
    const start = src.indexOf(`CREATE OR REPLACE FUNCTION public.${name}(`);
    if (start < 0) throw new Error(`no function ${name}`);
    const body = src.indexOf('AS $function$', start);
    const end = src.indexOf('$function$', body + 13) + 10;
    return src.slice(start, end) + ';';
};
const scalar = async (sql, params = []) => Object.values((await db.query(sql, params)).rows[0])[0];
const rpc = (sql, params) => scalar(sql, params);

describe('소유자 보관·떠난 게임 RPC (PGlite)', () => {
    beforeAll(async () => {
        db = new PGlite();
        await db.exec(`CREATE ROLE anon; CREATE ROLE authenticated;
            CREATE SCHEMA auth;
            CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS
            $$ SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
            CREATE SEQUENCE games_id_seq;
            CREATE TABLE user_roles (user_id uuid, role_key text);`);
        for (const name of ['games', 'rentals', 'profiles', 'logs']) {
            await db.exec(schema.match(new RegExp(`CREATE TABLE public\\.${name} \\([\\s\\S]*?\\n\\);`))[0]);
        }
        await db.exec(`ALTER TABLE public.games ADD COLUMN IF NOT EXISTS retired_at timestamptz;`);
        await db.exec(typeCheck);
        await db.exec(fnFrom(live, 'is_admin'));
        await db.exec(fnFrom(live, 'recalc_game_availability'));
        for (const name of ['count_active_occupancy', 'admin_owner_reclaim', 'admin_owner_return', 'admin_retire_game', 'admin_restore_game', 'add_game_copy']) {
            await db.exec(fnFrom(migration, name));
        }
    }, 30000);

    beforeEach(async () => {
        await db.exec(`TRUNCATE rentals, games, profiles, user_roles, logs;
            INSERT INTO games(id, name, quantity, available_count, owner) VALUES
              (1, '소유 게임', 1, 0, '김소유'), (2, '동아리 게임', 1, 1, NULL), (3, '두 개', 2, 2, '김소유');
            INSERT INTO profiles(id, student_id, name) VALUES ('${memberId}', '1', '김소유');
            INSERT INTO user_roles VALUES ('${adminId}', 'admin');
            SET request.jwt.claim.sub = '${adminId}';`);
    });
    afterAll(async () => { await db?.close(); });

    const openRent = (game = 1) => scalar(`INSERT INTO rentals (game_id, user_id, game_name, type, borrowed_at, due_date)
        VALUES ($1, '${memberId}', 'x', 'RENT', now() - interval '60 days', now() - interval '59 days') RETURNING rental_id`, [game]);

    it('연체 대여를 소유자 보관으로 바꾸면 회원 연결이 끊기고 점유는 유지된다', async () => {
        const id = await openRent();
        const res = await rpc('SELECT admin_owner_reclaim(1, $1)', [id]);
        expect(res.success).toBe(true);
        const row = (await db.query('SELECT type, user_id, renter_name, returned_at FROM rentals WHERE rental_id=$1', [id])).rows[0];
        expect(row).toMatchObject({ type: 'OWNER', user_id: null, renter_name: '김소유', returned_at: null });
        expect(await scalar('SELECT count_active_occupancy(1)')).toBe(1);
        expect(await scalar('SELECT available_count FROM games WHERE id=1')).toBe(0);
        expect(await scalar("SELECT details->>'prev_user_id' FROM logs WHERE action_type='OWNER_RECLAIM'")).toBe(memberId);
    });

    it('소유자 없는 게임·남은 재고 없는 게임은 거절한다', async () => {
        expect((await rpc('SELECT admin_owner_reclaim(2, NULL)')).success).toBe(false);
        await openRent(1);
        expect((await rpc('SELECT admin_owner_reclaim(1, NULL)')).success).toBe(false); // 재고 없음 → 대여 건을 골라야 함
    });

    it('관리자가 아니면 거절한다', async () => {
        await db.exec(`SET request.jwt.claim.sub = '${memberId}'`);
        expect((await rpc('SELECT admin_owner_reclaim(3, NULL)')).success).toBe(false);
        expect(await scalar('SELECT count(*)::int FROM rentals')).toBe(0);
    });

    it('남은 재고에서 잡고 돌아옴으로 닫는다', async () => {
        expect((await rpc('SELECT admin_owner_reclaim(3, NULL)')).success).toBe(true);
        expect(await scalar('SELECT available_count FROM games WHERE id=3')).toBe(1);
        expect((await rpc('SELECT admin_owner_return(3, NULL)')).success).toBe(true);
        expect(await scalar('SELECT available_count FROM games WHERE id=3')).toBe(2);
        expect(await scalar("SELECT count(*)::int FROM logs WHERE action_type='OWNER_RETURN'")).toBe(1);
    });

    it('마지막 1개가 떠나면 retired_at·quantity 0, 되살리면 다시 열린다', async () => {
        const id = await openRent();
        await rpc('SELECT admin_owner_reclaim(1, $1)', [id]);
        const res = await rpc("SELECT admin_retire_game(1, $1, '졸업')", [id]);
        expect(res).toMatchObject({ success: true, retired: true, remaining_quantity: 0 });
        const g = (await db.query('SELECT quantity, retired_at FROM games WHERE id=1')).rows[0];
        expect(g.quantity).toBe(0);
        expect(g.retired_at).not.toBeNull();
        expect(await scalar('SELECT count(*)::int FROM rentals WHERE returned_at IS NULL')).toBe(0);
        expect((await rpc('SELECT admin_retire_game(1, NULL, NULL)')).success).toBe(false); // 이미 떠남

        const back = await rpc("SELECT admin_restore_game(1, '  ', 1)");
        expect(back.success).toBe(true);
        const r = (await db.query('SELECT quantity, retired_at, owner, available_count FROM games WHERE id=1')).rows[0];
        expect(r).toMatchObject({ quantity: 1, retired_at: null, owner: null, available_count: 1 });
    });

    it('두 개 중 하나가 떠나면 재고만 줄고 목록에는 남는다', async () => {
        const res = await rpc('SELECT admin_retire_game(3, NULL, NULL)');
        expect(res).toMatchObject({ success: true, retired: false, remaining_quantity: 1 });
        expect(await scalar('SELECT retired_at IS NULL FROM games WHERE id=3')).toBe(true);
    });

    it('다른 대여가 걸려 있으면 떠난 게임으로 못 바꾼다', async () => {
        await db.exec("UPDATE games SET quantity = 1 WHERE id = 3");
        await rpc('SELECT admin_owner_reclaim(3, NULL)');
        const holdId = await scalar("SELECT rental_id FROM rentals WHERE type='OWNER'");
        await db.exec("UPDATE games SET quantity = 2 WHERE id = 3");
        await openRent(3);
        // 2개 중 하나 OWNER·하나 RENT — OWNER 를 떠나보내면 남는 1개에 RENT 1 → 가능
        expect((await rpc('SELECT admin_retire_game(3, $1, NULL)', [holdId])).success).toBe(true);
        // 남은 1개는 RENT 중 — 재고에서 더 뺄 수 없다
        expect((await rpc('SELECT admin_retire_game(3, NULL, NULL)')).success).toBe(false);
    });

    it('떠난 게임에 재고를 추가하면 되살아난다', async () => {
        await db.exec("UPDATE games SET quantity = 0, retired_at = now() WHERE id = 2");
        await rpc('SELECT add_game_copy(2)');
        expect(await scalar('SELECT retired_at IS NULL FROM games WHERE id=2')).toBe(true);
    });
});

describe('calculateGameStatus — 소유자 보관·떠난 게임', () => {
    const owner = { rental_id: 'o1', type: 'OWNER', renter_name: '김소유', returned_at: null,
        borrowed_at: '2026-09-27T11:00:00Z', due_date: '2026-09-27T11:00:00Z' };

    it('소유자 보관만으로 재고 0이면 「소유자 보관 중」, 기한·대여자·연체 계산에서 빠진다', () => {
        const s = calculateGameStatus({ id: 1, quantity: 1, is_rentable: true }, [owner]);
        expect(s.status).toBe('소유자 보관 중');
        expect(s.adminStatus).toBe('소유자 보관 중');
        expect(s.dueDate).toBeNull();
        expect(s.renter).toBe('');
        expect(s.rentals).toEqual([]);
        expect(s.ownerHolds).toHaveLength(1);
        expect(s.available_count).toBe(0);
    });

    it('두 개 중 하나만 보관이면 대여가능, 일부대여중으로 치지 않는다', () => {
        const s = calculateGameStatus({ id: 1, quantity: 2, is_rentable: true }, [owner]);
        expect(s.status).toBe('대여가능');
        expect(s.adminStatus).toBe('대여가능');
        expect(s.available_count).toBe(1);
    });

    it('떠난 게임은 「동아리에 없음」·관리자 「떠난 게임」', () => {
        const s = calculateGameStatus({ id: 1, quantity: 0, is_rentable: true, retired_at: '2026-11-29T00:00:00Z' }, []);
        expect(s.status).toBe('동아리에 없음');
        expect(s.adminStatus).toBe('떠난 게임');
    });
});
