'use strict';
const { createHash } = require('node:crypto');
const hash = (s) => createHash('sha256').update(s).digest('hex');

async function appendNotes(q, order, article, fragment) {
  const rows = await q(
    'SELECT ID, PRIM FROM MCUSTOM WHERE CUSTOMID=? AND ART_MATERIAL=? ORDER BY ID WITH LOCK',
    [order, article],
  );
  const changes = [];
  for (const { ID, PRIM } of rows) {
    const before = PRIM ?? '';
    await q('UPDATE MCUSTOM SET PRIM=? WHERE ID=?', [
      before + (before ? ' ' : '') + fragment,
      ID,
    ]);
    changes.push({
      id: ID,
      offset: before.length,
      prefix: hash(before),
      wasNull: PRIM === null,
    });
  }
  return JSON.stringify({ fragment, rows: changes });
}

// Refuse to guess when the prefix or the note was edited outside this API.
function span(text, fragment, change) {
  if (
    typeof text !== 'string' ||
    hash(text.slice(0, change.offset)) !== change.prefix
  )
    return null;
  const added = (change.offset ? ' ' : '') + fragment;
  const end = change.offset + added.length;
  if (
    !text.startsWith(added, change.offset) ||
    (end < text.length && text[end] !== ' ')
  )
    return null;
  return { start: change.offset, end };
}

async function cancelNotes(q, id, receipt) {
  const note = JSON.parse(receipt.NOTE_CHANGES);
  if (!note.rows.length) return true;
  const edits = new Map();
  for (const c of note.rows) {
    const [row] = await q(
      'SELECT PRIM FROM MCUSTOM WHERE ID=? AND CUSTOMID=? AND ART_MATERIAL=? WITH LOCK',
      [c.id, receipt.ORDER_ID, receipt.ARTICLE],
    );
    const part = row && span(row.PRIM, note.fragment, c);
    if (!part) return false;
    const { start, end } = part;
    const nextStart = start === 0 && end < row.PRIM.length ? end + 1 : end;
    const after = row.PRIM.slice(0, start) + row.PRIM.slice(nextStart);
    edits.set(c.id, {
      before: row.PRIM,
      after,
      end,
      removed: nextStart - start,
      first: start === 0,
      wasNull: c.wasNull,
    });
  }

  // Removing an earlier note shifts the positions of later ones. Keep their
  // fingerprints in sync within this transaction, including duplicate comments.
  const siblings = await q(
    'SELECT DEFECT_ID, NOTE_CHANGES FROM MStekloBrak WHERE ORDER_ID=? AND ARTICLE=? AND DEFECT_ID<>? AND CANCELLED_AT IS NULL',
    [receipt.ORDER_ID, receipt.ARTICLE, id],
  );
  for (const sibling of siblings) {
    const other = JSON.parse(sibling.NOTE_CHANGES);
    let shifted = false;
    for (const c of other.rows) {
      const edit = edits.get(c.id);
      if (!edit || c.offset < edit.end || !span(edit.before, other.fragment, c))
        continue;
      if (edit.first && c.offset === edit.end) {
        c.offset = 0;
        c.wasNull = edit.wasNull;
      } else {
        c.offset -= edit.removed;
      }
      c.prefix = hash(edit.after.slice(0, c.offset));
      shifted = true;
    }
    if (shifted)
      await q('UPDATE MStekloBrak SET NOTE_CHANGES=? WHERE DEFECT_ID=?', [
        JSON.stringify(other),
        sibling.DEFECT_ID,
      ]);
  }
  for (const [detail, edit] of edits) {
    const value = edit.first && !edit.after && edit.wasNull ? null : edit.after;
    await q('UPDATE MCUSTOM SET PRIM=? WHERE ID=?', [value, detail]);
  }
  return true;
}
module.exports = { appendNotes, cancelNotes };
