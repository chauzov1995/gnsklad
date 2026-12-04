'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');
const { randomUUID } = require('node:crypto');
const { handler, sessionStore } = require('./service.cjs');
const { dispatch } = require('./business.cjs');
const { mediaRoute } = require('./media.cjs');
const { directFactoryPeer } = require('./index.cjs');

test('a directly routed factory terminal needs no registered Wi-Fi range', () => {
  const serverAddresses = new Set(['172.16.4.104', '127.0.0.1']);
  for (const ip of ['172.16.2.50', '10.82.3.5', '192.168.22.13'])
    assert.equal(directFactoryPeer(ip, serverAddresses), true);
  for (const ip of ['172.16.4.104', '127.0.0.1', '203.0.113.8'])
    assert.equal(directFactoryPeer(ip, serverAddresses), false);
});
async function listen(t, fn) {
  const srv = http.createServer(fn);
  await new Promise((resolve) => srv.listen(0, '127.0.0.1', resolve));
  t.after(
    () =>
      new Promise((resolve) => {
        srv.close(resolve);
        srv.closeAllConnections();
      }),
  );
  return 'http://127.0.0.1:' + srv.address().port;
}
test('only direct trusted LAN can issue a session; same actor outside; revoke, replace and expire', async (t) => {
  let now = 1000,
    peer = true,
    actor;
  const sessions = sessionStore(':memory:', 1000, () => now);
  t.after(() => sessions.close());
  const directory = {
    login: async (login) => ({ ID: 42, NIK: login, FIO: 'Fixture' }),
    transact: async (a, work) => {
      actor = a;
      return work(async () => [{ MOPER_ID: 10 }]);
    },
  };
  const shared = { directory, sessions, trustedPeer: () => peer };
  const lan = await listen(t, handler({ ...shared, lan: true }));
  const wan = await listen(t, handler({ ...shared, lan: false }));
  const device = randomUUID(),
    params = { login: 'employee', device };
  const post = (root, extra = {}, body = params) =>
    fetch(root + '/v2/session', {
      method: 'POST',
      headers: { 'content-type': 'application/json', ...extra },
      body: JSON.stringify(body),
    });
  const use = (root, path, token, method = 'GET') =>
    fetch(root + path, {
      method,
      headers: token ? { authorization: 'Bearer ' + token } : {},
    });
  assert.equal(
    (await post(wan, { 'x-forwarded-for': '172.16.2.3' })).status,
    403,
  );
  assert.equal(
    (await post(lan, { 'x-forwarded-for': '172.16.2.3' })).status,
    403,
  );
  peer = false;
  assert.equal((await post(lan)).status, 403);
  peer = true;
  assert.equal((await use(wan, '/v2/operations')).status, 401);
  const a = await (await post(lan)).json();
  assert.equal((await use(wan, '/v2/operations', a.token)).status, 200);
  assert.deepEqual([actor.id, actor.device], [42, device]);
  assert.equal((await use(wan, '/sql', a.token)).status, 404);
  assert.equal(
    (await use(wan, '/v1/defects/archive/125109/4', a.token, 'PUT')).status,
    404,
  );
  const resume = (origin, id) =>
    post(origin, {}, { ...params, expectedUserId: id });
  assert.equal((await resume(wan, 42)).status, 403);
  assert.equal((await resume(lan, '42')).status, 400);
  assert.equal((await resume(lan, 43)).status, 409);
  assert.equal((await use(wan, '/v2/operations', a.token)).status, 200);
  const resumed = await resume(lan, 42);
  assert.equal(resumed.status, 201);
  const b = await resumed.json();
  assert.equal((await use(wan, '/v2/operations', a.token)).status, 401);
  assert.equal((await use(wan, '/v2/session', b.token, 'DELETE')).status, 200);
  assert.equal((await use(lan, '/v2/operations', b.token)).status, 401);
  const c = await (await post(lan)).json();
  now += 1001;
  assert.equal((await use(wan, '/v2/operations', c.token)).status, 401);
});
test('date bounds, employee workplace and parameters are selected on the server', async () => {
  let sql,
    params,
    calls = 0;
  const tx = async (actor, fn) =>
    fn(async (s, p) => {
      calls++;
      sql = s;
      params = p;
      return [];
    });
  const batches = (query) =>
    dispatch({ id: 42 }, 'GET', '/v2/batches', query, null, tx);
  await batches({ order: '126779' });
  assert.equal((sql.match(/\?/g) || []).length, params.length);
  assert.deepEqual(params, [2, '%126779%', 42, 42]);
  await batches({ from: '2026-11-30', to: '2026-12-07' });
  assert.deepEqual(params, [2, '2026-11-30', '2026-12-07', 42, 42]);
  for (const q of [
    {},
    { from: '2026-12-01' },
    { order: '%' },
    { order: '123', sql: 'ignored' },
    { from: '2026-02-31', to: '2026-03-10' },
  ]) {
    await assert.rejects(batches(q));
  }
  assert.equal(calls, 2);
  assert.deepEqual(
    await dispatch(
      { id: 42 },
      'POST',
      '/v2/batches/10/operations/20/completion',
      {},
      { step: 70 },
      tx,
    ),
    { completed: false },
  );
  assert.match(sql, /MUSERWORK/);
  assert.match(sql, /WITH LOCK/);
  assert.deepEqual(params, [10, 20, 70, 42]);
});
test('archive data and common names cannot select an admin route or import option', () => {
  const accept = (verb, path) =>
    mediaRoute(verb, new URL(path, 'http://fixture'));
  for (const [verb, path] of [
    ['GET', '/v1/defects/files/-17'],
    ['GET', '/v1/suppliers/0/documents'],
    ['GET', '/v1/suppliers/44/documents/01.12.2026_6856.pdf'],
    [
      'PUT',
      '/v1/defects/orders/111111/' +
        'a'.repeat(32) +
        '?detail=AB%2FC&capturedAt=1700000000000',
    ],
  ])
    accept(verb, path);
  for (const [verb, path] of [
    ['PUT', '/v1/defects/orders/111111/' + 'a'.repeat(32) + '?historic=55'],
    ['POST', '/gn-spispost-add'],
    ['DELETE', '/v1/suppliers/42/documents/01.12.2026_6856.pdf'],
    ['GET', '/v1/device-events'],
    ['GET', '/v1/defects?order=1&order=2'],
  ]) {
    assert.throws(() => accept(verb, path));
  }
});
test('defect command commits one receipt and rolls back a partially failed submission', async () => {
  let receipt,
    logs = 0,
    fail = true;
  const tx = async (actor, work) => {
    let draft = receipt && { ...receipt },
      newLogs = 0;
    const result = await work(async (sql, p) => {
      if (sql.startsWith('SELECT ACTOR_ID')) return draft ? [draft] : [];
      if (sql.startsWith('SELECT ID FROM MAGAZINEWOTDELKAZAM'))
        return [{ ID: 11 }];
      if (sql.startsWith('INSERT INTO MStekloBrak'))
        draft = {
          ACTOR_ID: p[1],
          DIGEST: p[2],
          DEFECT_ID: p[7],
          MICQLOG_ID: p[8],
        };
      else if (sql.includes('MKonstr')) return [{ KOLVO_S: 2 }];
      else if (sql.includes(' AS STAMP FROM MAGAZINE'))
        return [{ ID: 1, STAMP: '02.12' }];
      else if (sql.startsWith('INSERT INTO MAGAZINEZAM')) return { ID: 10 };
      else if (sql.startsWith('INSERT INTO MAGAZINEW')) return { ID: 11 };
      else if (sql.startsWith('INSERT INTO MICQLOG')) {
        if (fail) throw Error('fixture');
        newLogs++;
        return { ID: 12 };
      }
      return [];
    });
    receipt = draft;
    logs += newLogs;
    return result;
  };
  const body = {
    requestId: 'a'.repeat(32),
    order: '111111',
    article: 'glass',
    quantity: 1,
    comment: 'fixture',
  };
  const save = (actor = 2, b = body) =>
    dispatch({ id: actor }, 'POST', '/v2/defects', {}, b, tx);
  await assert.rejects(save());
  assert.equal(receipt, undefined);
  fail = false;
  assert.deepEqual(await save(), { id: 11 });
  assert.deepEqual(await save(), { id: 11 });
  await assert.rejects(save(3));
  await assert.rejects(save(2, { ...body, quantity: 2 }));
  assert.equal(logs, 1);
});
