'use strict';
const { DatabaseSync } = require('node:sqlite');
const { randomBytes, createHash } = require('node:crypto');
const { check, ApiError, dispatch } = require('./business.cjs');
const { mediaRoute } = require('./media.cjs');
const hash = (value) => createHash('sha256').update(value).digest('hex');
const deviceId =
  /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;
function sessionStore(file, lifetimeMs, now = Date.now) {
  const db = new DatabaseSync(file);
  db.exec(
    'CREATE TABLE IF NOT EXISTS sessions (digest TEXT PRIMARY KEY, device TEXT NOT NULL UNIQUE, id INTEGER NOT NULL, login TEXT NOT NULL, expires INTEGER NOT NULL)',
  );
  // Both LAN and tunnel listeners share this store. Reserve the request before
  // calling Firebird so even a restart during commit cannot cause a second INSERT.
  db.exec('CREATE TABLE IF NOT EXISTS internal_defect_requests (request TEXT PRIMARY KEY, digest TEXT NOT NULL, defect_id INTEGER)');
  return {
    async internalDefect(actor, body, save) {
      const request = body?.requestId;
      check(typeof request === 'string' && /^[a-f0-9]{32}$/.test(request));
      const digest = hash(JSON.stringify([actor.id, Object.entries(body).sort(([a],[b]) => a.localeCompare(b))]));
      const reserved = db.prepare(
        'INSERT OR IGNORE INTO internal_defect_requests(request, digest) VALUES (?,?)',
      ).run(request, digest);
      if (!reserved.changes) {
        const old = db.prepare('SELECT digest, defect_id FROM internal_defect_requests WHERE request=?').get(request);
        check(old.digest === digest, 409, 'request_conflict');
        check(old.defect_id, 409, 'request_unconfirmed');
        return { id: old.defect_id };
      }
      let result;
      try {
        result = await save();
      } catch (error) {
        // A timeout or interrupted commit is ambiguous. Never retry it blindly.
        if (error instanceof ApiError && (error.status < 500 || error.message === 'busy' ||
            error.message === 'internal_not_saved')) {
          db.prepare('DELETE FROM internal_defect_requests WHERE request=?').run(request);
        }
        throw error;
      }
      db.prepare('UPDATE internal_defect_requests SET defect_id=? WHERE request=?').run(result.id, request);
      return result;
    },
    issue(user, device) {
      const token = randomBytes(32).toString('base64url'),
        expires = now() + lifetimeMs;
      db.prepare('DELETE FROM sessions WHERE expires<=?').run(now());
      db.prepare(
        'INSERT INTO sessions VALUES (?,?,?,?,?) ON CONFLICT(device) DO UPDATE SET digest=excluded.digest,id=excluded.id,login=excluded.login,expires=excluded.expires',
      ).run(hash(token), device, user.ID, user.NIK, expires);
      return { token, expires, user };
    },
    actor(header) {
      check(
        typeof header === 'string' && /^Bearer [\w-]{43}$/.test(header),
        401,
        'session_required',
      );
      const actor = db
        .prepare('SELECT * FROM sessions WHERE digest=? AND expires>?')
        .get(hash(header.slice(7)), now());
      check(actor, 401, 'session_expired');
      return actor;
    },
    revoke(actor) {
      db.prepare('DELETE FROM sessions WHERE digest=?').run(actor.digest);
    },
    close() {
      db.close();
    },
  };
}
async function readJson(req) {
  check(
    req.headers['content-type']?.split(';')[0] === 'application/json' &&
      !req.headers['content-encoding'],
    415,
    'expected_json',
  );
  let length = 0;
  const chunks = [];
  for await (const chunk of req) {
    length += chunk.length;
    check(length <= 8192, 413, 'body_too_large');
    chunks.push(chunk);
  }
  try {
    const value = JSON.parse(Buffer.concat(chunks).toString('utf8'));
    check(value && Object.getPrototypeOf(value) === Object.prototype);
    return value;
  } catch {
    throw new ApiError(400, 'invalid_json');
  }
}
function json(res, status, data) {
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'cache-control': 'no-store',
  });
  res.end(JSON.stringify(data));
}
function handler({ lan, trustedPeer, directory, sessions, media, execute }) {
  const business =
    execute || ((...args) => dispatch(...args, directory.transact));
  const attempts = new Map();
  let active = 0;
  return async (req, res) => {
    active++;
    try {
      check(active <= 32, 503, 'busy');
      check(
        req.url.length <= 2048 &&
          /^\/[a-zA-Z0-9/_.,-]*(?:\?[^#]*)?$/.test(req.url) &&
          !req.url.split('?')[0].includes('..') &&
          !req.url.includes('//'),
      );
      const url = new URL(req.url, 'http://local');
      if (req.method === 'GET' && url.pathname === '/v2/health')
        return json(res, 200, { service: 'gn-factory-api', version: 2 });
      if (req.method === 'POST' && url.pathname === '/v2/session') {
        check(
          lan &&
            trustedPeer(req.socket.remoteAddress) &&
            !Object.keys(req.headers).some(
              (name) =>
                name === 'forwarded' ||
                name.startsWith('x-forwarded-') ||
                name === 'x-real-ip',
            ),
          403,
          'factory_login_only',
        );
        const ip = req.socket.remoteAddress,
          now = Date.now();
        for (const [k, v] of attempts) if (now >= v.until) attempts.delete(k);
        const attempt = attempts.get(ip) || { until: now + 60000, count: 0 };
        attempts.set(ip, attempt);
        check(++attempt.count <= 20, 429, 'login_rate_limited');
        const data = await readJson(req);
        check(
          Object.keys(data).every(key => ['login','device','expectedUserId'].includes(key)) &&
            (!Object.hasOwn(data,'expectedUserId') || (Number.isSafeInteger(data.expectedUserId) && data.expectedUserId > 0)) &&
            typeof data.login === 'string' &&
            /^[^\s\x00-\x1f]{1,63}$/.test(data.login) &&
            deviceId.test(data.device),
        );
        const employee = await directory.login(data.login);
        check(data.expectedUserId === undefined || employee.ID === data.expectedUserId, 409, 'employee_changed');
        return json(res,201,sessions.issue(employee,data.device));
      }
      const actor = sessions.actor(req.headers.authorization);
      if (req.method === 'DELETE' && url.pathname === '/v2/session') {
        sessions.revoke(actor);
        return json(res, 200, { revoked: true });
      }
      if (url.pathname.startsWith('/v1/')) {
        mediaRoute(req.method, url);
        await directory.verify(actor);
        return await media(req, res, url, actor, readJson);
      }
      const body = req.method === 'POST' ? await readJson(req) : null;
      const run = () => business(
        actor,
        req.method,
        url.pathname,
        Object.fromEntries(url.searchParams),
        body,
      );
      const result = req.method === 'POST' && url.pathname === '/v2/internal-defects'
        ? await sessions.internalDefect(actor, body, run)
        : await run();
      return json(res, 200, result);
    } catch (e) {
      if (!(e instanceof ApiError))
        console.error(
          'Factory API failure',
          req.method,
          e.code || e.gdscode || 'internal',
        );
      if (!res.headersSent && !res.destroyed)
        json(res, e instanceof ApiError ? e.status : 503, {
          error: e instanceof ApiError ? e.message : 'service_unavailable',
        });
      else res.destroy();
    } finally {
      active--;
    }
  };
}
module.exports = { handler, sessionStore };
