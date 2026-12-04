'use strict';
const {
  Worker,
  isMainThread,
  workerData,
  parentPort,
} = require('node:worker_threads');
const { ApiError, dispatch } = require('./business.cjs');
const { directory } = require('./firebird.cjs');

// The legacy Firebird driver has no cancellable attach. A stalled connection
// must release its socket and transaction when the API deadline expires.
function databaseAccess(config) {
  let running = 0;
  const queue = [];
  function acquire() {
    if (running < 8) {
      running++;
      return Promise.resolve();
    }
    if (queue.length >= 32) return Promise.reject(new ApiError(503, 'busy'));
    return new Promise((resolve, reject) => {
      const resume = () => {
        clearTimeout(timer);
        resolve();
      };
      const timer = setTimeout(() => {
        queue.splice(queue.indexOf(resume), 1);
        reject(new ApiError(503, 'busy'));
      }, 3000);
      queue.push(resume);
    });
  }
  function release() {
    const next = queue.shift();
    if (next) next();
    else running--;
  }
  function run(action, args) {
    return acquire().then(() =>
      new Promise((resolve, reject) => {
        const worker = new Worker(__filename, {
          workerData: { config, action, args },
        });
        const alarm = setTimeout(() => {
          reject(new ApiError(503, 'database_timeout'));
          void worker.terminate();
        }, 25000);
        worker.once('message', (message) => {
          clearTimeout(alarm);
          if (message.error)
            reject(new ApiError(message.status, message.error));
          else resolve(message.value);
        });
        worker.once('error', () => {
          clearTimeout(alarm);
          reject(new ApiError(503, 'database_unavailable'));
        });
        worker.once('exit', () => {
          clearTimeout(alarm);
          reject(new ApiError(503, 'database_unavailable'));
        });
      }).finally(release),
    );
  }
  // Thumbnail grids may fetch many files in one session at the same time.
  // Session expiry/revocation is still checked separately for every request.
  const verified = new Map();
  function verify(actor) {
    const now = Date.now();
    for (const [digest, entry] of verified)
      if (entry.until <= now) verified.delete(digest);
    if (verified.has(actor.digest)) return verified.get(actor.digest).promise;
    const promise = run('verify', [actor]).catch((err) => {
      if (verified.get(actor.digest)?.promise === promise)
        verified.delete(actor.digest);
      throw err;
    });
    verified.set(actor.digest, { until: now + 15000, promise });
    return promise;
  }
  return {
    directory: {
      login: (login) => run('login', [login]),
      verify,
    },
    execute: (...args) => run('command', args),
  };
}
async function respond() {
  const { config, action, args } = workerData;
  try {
    const db = directory(require('node-firebird'), config);
    let value;
    switch (action) {
      case 'login':
        value = await db.login(...args);
        break;
      case 'verify':
        await db.verify(...args);
        break;
      case 'command':
        value = await dispatch(...args, db.transact);
        break;
      default:
        throw Error('Unknown internal request');
    }
    parentPort.postMessage({ value });
  } catch (e) {
    if (!(e instanceof ApiError))
      console.error(
        'Firebird request failed',
        action,
        e.gdscode || e.code || 'database_error',
      );
    parentPort.postMessage({
      status: e instanceof ApiError ? e.status : 503,
      error: e instanceof ApiError ? e.message : 'database_unavailable',
    });
  }
}
if (!isMainThread) void respond();
module.exports = { databaseAccess };
