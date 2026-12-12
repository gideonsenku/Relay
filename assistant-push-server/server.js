const { createHash, createHmac, timingSafeEqual } = require("node:crypto");
const { createServer } = require("node:http");
const { DatabaseSync } = require("node:sqlite");
const { createAPNsSender } = require("./apns");

const bindingPath = /^\/v1\/assistant-activity\/responses\/(resp_[A-Za-z0-9_-]{1,200})$/;
const responseIDPattern = /^resp_[A-Za-z0-9_-]{1,200}$/;
const terminalPhases = new Map([
  ["response.completed", "ready"],
  ["response.failed", "failed"],
  ["response.incomplete", "failed"],
  ["response.cancelled", "stopped"],
]);
const retention = 12 * 60 * 60;
const nowSeconds = () => Math.floor(Date.now() / 1000);
const hash = (value) => createHash("sha256").update(value).digest();

function createStore(dbPath) {
  const db = new DatabaseSync(dbPath);
  db.exec(`
    PRAGMA journal_mode = WAL;
    CREATE TABLE IF NOT EXISTS bindings (
      response_id TEXT PRIMARY KEY,
      push_token TEXT NOT NULL UNIQUE,
      created_at INTEGER NOT NULL,
      next_attempt_at INTEGER,
      attempts INTEGER NOT NULL DEFAULT 0
    );
    CREATE TABLE IF NOT EXISTS terminals (
      response_id TEXT PRIMARY KEY,
      phase TEXT NOT NULL,
      event_at INTEGER NOT NULL
    );
  `);
  const removeOlderBinding = db.prepare("DELETE FROM bindings WHERE push_token = ? AND response_id != ?");
  const upsert = db.prepare(`
    INSERT INTO bindings (response_id, push_token, created_at, next_attempt_at) VALUES (?, ?, ?, ?)
    ON CONFLICT (response_id) DO UPDATE SET push_token = excluded.push_token,
      created_at = excluded.created_at, next_attempt_at = excluded.next_attempt_at, attempts = 0
    WHERE bindings.push_token != excluded.push_token
  `);
  const remove = db.prepare("DELETE FROM bindings WHERE response_id = ? AND push_token = ?");
  const record = db.prepare("INSERT OR IGNORE INTO terminals (response_id, phase, event_at) VALUES (?, ?, ?)");
  const due = db.prepare(`
    SELECT response_id AS responseID, push_token AS pushToken, phase, attempts
      FROM bindings JOIN terminals USING (response_id)
      WHERE next_attempt_at <= ? AND event_at >= ? ORDER BY next_attempt_at LIMIT 16
  `);
  const recordAttempt = db.prepare(`
    UPDATE bindings SET next_attempt_at = ?, attempts = attempts + 1 WHERE response_id = ? AND push_token = ?
  `);
  const pruneBindings = db.prepare("DELETE FROM bindings WHERE created_at < ?");
  const pruneTerminals = db.prepare("DELETE FROM terminals WHERE event_at < ?");

  return {
    bind(responseID, pushToken, now) {
      db.exec("BEGIN IMMEDIATE");
      try {
        removeOlderBinding.run(pushToken, responseID);
        upsert.run(responseID, pushToken, now, now);
        db.exec("COMMIT");
      } catch (error) {
        db.exec("ROLLBACK");
        throw error;
      }
    },
    remove: (responseID, token) => remove.run(responseID, token),
    record: (responseID, phase, eventAt) => record.run(responseID, phase, eventAt),
    due: (now) => due.all(now, now - retention),
    recordAttempt: (row, next) => recordAttempt.run(next, row.responseID, row.pushToken),
    prune(now) {
      pruneBindings.run(now - retention);
      pruneTerminals.run(now - retention);
    },
    close: () => db.close(),
  };
}

function createDelivery(store, sendPush, logger) {
  const inFlight = new Map();
  let lastPrune = 0;

  async function deliver(row) {
    let status;
    try {
      status = await sendPush(row);
    } catch {
      logger.warn("APNs transport unavailable");
    }
    const transient = status === undefined || status === 429 || status >= 500;
    const delay = Math.min(5 * 2 ** row.attempts, 300);
    const next = transient ? nowSeconds() + delay : null;
    store.recordAttempt(row, next);
    if (status !== undefined && status !== 200 && status !== 410) {
      logger.warn(`APNs returned HTTP ${status}`);
    }
  }

  return {
    waitFor: (pushToken) => inFlight.get(pushToken),
    run() {
      const now = nowSeconds();
      if (now - lastPrune >= 60) {
        store.prune(now);
        lastPrune = now;
      }
      for (const row of store.due(now)) {
        if (inFlight.size >= 8) break;
        if (inFlight.has(row.pushToken)) continue;
        const sending = deliver(row)
          .catch(() => logger.error("Could not record APNs delivery attempt"))
          .finally(() => inFlight.delete(row.pushToken));
        inFlight.set(row.pushToken, sending);
      }
    },
    wait: () => Promise.allSettled(inFlight.values()),
  };
}

function webhookIsAuthentic(headers, body, secret, now) {
  const id = headers["webhook-id"];
  const timestamp = headers["webhook-timestamp"];
  const signatures = headers["webhook-signature"];
  if (typeof id !== "string" || !/^[A-Za-z0-9_-]{1,200}$/.test(id) ||
      typeof timestamp !== "string" || !/^\d{1,11}$/.test(timestamp) ||
      Math.abs(now - Number(timestamp)) > 300 || typeof signatures !== "string") return false;

  const expected = createHmac("sha256", secret).update(`${id}.${timestamp}.`).update(body).digest();
  return signatures.split(/\s+/).some((signature) => {
    if (!signature.startsWith("v1,")) return false;
    const received = Buffer.from(signature.slice(3), "base64");
    return received.length === expected.length && timingSafeEqual(received, expected);
  });
}

async function readBody(request, limit = 16 * 1024) {
  let length = 0;
  const chunks = [];
  for await (const chunk of request.iterator({ destroyOnReturn: false })) {
    length += chunk.length;
    if (length > limit) {
      request.resume();
      return null;
    }
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

function parseJSON(body) {
  try {
    return JSON.parse(body);
  } catch {
    return null;
  }
}

function createAssistantPushServer({ dbPath, webhookSecret, registrationToken, sendPush, logger = console }) {
  const store = createStore(dbPath);
  const delivery = createDelivery(store, sendPush, logger);
  const expectedAuth = hash(`Bearer ${registrationToken}`);

  async function handle(request, response) {
    const reply = (status) => response.writeHead(status).end();
    if (request.url === "/healthz" && request.method === "GET") return reply(204);

    const binding = bindingPath.exec(request.url);
    if (binding && (request.method === "PUT" || request.method === "DELETE")) {
      if (!timingSafeEqual(hash(request.headers.authorization || ""), expectedAuth)) return reply(401);
      const body = await readBody(request, 1024);
      if (!body) return reply(413);
      const { pushToken: suppliedToken } = parseJSON(body) || {};
      if (typeof suppliedToken !== "string" || !/^(?:[0-9a-fA-F]{2}){16,512}$/.test(suppliedToken)) return reply(400);
      const pushToken = suppliedToken.toLowerCase();
      const responseID = binding[1];

      if (request.method === "DELETE") {
        store.remove(responseID, pushToken);
        await delivery.waitFor(pushToken);
      } else {
        store.bind(responseID, pushToken, nowSeconds());
        delivery.run();
      }
      return reply(204);
    }

    if (request.url === "/v1/openai-webhook" && request.method === "POST") {
      const body = await readBody(request);
      if (!body) return reply(413);
      const now = nowSeconds();
      if (!webhookIsAuthentic(request.headers, body, webhookSecret, now)) return reply(400);
      const event = parseJSON(body);
      if (typeof event?.type !== "string") return reply(400);
      const phase = terminalPhases.get(event.type);
      if (!phase) return reply(204);
      const responseID = event.data?.id;
      const eventAt = event.created_at;
      if (typeof responseID !== "string" || !responseIDPattern.test(responseID) ||
          !Number.isInteger(eventAt) || eventAt < 0 || eventAt > now + 300) return reply(400);
      if (eventAt >= now - retention) {
        store.record(responseID, phase, eventAt);
        delivery.run();
      }
      return reply(204);
    }

    return reply(404);
  }

  const server = createServer({ requestTimeout: 15_000, headersTimeout: 10_000 }, (request, response) => {
    handle(request, response).catch(() => {
      logger.error("Could not process assistant push request");
      if (!response.headersSent) response.writeHead(503).end();
    });
  });
  const timer = setInterval(() => {
    try {
      delivery.run();
    } catch {
      logger.error("Could not read pending ActivityKit updates");
    }
  }, 1000).unref();

  return {
    server,
    async close() {
      clearInterval(timer);
      await new Promise((resolve) => server.close(resolve));
      await delivery.wait();
      store.close();
    },
  };
}

function requireSetting(name, pattern) {
  const value = process.env[name];
  if (!value || (pattern && !pattern.test(value))) throw new Error(`Set a valid ${name}`);
  return value;
}

if (require.main === module) {
  process.umask(0o077);
  const webhookSecret = Buffer.from(
    requireSetting("OPENAI_WEBHOOK_SECRET", /^whsec_[A-Za-z0-9+/_-]+={0,2}$/).slice(6), "base64");
  if (webhookSecret.length < 24) throw new Error("Set a valid OPENAI_WEBHOOK_SECRET");
  const { server } = createAssistantPushServer({
    dbPath: requireSetting("ASSISTANT_PUSH_DB_PATH"),
    registrationToken: requireSetting("ASSISTANT_PUSH_REGISTRATION_TOKEN", /^[A-Za-z0-9_-]{32,128}$/),
    webhookSecret,
    sendPush: createAPNsSender({
      environment: requireSetting("APNS_ENVIRONMENT", /^(sandbox|production)$/),
      keyPath: requireSetting("APNS_KEY_PATH"),
      keyID: requireSetting("APNS_KEY_ID", /^[A-Z0-9]{10}$/),
      teamID: requireSetting("APNS_TEAM_ID", /^[A-Z0-9]{10}$/),
      bundleID: requireSetting("APNS_BUNDLE_ID", /^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$/),
    }),
  });
  server.listen(Number(process.env.PORT || 8788), process.env.HOST || "127.0.0.1");
}

module.exports = { createAssistantPushServer };
