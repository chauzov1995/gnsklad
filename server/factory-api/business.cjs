'use strict';
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { appendNotes, cancelNotes } = require('./defect-notes.cjs');
// MAGAZINEZAM.PRIM is VARCHAR(255) WIN1251. Never silently replace characters.
const primAlphabet = new Set(
  new TextDecoder('windows-1251').decode(Uint8Array.from({ length: 256 }, (_, i) => i)),
);
primAlphabet.delete('\uFFFD');
const sql = Object.fromEntries(
  [
    'operations',
    'batches',
    'glass-detail',
    'defect-history',
    'defect-delete',
  ].map((name) => [
    name,
    fs.readFileSync(path.join(__dirname, 'sql', name + '.sql'), 'utf8'),
  ]),
);

class ApiError extends Error {
  constructor(status, code) {
    super(code);
    this.status = status;
  }
}
function check(condition, status = 400, code = 'invalid_request') {
  if (!condition) throw new ApiError(status, code);
}
function positive(value) {
  check(/^[1-9]\d{0,9}$/.test(String(value)) && Number(value) <= 2147483647);
  return Number(value);
}
function orderNumber(value) {
  check(/^\d{5,6}$/.test(String(value)));
  return positive(Number(value));
}
function string(value, max) {
  check(
    typeof value === 'string' &&
      value.trim().length > 0 &&
      value.length <= max &&
      !/[\x00-\x1f]/.test(value),
  );
  return value.trim();
}
function date(value) {
  check(/^\d{4}-\d{2}-\d{2}$/.test(value));
  const parsed = new Date(value + 'T00:00:00Z');
  check(
    Number.isFinite(+parsed) && parsed.toISOString().slice(0, 10) === value,
  );
  return +parsed;
}
function fields(obj, keys) {
  check(
    obj &&
      Object.getPrototypeOf(obj) === Object.prototype &&
      Object.keys(obj).every((k) => keys.includes(k)),
  );
}
const one = (value) => (Array.isArray(value) ? value[0] : value);

async function cancelDefect(q, id, actor, reason) {
  const [receipt] = await q(
    'SELECT ORDER_ID FROM MStekloBrak WHERE DEFECT_ID=?',
    [id],
  );
  if (!receipt) return q(sql['defect-delete'], [id]);
  await q('SELECT ID FROM MAGAZINE WHERE ID=? WITH LOCK', [receipt.ORDER_ID]);
  const [r] = await q(
    'SELECT ORDER_ID, ARTICLE, QUANTITY, DEFECT_COMMENT, MICQLOG_ID, NOTE_CHANGES, CANCELLED_AT FROM MStekloBrak WHERE DEFECT_ID=? WITH LOCK',
    [id],
  );
  if (r.CANCELLED_AT) return [{ DELETED_COUNT: 1 }];
  const [child] = await q(
    'SELECT MAGAZINEZAMID, PRIM FROM MAGAZINEWOTDELKAZAM WHERE ID=? AND MAGAZINEID=? AND KOLVO=? WITH LOCK',
    [id, r.ORDER_ID, r.QUANTITY],
  );
  const [log] = await q(
    'SELECT ID FROM MICQLOG WHERE ID=? AND CHECKED IS NULL AND MAGAZINE_ID=-7 AND MAGAZINESTATUS_ID=? AND PRIM=? AND USERICQ=? WITH LOCK',
    [r.MICQLOG_ID, r.ORDER_ID, r.ARTICLE, r.QUANTITY],
  );
  if (!child || child.PRIM !== r.DEFECT_COMMENT || !log)
    return [{ DELETED_COUNT: 0 }];
  const [header] = await q(
    "SELECT ID FROM MAGAZINEZAM WHERE ID=? AND MAGAZINEID=? AND PRIM='Брак стекла' WITH LOCK",
    [child.MAGAZINEZAMID, r.ORDER_ID],
  );
  if (!header || !(await cancelNotes(q, id, r))) return [{ DELETED_COUNT: 0 }];
  await q('DELETE FROM MAGAZINEWOTDELKAZAM WHERE ID=?', [id]);
  await q('DELETE FROM MICQLOG WHERE ID=? AND CHECKED IS NULL', [r.MICQLOG_ID]);
  await q(
    'DELETE FROM MAGAZINEZAM WHERE ID=? AND NOT EXISTS (SELECT 1 FROM MAGAZINEWOTDELKAZAM WHERE MAGAZINEZAMID=?)',
    [header.ID, header.ID],
  );
  await q(
    'UPDATE MStekloBrak SET CANCELLED_AT=CURRENT_TIMESTAMP, CANCELLED_BY=?, CANCEL_REASON=? WHERE DEFECT_ID=?',
    [actor.id, reason, id],
  );
  return [{ DELETED_COUNT: 1 }];
}

async function dispatch(actor, method, pathname, query, body, transact) {
  const match = (verb, pattern) => method === verb && pathname.match(pattern);
  let m;
  if (match('GET', /^\/v2\/operations$/)) {
    return transact(actor, (q) => q(sql.operations, [actor.id]));
  }
  if (match('GET', /^\/v2\/batches$/)) {
    fields(query, ['from', 'to', 'order']);
    const { from, to, order } = query;
    check(order === undefined || /^\d{1,10}$/.test(order));
    check((!from && !to && order) || date(to) - date(from) === 7 * 86400000);
    const statement = sql.batches
      .replace('/*WEEK*/', from ? 'AND MP.SROK >= ? AND MP.SROK < ?' : '')
      .replace(
        '/*ORDER*/',
        order ? 'AND CAST(MP.MAGAZINE_ID AS VARCHAR(32)) LIKE ?' : '',
      );
    return transact(actor, (q) =>
      q(statement, [
        2,
        ...(from ? [from, to] : []),
        ...(order ? ['%' + order + '%'] : []),
        actor.id,
        actor.id,
      ]),
    );
  }
  if (
    (m = match('POST', /^\/v2\/batches\/(\d+)\/operations\/(\d+)\/completion$/))
  ) {
    fields(body, ['step']);
    const batch = positive(m[1]),
      op = positive(m[2]);
    const step = positive(body.step);
    return transact(actor, async (q) => {
      const row = one(
        await q(
          `SELECT FIRST 1 M.ID FROM MAGAZINETEXOPER M WHERE M.MPARTSGROUPS_ID=? AND M.MOPERID=?
        AND M.ID=? AND M.CURRENT_FLAG=1 AND M.DATEEND IS NULL
        AND M.ID=(SELECT FIRST 1 C.ID FROM MAGAZINETEXOPER C WHERE C.MPARTSGROUPS_ID=M.MPARTSGROUPS_ID
          AND C.CURRENT_FLAG=1 ORDER BY C.ID DESC) AND EXISTS (SELECT 1 FROM MPARTSGROUPS G
          WHERE G.ID=M.MPARTSGROUPS_ID AND G.TEXPROC_GROUP_ID=2 AND COALESCE(G.FLAG_END,0)=0)
        AND EXISTS (SELECT 1 FROM MOPER_WORKPLACES W JOIN MUSERWORK U ON U.MWORKPLACES_ID=W.WORKPLACES_ID
            WHERE U.USERS_ID=? AND W.MOPER_ID=M.MOPERID) ORDER BY M.ID DESC WITH LOCK`,
          [batch, op, step, actor.id],
        ),
      );
      if (!row) return { completed: false };
      await q(
        'UPDATE MagazineTexOper SET DateBegin=CURRENT_TIMESTAMP, USERID1=? WHERE ID=? AND DateBegin IS NULL',
        [actor.id, row.ID],
      );
      await q(
        'UPDATE MagazineTexOper SET DateEnd=CURRENT_TIMESTAMP, USERID1=? WHERE ID=? AND DateEnd IS NULL',
        [actor.id, row.ID],
      );
      return { completed: true };
    });
  }
  if (match('GET', /^\/v2\/containers$/))
    return transact(actor, (q) => q('SELECT ID, NAME FROM MTARA', []));
  if (match('POST', /^\/v2\/assignments$/)) {
    fields(body, ['package', 'container']);
    const pkg = positive(body.package),
      tara = positive(body.container);
    return transact(actor, async (q) => {
      check(
        one(await q('SELECT ID FROM MTARA WHERE ID=?', [tara])),
        404,
        'container_missing',
      );
      await q('UPDATE MagazineUpak SET MTARA_ID=? WHERE ID=?', [tara, pkg]);
      const row = one(
        await q(
          "SELECT ID, 'U'||NN AS CONCATENATION, MAGAZINE_ID FROM MagazineUpak WHERE ID=? AND MTARA_ID=?",
          [pkg, tara],
        ),
      );
      check(row && row.ID === pkg, 404, 'package_missing');
      return [row];
    });
  }
  if (match('GET', /^\/v2\/glass-detail$/)) {
    fields(query, ['order', 'article']);
    return transact(actor, (q) =>
      q(sql['glass-detail'], [
        orderNumber(query.order),
        string(query.article, 128),
      ]),
    );
  }
  if (match('GET', /^\/v2\/internal-defects\/details$/)) {
    fields(query, ['id', 'order']);
    check(Object.keys(query).length === 1);
    const select =
      'SELECT M.ID, M.CUSTOMID, M.NAME, M.PRIM, M.POSITIO_LETTER, M.POSITIO FROM MKONSTR M WHERE ';
    if (query.id !== undefined) {
      check(/^[1-9]\d{0,8}$/.test(query.id));
      return transact(actor, (q) => q(select + 'M.ID = ?', [Number(query.id)]));
    }
    const order = orderNumber(query.order);
    return transact(actor, (q) =>
      q(select + 'M.CUSTOMID = ? ORDER BY M.POSITIO_LETTER, M.POSITIO, M.NAME, M.ID', [order]),
    );
  }
  if (match('POST', /^\/v2\/internal-defects$/)) {
    fields(query, []);
    fields(body, ['order', 'detailId', 'comment', 'repairable', 'requestId']);
    check(Number.isSafeInteger(body.order) && Number.isSafeInteger(body.detailId));
    const order = orderNumber(body.order);
    const detail = positive(body.detailId);
    check(typeof body.repairable === 'boolean');
    check(typeof body.requestId === 'string' && /^[a-f0-9]{32}$/.test(body.requestId));
    check(typeof body.comment === 'string' && !body.comment.includes('\0'));
    const comment = body.comment.trim();
    check(comment.length > 0 && comment.length <= 255);
    check([...comment].every((c) => primAlphabet.has(c)), 400, 'unsupported_comment');
    // Keep the five downstream processing fields unset. The detail and its
    // order must still match at the instant of the INSERT.
    let committing = false;
    try {
      return await transact(actor, async (q) => {
        const row = one(await q(
          `INSERT INTO MAGAZINEZAM
             (MAGAZINEID, MKONSTR_ID, FINDUSERID, INSERTUSER, PRIM, DATEINSERT, MERA)
           SELECT M.CUSTOMID, M.ID, CAST(? AS INTEGER), CAST(? AS INTEGER),
                  CAST(? AS VARCHAR(255) CHARACTER SET UTF8), CURRENT_DATE, CAST(? AS INTEGER)
             FROM MKONSTR M
            WHERE M.ID = ? AND M.CUSTOMID = ?
           RETURNING ID`,
          [actor.id, actor.id, comment, body.repairable ? 206 : 205, detail, order],
        ));
        check(row && Number.isSafeInteger(row.ID) && row.ID > 0, 409, 'detail_changed');
        committing = true;
        return { id: row.ID };
      });
    } catch (e) {
      if (e instanceof ApiError || committing) throw e;
      throw new ApiError(503, 'internal_not_saved');
    }
  }
  if (match('GET', /^\/v2\/defects$/))
    return transact(actor, (q) => q(sql['defect-history'], ['Брак стекла']));
  if (
    (m = match('DELETE', /^\/v2\/defects\/(\d+)$/)) ||
    (m = match('POST', /^\/v2\/defects\/(\d+)\/cancel$/))
  ) {
    let reason = 'Отмена сотрудником без указания причины';
    if (method === 'POST') {
      fields(body, ['reason']);
      reason = string(body.reason, 255);
    }
    return transact(actor, (q) =>
      cancelDefect(q, positive(m[1]), actor, reason),
    );
  }
  if (match('POST', /^\/v2\/defects$/)) {
    fields(body, ['order', 'article', 'quantity', 'comment', 'requestId']);
    const order = orderNumber(body.order),
      article = string(body.article, 128),
      quantity = positive(body.quantity);
    check(
      typeof body.comment === 'string' &&
        body.comment.length <= 1024 &&
        !body.comment.includes('\0'),
    );
    const comment = body.comment.trim(),
      id = body.requestId;
    check(typeof id === 'string' && /^[a-f0-9]{32}$/.test(id));
    const digest = crypto
      .createHash('sha256')
      .update(JSON.stringify([order, article, quantity, comment]))
      .digest('hex');
    return transact(actor, async (q) => {
      const lockedOrder = one(
        await q(
          "SELECT ID, LPAD(EXTRACT(DAY FROM CURRENT_DATE),2,'0') || '.' || LPAD(EXTRACT(MONTH FROM CURRENT_DATE),2,'0') AS STAMP FROM MAGAZINE WHERE ID=? WITH LOCK",
          [order],
        ),
      );
      check(lockedOrder, 404, 'order_missing');
      const old = one(
        await q(
          'SELECT ACTOR_ID, DIGEST, DEFECT_ID, CANCELLED_AT FROM MStekloBrak WHERE REQUEST_ID=?',
          [id],
        ),
      );
      if (old) {
        check(
          old.ACTOR_ID === actor.id && old.DIGEST.trim() === digest,
          409,
          'request_conflict',
        );
        if (old.CANCELLED_AT) return { cancelled: true };
        // Older deployed clients can delete a business row without updating
        // the audit record. Never acknowledge or recreate a missing defect.
        check(
          one(
            await q(
              'SELECT ID FROM MAGAZINEWOTDELKAZAM WHERE ID=? AND MAGAZINEID=?',
              [old.DEFECT_ID, order],
            ),
          ),
          409,
          'defect_state_changed',
        );
        return { id: old.DEFECT_ID };
      }
      const detail = one(await q(sql['glass-detail'], [order, article]));
      check(
        detail && quantity <= Number(detail.KOLVO_S),
        409,
        'quantity_or_detail_changed',
      );
      const args = [order, 'Брак стекла'];
      let header = one(
        await q(
          'SELECT FIRST 1 ID FROM MAGAZINEZAM WHERE MAGAZINEID=? AND PRIM=? AND MKONSTR_ID IS NULL AND DATEINSERT=CURRENT_DATE ORDER BY ID',
          args,
        ),
      );
      if (!header)
        header = one(
          await q(
            `INSERT INTO MAGAZINEZAM (MAGAZINEID,USERGROUPID,USERID,MPRETENTYPEID,FINDUSERID,PRIM,DATEINSERT,MOPERID,INSERTUSER,FLAGOK,BRAKFLAG,MERA)
        VALUES (?,13,58,162,328,?,CURRENT_DATE,345,75,0,0,205) RETURNING ID`,
            args,
          ),
        );
      const child = one(
        await q(
          `INSERT INTO MAGAZINEWOTDELKAZAM (MAGAZINEID,MAGAZINEZAMID,MCUSTOMID,KOLVO,PRIM)
        VALUES (?,?,(SELECT FIRST 1 ID FROM MCUSTOM WHERE CUSTOMID=? AND ART_MATERIAL=?),?,?) RETURNING ID`,
          [order, header.ID, order, article, quantity, comment],
        ),
      );
      const fragment =
        (comment ? comment + ' ' : '') + '(' + lockedOrder.STAMP + ')';
      const changes = await appendNotes(q, order, article, fragment);
      const log = one(
        await q(
          'INSERT INTO MICQLOG (MAGAZINE_ID,MAGAZINESTATUS_ID,PRIM,USERICQ) VALUES (-7,?,?,?) RETURNING ID',
          [order, article, quantity],
        ),
      );
      await q(
        'INSERT INTO MStekloBrak (REQUEST_ID, ACTOR_ID, DIGEST, ORDER_ID, ARTICLE, QUANTITY, DEFECT_COMMENT, DEFECT_ID, MICQLOG_ID, NOTE_CHANGES) VALUES (?,?,?,?,?,?,?,?,?,?)',
        [
          id,
          actor.id,
          digest,
          order,
          article,
          quantity,
          comment,
          child.ID,
          log.ID,
          changes,
        ],
      );
      return { id: child.ID };
    });
  }
  throw new ApiError(404, 'route_not_found');
}
module.exports = { ApiError, check, dispatch };
