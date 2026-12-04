'use strict';
const fs = require('node:fs');
const http = require('node:http');
const https = require('node:https');
const net = require('node:net');
const os = require('node:os');
const { handler, sessionStore } = require('./service.cjs');
const { databaseAccess } = require('./database-worker.cjs');
const { forwardMedia } = require('./media.cjs');
// The factory listener is bound to the private interface. The independent
// tunnel listener always refuses login, including requests with forged headers.
function privateIPv4(ip) {
  return (
    net.isIPv4(ip) &&
    /^(?:10\.|192\.168\.|172\.(?:1[6-9]|2\d|3[01])\.)/.test(ip)
  );
}
function directFactoryPeer(ip, localIps) {
  return privateIPv4(ip) && !localIps.has(ip);
}
function start(config) {
  const localIps = new Set(
    Object.values(os.networkInterfaces())
      .flat()
      .map((i) => i.address),
  );
  if (!privateIPv4(config.lanAddress) || !localIps.has(config.lanAddress))
    throw Error('Configure the private factory interface');
  if (
    !config.media.token ||
    config.media.token.length < 32 ||
    !['host', 'database', 'lookupUser', 'lookupPassword'].every(
      (k) =>
        typeof config.firebird[k] === 'string' && config.firebird[k].trim(),
    )
  )
    throw Error('Missing backend credentials');
  const days = config.sessionDays ?? 30;
  if (!Number.isInteger(days) || days < 1 || days > 90)
    throw Error('Invalid session lifetime');
  const sessions = sessionStore(config.sessionDb, days * 86400000);
  const shared = {
    sessions,
    ...databaseAccess(config.firebird),
    trustedPeer: (ip) => directFactoryPeer(ip, localIps),
    media: forwardMedia({
      ...config.media,
      ca: fs.readFileSync(config.media.caFile),
    }),
  };
  const lan = https.createServer(
    {
      cert: fs.readFileSync(config.tls.certFile),
      key: fs.readFileSync(config.tls.keyFile),
      minVersion: 'TLSv1.2',
    },
    handler({ ...shared, lan: true }),
  );
  // This socket only accepts traffic from the terminating private tunnel.
  const gateway = http.createServer(handler({ ...shared, lan: false }));
  for (const server of [lan, gateway]) {
    server.requestTimeout = 120000;
    server.headersTimeout = 15000;
  }
  lan.listen(config.lanPort || 3444, config.lanAddress);
  gateway.listen(config.tunnelPort || 3445, '127.0.0.1');
}
if (require.main === module)
  start(
    JSON.parse(fs.readFileSync(process.argv[2], 'utf8').replace(/^\uFEFF/, '')),
  );
module.exports = { start, directFactoryPeer };
