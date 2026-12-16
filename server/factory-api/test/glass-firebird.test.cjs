'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { randomUUID, randomBytes } = require('node:crypto');
const { setTimeout: delay } = require('node:timers/promises');
const { directory } = require('../firebird.cjs');
const http = require('node:http');
const { handler, sessionStore } = require('../service.cjs');

// This test creates its own empty ephemeral DB. No factory config or mounted volumes.
test(
  'commit, replay, cancel and legacy safeguards on Firebird',
  {
    skip: process.env.GN_TEST_FIREBIRD !== '1',
    timeout: 120000,
  },
  async (t) => {
    const driver = require('node-firebird');
    const password = randomBytes(16).toString('hex');
    const operatorPassword = randomBytes(4).toString('hex');
    const env = { ...process.env, ISC_PASSWORD: password };
    const docker = (args, input) =>
      execFileSync('docker', args, {
        env,
        input,
        stdio: ['pipe', 'pipe', 'pipe'],
        encoding: 'utf8',
        timeout: 20000,
      }).trim();
    const id = docker([
      'run',
      '--rm',
      '-d',
      '-p',
      '127.0.0.1::3050',
      '-e',
      'ISC_PASSWORD',
      '-e',
      'FIREBIRD_DATABASE=fixture.fdb',
      'jacobalberty/firebird:v2.5.9-ss',
    ]);
    t.after(() => docker(['stop', '-t', '1', id]));
    const database = '/firebird/data/fixture.fdb';
    const isql = (sql) =>
      docker(
        [
          'exec',
          '-i',
          '-e',
          'ISC_PASSWORD',
          id,
          '/usr/local/firebird/bin/isql',
          '-b',
          '-q',
          '-ch',
          'UTF8',
          '-user',
          'SYSDBA',
          'localhost:' + database,
        ],
        sql + '\n',
      );
    let ready = false;
    for (let n = 0; n < 45 && !ready; n++) {
      try {
        isql('select 1 from rdb$database;');
        ready = true;
      } catch {
        await delay(400);
      }
    }
    assert.ok(ready, 'disposable Firebird ready');
    isql(fs.readFileSync(path.join(__dirname, 'glass-fixture.sql'), 'utf8'));
    isql(
      'SET AUTODDL OFF;\n' +
        fs.readFileSync(
          path.join(__dirname, '../sql/install-defect-receipts.sql'),
          'utf8',
        ) +
        '\nCOMMIT;',
    );
    // Generated test passwords are hexadecimal, valid as SQL string literals.
    isql(`CREATE USER FIXTURE PASSWORD '${operatorPassword}';
    GRANT MANAGER TO FIXTURE;
    INSERT INTO USERS VALUES (42,'FIXTURE','${operatorPassword}','TEST','Fixture',2);
    INSERT INTO USERS VALUES (43,'FIXTURE2','${operatorPassword}','TEST','Fixture 2',2);
    CREATE USER FIXTURE2 PASSWORD '${operatorPassword}';
    GRANT MANAGER TO FIXTURE2;`);
    const endpoint = docker(['port', id, '3050/tcp']);
    assert.match(endpoint, /^127\.0\.0\.1:\d+$/);
    const access = directory(driver, {
      host: '127.0.0.1',
      port: Number(endpoint.split(':')[1]),
      database,
      lookupUser: 'SYSDBA',
      lookupPassword: password,
    });
    const actor = { id: 42, login: 'FIXTURE' };
    const canceller = { id: 43, login: 'FIXTURE2' };
    const sessions = sessionStore(':memory:', 600000);
    const server = http.createServer(
      handler({
        directory: access,
        sessions,
        lan: true,
        trustedPeer: (ip) => ip === '127.0.0.1',
      }),
    );
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    t.after(async () => {
      server.closeAllConnections();
      await new Promise((resolve) => server.close(resolve));
      sessions.close();
    });
    const origin = 'http://127.0.0.1:' + server.address().port;
    const api = async (method, url, body, who = actor) => {
      const res = await fetch(origin + url, {
        method,
        headers: {
          'content-type': 'application/json',
          ...(who.token ? { authorization: 'Bearer ' + who.token } : {}),
        },
        body: JSON.stringify(body),
      });
      const result = await res.json();
      if (!res.ok)
        throw Object.assign(new Error(result.error), { status: res.status });
      return result;
    };
    for (const user of [actor, canceller]) {
      const result = await api(
        'POST',
        '/v2/session',
        { login: user.login, expectedUserId: user.id, device: randomUUID() },
        user,
      );
      assert.equal(result.user.ID, user.id);
      user.token = result.token;
    }
    const read = (sql, params = []) =>
      access.transact(actor, (q) => q(sql, params));
    const submit = (b) => api('POST', '/v2/defects', b);
    const cancel = (i) =>
      api(
        'POST',
        '/v2/defects/' + i + '/cancel',
        { reason: 'Ошибочное оформление' },
        canceller,
      );
    const a = {
      requestId: randomUUID().replaceAll('-', ''),
      order: '111111',
      article: 'SMIRBR_131_239',
      quantity: 1,
      comment: 'Тест',
    };
    const b = { ...a, requestId: randomUUID().replaceAll('-', '') };
    const [first, retry] = await Promise.all([submit(a), submit(a)]);
    assert.deepEqual(retry, first);
    const second = await submit(b);
    assert.notEqual(first.id, second.id);
    await assert.rejects(
      submit({ ...a, comment: 'Другое' }),
      (e) => e.status === 409,
    );
    const rows = await api('GET', '/v2/defects');
    assert.equal(rows.length, 2);
    const [header] = await read(
      'SELECT CAST(DATEINSERT AS VARCHAR(10)) AS DAY_TEXT FROM MAGAZINEZAM WHERE MAGAZINEID=?',
      [111111],
    );
    assert.match(header.DAY_TEXT, /^\d{4}-\d{2}-\d{2}$/);
    for (const r of rows) {
      assert.equal(r.DATEINSERT, header.DAY_TEXT);
      assert.deepEqual(
        [r.LOG_COUNT, r.UNCHECKED_COUNT, r.BRAK_COUNT],
        [1, 1, 1],
      );
    }
    const [other] = await read(
      'SELECT MICQLOG_ID FROM MStekloBrak WHERE DEFECT_ID=?',
      [second.id],
    );
    assert.equal((await cancel(first.id))[0].DELETED_COUNT, 1);
    assert.equal((await cancel(first.id))[0].DELETED_COUNT, 1);
    assert.deepEqual(await submit(a), { cancelled: true });
    assert.deepEqual(
      (await read('SELECT ID FROM MICQLOG')).map((x) => x.ID),
      [other.MICQLOG_ID],
    );
    assert.deepEqual(
      (await read('SELECT ID FROM MAGAZINEWOTDELKAZAM')).map((x) => x.ID),
      [second.id],
    );
    const [audit] = await read(
      'SELECT CANCELLED_BY,CANCEL_REASON,CANCELLED_AT,ACTOR_ID,QUANTITY FROM MStekloBrak WHERE DEFECT_ID=?',
      [first.id],
    );
    assert.equal(audit.CANCELLED_BY, 43);
    assert.ok(audit.CANCELLED_AT);
    assert.equal(audit.CANCEL_REASON, 'Ошибочное оформление');
    assert.equal(audit.ACTOR_ID, 42);
    isql('UPDATE MICQLOG SET CHECKED=1 WHERE ID=' + other.MICQLOG_ID + ';');
    assert.equal((await cancel(second.id))[0].DELETED_COUNT, 0);
    isql('UPDATE MICQLOG SET CHECKED=NULL WHERE ID=' + other.MICQLOG_ID + ';');
    assert.equal((await cancel(second.id))[0].DELETED_COUNT, 1);
    assert.deepEqual(
      (await read('SELECT PRIM FROM MCUSTOM ORDER BY ID')).map((x) => x.PRIM),
      ['Исходный текст', null, ''],
    );
    assert.equal((await read('SELECT COUNT(*) AS N FROM MAGAZINEZAM'))[0].N, 0);
    // A changed note on one row must leave all three details and the journal intact.
    const c = {
      ...a,
      requestId: randomUUID().replaceAll('-', ''),
      comment: 'Отдельная проверка',
    };
    const third = await submit(c);
    isql("UPDATE MCUSTOM SET PRIM='Ручная правка' WHERE ID=3;");
    const before = await read('SELECT ID,PRIM FROM MCUSTOM ORDER BY ID');
    assert.equal((await cancel(third.id))[0].DELETED_COUNT, 0);
    assert.deepEqual(
      await read('SELECT ID,PRIM FROM MCUSTOM ORDER BY ID'),
      before,
    );
    assert.equal((await read('SELECT ID FROM MICQLOG')).length, 1);
    assert.equal(
      (
        await read('SELECT CANCELLED_AT FROM MStekloBrak WHERE DEFECT_ID=?', [
          third.id,
        ])
      )[0].CANCELLED_AT,
      null,
    );
    // Simulate a repair on the fixture, then cancel to leave only legacy rows below.
    isql(
      'UPDATE MCUSTOM SET PRIM=(SELECT PRIM FROM MCUSTOM WHERE ID=2) WHERE ID=3;',
    );
    assert.equal((await cancel(third.id))[0].DELETED_COUNT, 1);
    const oversized = {
      ...a,
      requestId: randomUUID().replaceAll('-', ''),
      comment: 'x'.repeat(510),
    };
    await assert.rejects(submit(oversized));
    assert.equal(
      (
        await read('SELECT COUNT(*) AS N FROM MStekloBrak WHERE REQUEST_ID=?', [
          oversized.requestId,
        ])
      )[0].N,
      0,
    );
    assert.equal(
      (await read('SELECT COUNT(*) AS N FROM MAGAZINEWOTDELKAZAM'))[0].N,
      0,
    );
    // A legacy defect without a receipt still requires one matching, unchecked log.
    isql(
      "INSERT INTO MAGAZINEZAM(ID,MAGAZINEID,PRIM,DATEINSERT) VALUES(88,111111,'Брак стекла',CURRENT_DATE);" +
        "INSERT INTO MAGAZINEWOTDELKAZAM(ID,MAGAZINEID,MAGAZINEZAMID,MCUSTOMID,KOLVO,PRIM) VALUES(88,111111,88,1,1,'Старый');" +
        "INSERT INTO MICQLOG(ID,MAGAZINE_ID,MAGAZINESTATUS_ID,PRIM,USERICQ) VALUES(88,-7,111111,'SMIRBR_131_239',1);" +
        "INSERT INTO MICQLOG(ID,MAGAZINE_ID,MAGAZINESTATUS_ID,PRIM,USERICQ) VALUES(89,-7,111111,'SMIRBR_131_239',1);",
    );
    assert.equal((await cancel(88))[0].DELETED_COUNT, 0);
    isql('DELETE FROM MICQLOG WHERE ID=89;');
    assert.equal((await cancel(88))[0].DELETED_COUNT, 1);

    const route = '/v2/internal-defects';
    const parts = await api('GET', route + '/details?order=111111');
    assert.deepEqual(parts, await api('GET', route + '/details?id=123'));
    assert.deepEqual(parts.map(part => part.ID), [123]);
    const draft = {
      requestId: randomBytes(16).toString('hex'), order: 111111,
      detailId: 123, comment: "  Скол 'слева'\nна кромке  ", repairable: true,
    };
    const create = (b, who) => api('POST', route, b, who);
    await assert.rejects(create({ ...draft, order: 111112 }), { status: 409 });
    // Same order, but PDM is 1, NULL or the detail is missing.
    for (const detailId of [124, 125, 126]) {
      assert.deepEqual(await api('GET', route + '/details?id=' + detailId), []);
      await assert.rejects(create({ ...draft, detailId }), { status: 409 });
    }
    await assert.rejects(create({ ...draft, userId: 7 }), { status: 400 });
    const saved = await create(draft);
    assert.ok(saved.id > 0);
    assert.deepEqual(await create(draft), saved);
    await assert.rejects(create(draft, canceller), { status: 409 });
    await assert.rejects(create({ ...draft, repairable: false }), { status: 409 });
    const secondInternal = await create({ ...draft, requestId: randomBytes(16).toString('hex'),
      repairable: false, comment: 'Я'.repeat(255) }, canceller);
    const internal = await read(
      'SELECT ID,MAGAZINEID,MKONSTR_ID,FINDUSERID,INSERTUSER,PRIM,MERA,USERGROUPID,USERID,MPRETENTYPEID,MOPERID,BLANKN,FLAGOK ' +
      'FROM MAGAZINEZAM WHERE MKONSTR_ID IS NOT NULL AND DATEINSERT=CURRENT_DATE ORDER BY ID');
    const common = { MAGAZINEID: 111111, MKONSTR_ID: 123, USERGROUPID: null, USERID: null,
      MPRETENTYPEID: null, MOPERID: null, BLANKN: null, FLAGOK: null };
    assert.deepEqual(internal, [
      { ...common, ID: saved.id, FINDUSERID: 42, INSERTUSER: 42, PRIM: draft.comment.trim(), MERA: 206 },
      { ...common, ID: secondInternal.id, FINDUSERID: 43, INSERTUSER: 43, PRIM: 'Я'.repeat(255), MERA: 205 },
    ]);
  },
);
