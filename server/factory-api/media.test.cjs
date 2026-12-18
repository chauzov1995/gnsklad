'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const https = require('node:https');
const { randomUUID, randomBytes, createHash } = require('node:crypto');
const { handler, sessionStore } = require('./service.cjs');
const { forwardMedia } = require('./media.cjs');

const cert = process.env.WAREHOUSE_TEST_CERT,
  key = process.env.WAREHOUSE_TEST_KEY;
async function listen(t, server) {
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(
    () =>
      new Promise((resolve) => {
        server.close(resolve);
        server.closeAllConnections();
      }),
  );
  return server.address().port;
}
test(
  'WAN streams unchanged PDF through verified upstream TLS; device binding and supplier restrictions',
  { skip: !cert || !key },
  async (t) => {
    const sessions = sessionStore(':memory:', 60000);
    t.after(() => sessions.close());
    const digest = (b) => createHash('sha256').update(b).digest('hex');
    const bytes = Buffer.concat([
      Buffer.from('%PDF-1.6\n'),
      randomBytes(1024 * 1024),
    ]);
    const mediaToken = randomBytes(32).toString('hex');
    const directory = { verify: async () => {} };
    const calls = [];
    const upstream = https.createServer(
      { cert: fs.readFileSync(cert), key: fs.readFileSync(key) },
      async (req, res) => {
        assert.equal(req.headers.authorization, 'Bearer ' + mediaToken);
        assert.equal(req.headers['x-legacy-bridge'], undefined);
        calls.push(req.url);
        if (req.method === 'PUT') {
          const chunks = [];
          for await (const chunk of req) chunks.push(chunk);
          assert.equal(req.headers['content-type'], req.url.includes('/cutting-photos/')
            ? 'application/octet-stream' : 'application/pdf');
          res.writeHead(201, { 'content-type': 'application/json' });
          res.end(JSON.stringify({ sha256: digest(Buffer.concat(chunks)) }));
        } else {
          res.writeHead(200, { 'content-type': 'application/pdf' });
          res.end(bytes);
        }
      },
    );
    const upstreamPort = await listen(t, upstream);
    const media = forwardMedia({
      origin: 'https://127.0.0.1:' + upstreamPort,
      ca: fs.readFileSync(process.env.WAREHOUSE_TEST_CA || cert),
      token: mediaToken,
    });
    const gateway =
      'http://127.0.0.1:' +
      (await listen(
        t,
        http.createServer(handler({ directory, sessions, media, lan: false })),
      ));
    const auth = sessions.issue({ ID: 2, NIK: 'fixture' }, randomUUID());
    const headers = {
      authorization: 'Bearer ' + auth.token,
      'x-legacy-bridge': 'client input',
    };
    const base = gateway + '/v1/suppliers/0/documents';
    const send = await fetch(base + '/' + '0'.repeat(32) + '?date=2026-12-01', {
      method: 'PUT',
      headers: { ...headers, 'content-type': 'application/pdf' },
      body: bytes,
    });
    assert.equal(send.status, 201);
    assert.equal((await send.json()).sha256, digest(bytes));
    const read = await fetch(base + '/01.12.2026_7.pdf', { headers });
    assert.equal(read.status, 200);
    assert.equal(digest(Buffer.from(await read.arrayBuffer())), digest(bytes));
    const fake = await fetch(gateway + '/v1/device-events', {
      method: 'POST',
      headers: { ...headers, 'content-type': 'application/json' },
      body: JSON.stringify({ installation: randomUUID() }),
    });
    assert.equal(fake.status, 403);
    const wrong = await fetch(base + '/7/archive', {
      method: 'PUT',
      headers,
      body: bytes,
    });
    assert.equal(wrong.status, 404);
    assert.equal(calls.length, 2);
    const cutting = '/v1/warehouse/123456/cutting-photos/' + 'a'.repeat(32) + '?capturedAt=1700000000000';
    const image = Buffer.from([255, 216, 255, 217]);
    const upload = await fetch(gateway + cutting, {
      method: 'PUT',
      headers: { ...headers, 'content-type': 'application/octet-stream' },
      body: image,
    });
    assert.equal(upload.status, 201);
    assert.equal((await upload.json()).sha256, digest(image));
    assert.equal(calls[2], cutting);
  },
);
