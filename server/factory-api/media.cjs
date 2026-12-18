'use strict';
const https = require('node:https');
const { pipeline } = require('node:stream/promises');
const { check } = require('./business.cjs');

const routes = [
  ['GET', /^\/v1\/warehouse\/\d{5,6}\/cutting-photos$/, []],
  [
    'GET',
    /^\/v1\/warehouse\/\d{5,6}\/cutting-photos\/\d{5,6}_(?:\d+|[a-f0-9]{32})\.jpg$/i,
    [],
  ],
  [
    'PUT',
    /^\/v1\/warehouse\/\d{5,6}\/cutting-photos\/[a-f0-9]{32}$/,
    ['capturedAt'],
  ],
  ['GET', /^\/v1\/warehouse\/\d{5,6}\/photos$/, []],
  [
    'GET DELETE',
    /^\/v1\/warehouse\/\d{5,6}\/photos\/\d{5,6}_(?:\d+|[a-f0-9]{32})\.jpg$/i,
    [],
  ],
  [
    'PUT',
    /^\/v1\/warehouse\/\d{5,6}\/photos\/[a-f0-9]{32}$/,
    ['politon', 'capturedAt'],
  ],
  ['GET', /^\/v1\/defects$/, ['detail', 'order']],
  ['GET DELETE', /^\/v1\/defects\/files\/-?\d+$/, []],
  [
    'PUT',
    /^\/v1\/defects\/orders\/\d{5,6}\/[a-f0-9]{32}$/,
    ['detail', 'capturedAt'],
  ],
  [
    'GET',
    /^\/v1\/suppliers(?:\/\d+\/documents(?:\/\d{2}\.\d{2}\.\d{4}_(?:\d+|[a-f0-9]{32})\.pdf)?)?$/i,
    [],
  ],
  ['PUT', /^\/v1\/suppliers\/\d+\/documents\/[a-f0-9]{32}$/, ['date']],
  ['POST', /^\/v1\/device-events$/, []],
];
function mediaRoute(method, url) {
  const rule = routes.find(
    ([methods, pattern]) =>
      methods.split(' ').includes(method) && pattern.test(url.pathname),
  );
  check(rule, 404, 'route_not_found');
  check(
    [...url.searchParams.keys()].every(
      (key) =>
        rule[2].includes(key) && url.searchParams.getAll(key).length === 1,
    ),
  );
}
function forwardMedia(config) {
  const origin = new URL(config.origin);
  check(
    origin.protocol === 'https:' &&
      origin.pathname === '/' &&
      !origin.search &&
      !origin.username &&
      !origin.password &&
      !origin.hash,
  );
  return async (req, res, url, actor, readJson) => {
    mediaRoute(req.method, url);
    const headers = { authorization: 'Bearer ' + config.token };
    let json;
    if (req.method === 'POST') {
      const event = await readJson(req);
      check(event.installation === actor.device, 403, 'device_mismatch');
      json = Buffer.from(JSON.stringify(event));
      headers['content-type'] = 'application/json';
      headers['content-length'] = json.length;
    } else if (req.method === 'PUT') {
      const pdf = url.pathname.startsWith('/v1/suppliers/');
      const size = Number(req.headers['content-length']);
      check(
        Number.isSafeInteger(size) &&
          size > 0 &&
          size <= (pdf ? 64 : 24) * 1024 * 1024,
        413,
        'invalid_size',
      );
      const type = pdf ? 'application/pdf' : 'application/octet-stream';
      check(
        req.headers['content-type']?.split(';')[0] === type &&
          !req.headers['content-encoding'],
        415,
        'unsupported_media',
      );
      headers['content-type'] = type;
      headers['content-length'] = size;
    }
    const upstream = https.request(origin, {
      path: url.pathname + url.search,
      method: req.method,
      ca: config.ca,
      headers,
    });
    // Break the upstream transfer if the handset disappears.
    const abort = () => upstream.destroy();
    res.once('close', abort);
    upstream.setTimeout(110000, abort);
    try {
      await new Promise((resolve, reject) => {
        upstream.once('error', reject);
        upstream.once('response', (remote) => {
          res.writeHead(remote.statusCode, {
            'content-type':
              remote.headers['content-type'] || 'application/octet-stream',
            'cache-control': 'no-store',
          });
          pipeline(remote, res).then(resolve, reject);
        });
        if (req.method === 'PUT') req.pipe(upstream);
        else upstream.end(json);
      });
    } finally {
      res.off('close', abort);
      upstream.destroy();
    }
  };
}
module.exports = { mediaRoute, forwardMedia };
