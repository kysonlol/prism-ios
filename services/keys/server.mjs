import { createHash, randomBytes } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { createServer } from 'node:https';
import { DatabaseSync } from 'node:sqlite';

function required(name) {
    const value = process.env[name];
    if (!value) throw new Error(`Missing ${name}`);
    return value;
}

const origin = new URL(required('PUBLIC_ORIGIN'));
if (origin.protocol !== 'https:' || origin.href !== origin.origin + '/') {
    throw new Error('PUBLIC_ORIGIN must be an HTTPS origin');
}
const callback = new URL('/v1/login/discord', origin);
const worker = 'https://getprism.getprism.workers.dev';
const clientId = required('DISCORD_CLIENT_ID');
const clientSecret = required('DISCORD_CLIENT_SECRET');
const workerToken = required('KEY_API_TOKEN');
const db = new DatabaseSync(required('SESSION_DB_PATH'));
db.exec(`
    PRAGMA journal_mode = WAL;
    CREATE TABLE IF NOT EXISTS profiles (
        user_id TEXT PRIMARY KEY, username TEXT NOT NULL, avatar_url TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS login (
        state TEXT PRIMARY KEY, challenge TEXT NOT NULL, expires INTEGER NOT NULL, user_id TEXT
    );
    CREATE TABLE IF NOT EXISTS sessions (
        digest TEXT PRIMARY KEY, user_id TEXT NOT NULL, expires INTEGER NOT NULL
    );
`);

const randomToken = () => randomBytes(32).toString('base64url');
const digest = value => createHash('sha256').update(value).digest('base64url');
const isToken = value => typeof value === 'string' && /^[A-Za-z0-9_-]{43}$/.test(value);
const now = () => Math.floor(Date.now() / 1000);

function respond(res, status, body) {
    res.writeHead(status, {
        'Content-Type': 'application/json',
        'Cache-Control': 'no-store',
        'X-Content-Type-Options': 'nosniff',
    });
    res.end(JSON.stringify(body));
}

async function readJson(req) {
    if (req.headers['content-type']?.split(';')[0] !== 'application/json') return null;
    const chunks = [];
    let size = 0;
    for await (const chunk of req.iterator({ destroyOnReturn: false })) {
        size += chunk.length;
        if (size > 4096) {
            req.resume();
            return null;
        }
        chunks.push(chunk);
    }
    try {
        return JSON.parse(Buffer.concat(chunks).toString('utf8'));
    } catch {
        return null;
    }
}

function request(url, options) {
    return fetch(url, { ...options, redirect: 'error', signal: AbortSignal.timeout(7000) });
}

async function discordAccount(code) {
    const token = await request('https://discord.com/api/v10/oauth2/token', {
        method: 'POST',
        body: new URLSearchParams({
            client_id: clientId,
            client_secret: clientSecret,
            grant_type: 'authorization_code',
            redirect_uri: callback.href,
            code,
        }),
    });
    if (!token.ok) return null;
    const { access_token: accessToken } = await token.json();
    if (typeof accessToken !== 'string' || !accessToken) return null;
    const profile = await request('https://discord.com/api/v10/users/@me', {
        headers: { Authorization: `Bearer ${accessToken}` },
    });
    if (!profile.ok) return null;
    const { id, username, avatar, discriminator } = await profile.json();
    if (typeof id !== 'string' || !/^\d{17,20}$/.test(id) ||
        typeof username !== 'string' || !username.length) return null;
    const defaultIndex = /^\d{4}$/.test(discriminator ?? '') && discriminator !== '0'
        ? Number(discriminator) % 5 : Number((BigInt(id) >> 22n) % 6n);
    const avatarUrl = typeof avatar === 'string' && /^(a_)?[a-f0-9]{32}$/.test(avatar)
        ? `https://cdn.discordapp.com/avatars/${id}/${avatar}.png?size=128`
        : `https://cdn.discordapp.com/embed/avatars/${defaultIndex}.png`;
    const userId = `discord:${id}`;
    db.prepare('INSERT INTO profiles VALUES (?, ?, ?) ON CONFLICT(user_id) DO UPDATE SET username = excluded.username, avatar_url = excluded.avatar_url')
        .run(userId, username, avatarUrl);
    return userId;
}

const routes = new Map([
    ['/v1/keys/redeem', 'redeem'],
    ['/v1/keys/verify', 'verify'],
]);

async function handle(req, res) {
    const url = new URL(req.url, origin);
    if (url.origin !== origin.origin) return respond(res, 400, { error: 'invalid_origin' });

    if (req.method === 'POST' && url.pathname === '/v1/login/start') {
        const { challenge } = await readJson(req) ?? {};
        if (!isToken(challenge)) return respond(res, 400, { error: 'invalid_challenge' });
        db.prepare('DELETE FROM login WHERE expires <= ?').run(now());
        db.prepare('DELETE FROM sessions WHERE expires <= ?').run(now());
        const state = randomToken();
        db.prepare('INSERT INTO login (state, challenge, expires) VALUES (?, ?, ?)').run(state, challenge, now() + 300);
        const authorization = new URL('https://discord.com/oauth2/authorize');
        authorization.search = new URLSearchParams({
            client_id: clientId,
            response_type: 'code',
            scope: 'identify',
            state,
            redirect_uri: callback.href,
        });
        return respond(res, 200, { url: authorization.href, state });
    }

    if (req.method === 'GET' && url.pathname === callback.pathname) {
        const state = url.searchParams.get('state');
        const code = url.searchParams.get('code');
        if (!isToken(state) || !code || url.searchParams.get('iss') !== 'https://discord.com') {
            return respond(res, 400, { error: 'invalid_login' });
        }
        const flow = db.prepare('SELECT state FROM login WHERE state = ? AND expires > ? AND user_id IS NULL').get(state, now());
        if (!flow) return respond(res, 400, { error: 'invalid_login' });
        const userId = await discordAccount(code);
        if (!userId) return respond(res, 401, { error: 'login_failed' });
        const update = db.prepare('UPDATE login SET user_id = ? WHERE state = ? AND expires > ? AND user_id IS NULL');
        if (!update.run(userId, state, now()).changes) return respond(res, 400, { error: 'invalid_login' });
        res.writeHead(303, {
            Location: `prism-key-login://complete?state=${state}`,
            'Cache-Control': 'no-store',
            'Referrer-Policy': 'no-referrer',
        });
        return res.end();
    }

    if (req.method === 'POST' && url.pathname === '/v1/login/exchange') {
        const { state, verifier } = await readJson(req) ?? {};
        if (!isToken(state) || !isToken(verifier)) return respond(res, 400, { error: 'invalid_login' });
        const flow = db.prepare('DELETE FROM login WHERE state = ? AND challenge = ? AND expires > ? AND user_id IS NOT NULL RETURNING user_id');
        const account = flow.get(state, digest(verifier), now());
        if (!account) return respond(res, 401, { error: 'invalid_login' });
        const token = randomToken();
        db.prepare('INSERT INTO sessions VALUES (?, ?, ?)').run(digest(token), account.user_id, now() + 86400);
        const user = db.prepare('SELECT username, avatar_url AS avatarUrl FROM profiles WHERE user_id = ?').get(account.user_id);
        return respond(res, 200, { token, user });
    }

    const action = routes.get(url.pathname);
    if (req.method !== 'POST' || (!action && url.pathname !== '/v1/account')) return respond(res, 404, { error: 'not_found' });
    const bearer = req.headers.authorization?.split(' ');
    if (bearer?.length !== 2 || bearer[0] !== 'Bearer' || !isToken(bearer[1])) {
        return respond(res, 401, { error: 'session_required' });
    }
    const session = db.prepare('SELECT user_id FROM sessions WHERE digest = ? AND expires > ?').get(digest(bearer[1]), now());
    if (!session) return respond(res, 401, { error: 'session_required' });
    if (url.pathname === '/v1/account') {
        const user = db.prepare('SELECT username, avatar_url AS avatarUrl FROM profiles WHERE user_id = ?').get(session.user_id);
        if (!user) return respond(res, 401, { error: 'sign_in_again' });
        return respond(res, 200, { user });
    }
    const { key } = await readJson(req) ?? {};
    if (typeof key !== 'string' || !key.length || key.length > 512 || key !== key.trim()) {
        return respond(res, 400, { error: 'invalid_key' });
    }
    const result = await request(`${worker}/api/keys/${action}`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${workerToken}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ key, userId: session.user_id }),
    });
    if (result.status === 409 || result.status === 429) {
        return respond(res, result.status, { authorized: false });
    }
    if (result.status !== 200) return respond(res, 502, { authorized: false });
    const grant = await result.json();
    if (grant?.authorized !== true || typeof grant.expiresAt !== 'string' ||
        !(Date.parse(grant.expiresAt) > Date.now())) {
        return respond(res, 200, { authorized: false });
    }
    return respond(res, 200, { authorized: true, expiresAt: grant.expiresAt });
}

const server = createServer({
    key: readFileSync(required('TLS_KEY_PATH')),
    cert: readFileSync(required('TLS_CERT_PATH')),
    minVersion: 'TLSv1.2',
}, (req, res) => {
    handle(req, res).catch(() => {
        if (!res.headersSent && !res.destroyed) respond(res, 502, { error: 'service_unavailable' });
    });
});
server.requestTimeout = 15000;
server.listen(Number(process.env.PORT ?? 8443));
