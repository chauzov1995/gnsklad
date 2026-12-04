'use strict';
const { check } = require('./business.cjs');
const call = (obj, method, ...args) =>
  new Promise((resolve, reject) =>
    obj[method](...args, (err, value) => (err ? reject(err) : resolve(value))),
  );

function directory(driver, config) {
  const options = {
    host: config.host,
    port: config.port || 3050,
    database: config.database,
    lowercase_keys: false,
    blobAsText: true,
    encoding: 'UTF-8',
  };
  async function connected(credentials, work) {
    const db = await call(driver, 'attach', { ...options, ...credentials });
    try {
      return await work(db);
    } finally {
      await call(db, 'detach');
    }
  }
  async function lookup(login, id) {
    const query =
      'SELECT ID,NIK,USERGROUP,FIO,MUSERGROUPID,USERPASSWORD FROM USERS WHERE ' +
      (id == null
        ? 'UPPER(TRIM(NIK))=UPPER(?)'
        : 'ID=? AND UPPER(TRIM(NIK))=UPPER(?)');
    const rows = await connected(
      { user: config.lookupUser, password: config.lookupPassword },
      (db) => call(db, 'query', query, id == null ? [login] : [id, login]),
    );
    check(
      rows.length === 1 &&
        rows[0].USERPASSWORD &&
        !['SYSDBA', 'RDB$ADMIN', config.lookupUser.toUpperCase()].includes(
          rows[0].NIK.trim().toUpperCase(),
        ),
      403,
      'employee_unavailable',
    );
    return rows[0];
  }
  async function asEmployee(row, work) {
    return connected(
      { user: row.NIK.trim(), password: row.USERPASSWORD, role: 'MANAGER' },
      work,
    );
  }
  return {
    async login(login) {
      const row = await lookup(login);
      await asEmployee(row, (db) =>
        call(db, 'query', 'SELECT CURRENT_USER FROM RDB$DATABASE', []),
      );
      return {
        ID: row.ID,
        NIK: row.NIK.trim(),
        FIO: row.FIO || '',
        USERGROUP: row.USERGROUP || '',
        MUSERGROUPID: row.MUSERGROUPID ?? '',
      };
    },
    async verify(actor) {
      const row = await lookup(actor.login, actor.id);
      await asEmployee(row, (db) =>
        call(db, 'query', 'SELECT CURRENT_USER FROM RDB$DATABASE', []),
      );
    },
    async transact(actor, work) {
      return asEmployee(await lookup(actor.login, actor.id), async (db) => {
        const tx = await call(
          db,
          'transaction',
          driver.ISOLATION_READ_COMMITTED,
        );
        try {
          const result = await work((sql, params) =>
            call(tx, 'query', sql, params),
          );
          await call(tx, 'commit');
          return result;
        } catch (e) {
          try {
            await call(tx, 'rollback');
          } catch {}
          throw e;
        }
      });
    },
  };
}
module.exports = { directory };
