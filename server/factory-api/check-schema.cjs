'use strict';
const fs = require('node:fs');
const { dispatch } = require('./business.cjs');

// Collect the same statements the service actually uses. Supply synthetic
// results solely to visit both header creation and detail registration.
async function statements() {
  const found = new Set([
    'SELECT ID,NIK,USERGROUP,FIO,MUSERGROUPID,USERPASSWORD FROM USERS WHERE ID=? AND UPPER(TRIM(NIK))=UPPER(?)',
  ]);
  const collect = async (actor, work) =>
    work(async (sql) => {
      found.add(sql);
      if (
        sql.startsWith('SELECT ACTOR_ID') ||
        sql.startsWith('SELECT FIRST 1 ID FROM MAGAZINEZAM')
      )
        return [];
      if (sql.startsWith('SELECT ORDER_ID FROM MStekloBrak') && actor.id === 1)
        return [];
      return [
        {
          ID: 1,
          KOLVO_S: 1,
          PRIM: 'fixture',
          DEFECT_COMMENT: 'fixture',
          ORDER_ID: 1,
          ARTICLE: 'fixture',
          QUANTITY: 1,
          MICQLOG_ID: 1,
          MAGAZINEZAMID: 1,
          STAMP: '01.12',
          NOTE_CHANGES:
            '{"fragment":"fixture","rows":[{"id":1,"offset":0,"prefix":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}]}',
        },
      ];
    });
  const commands = [
    ['GET', '/v2/operations', {}],
    [
      'GET',
      '/v2/batches',
      { from: '2026-11-30', to: '2026-12-07', order: '111111' },
    ],
    ['GET', '/v2/batches', { order: '111111' }],
    ['POST', '/v2/batches/1/operations/1/completion', {}, { step: 1 }],
    ['GET', '/v2/containers', {}],
    ['POST', '/v2/assignments', {}, { package: 1, container: 1 }],
    ['GET', '/v2/glass-detail', { order: '111111', article: 'fixture' }],
    ['GET', '/v2/internal-defects/details', { id: '123' }],
    ['GET', '/v2/internal-defects/details', { order: '111111' }],
    ['POST', '/v2/internal-defects', {}, {
      order: 111111, detailId: 123, comment: 'fixture', repairable: false, requestId: 'b'.repeat(32),
    }],
    ['GET', '/v2/defects', {}],
    ['DELETE', '/v2/defects/1', {}],
    [
      'POST',
      '/v2/defects',
      {},
      {
        order: 111111,
        article: 'fixture',
        quantity: 1,
        comment: 'fixture',
        requestId: 'a'.repeat(32),
      },
    ],
  ];
  for (const [method, path, query, body] of commands)
    await dispatch({ id: 1 }, method, path, query, body, collect);
  await dispatch(
    { id: 2 },
    'POST',
    '/v2/defects/1/cancel',
    {},
    { reason: 'fixture' },
    collect,
  );
  return found;
}
async function inspect(config, beforeMigration) {
  const driver = require('node-firebird');
  const dbConfig = config.firebird;
  if (
    !['host', 'database', 'lookupUser', 'lookupPassword'].every(
      (k) => typeof dbConfig[k] === 'string' && dbConfig[k].length,
    )
  )
    throw Error('config');
  const call = (obj, name, ...args) =>
    new Promise((ok, fail) =>
      obj[name](...args, (err, row) => (err ? fail(err) : ok(row))),
    );
  const list = await statements();
  const db = await call(driver, 'attach', {
    host: dbConfig.host,
    port: dbConfig.port || 3050,
    database: dbConfig.database,
    user: dbConfig.lookupUser,
    password: dbConfig.lookupPassword,
    role: dbConfig.checkRole || null,
  });
  let prepared = 0,
    deferred = 0;
  try {
    const tx = await call(
      db,
      'transaction',
      driver.ISOLATION_READ_COMMITTED_READ_ONLY,
    );
    try {
      for (const sql of list) {
        if (beforeMigration && /\bMStekloBrak\b/i.test(sql)) {
          deferred++;
          continue;
        }
        try {
          const statement = await call(tx, 'newStatement', sql);
          // The v2.5 protocol can defer the statement-release response until the
          // next operation. The driver's own execute() uses this same sequence.
          statement.release();
        } catch (e) {
          console.error(
            'Prepare failed at statement',
            prepared + 1,
            sql.split(/\s/)[0],
            e.gdscode || 'schema_or_permissions',
          );
          throw e;
        }
        prepared++;
      }
    } finally {
      await call(tx, 'rollback');
    }
  } finally {
    await call(db, 'detach');
  }
  console.log(
    'Prepared:',
    prepared,
    'Deferred receipt statements:',
    deferred,
    'Application statements executed: 0',
  );
}
if (require.main === module) {
  const timer = setTimeout(() => {
    console.error('Firebird schema check timed out.');
    process.exit(2);
  }, 90000);
  Promise.resolve()
    .then(() =>
      inspect(
        JSON.parse(
          fs.readFileSync(process.argv[2], 'utf8').replace(/^\uFEFF/, ''),
        ),
        process.argv.includes('--before-ddl'),
      ),
    )
    .catch((e) => {
      console.error(
        'Schema check failed:',
        e.gdscode || e.code || 'configuration_or_database',
      );
      process.exitCode = 1;
    })
    .finally(() => clearTimeout(timer));
}
module.exports = { statements };
