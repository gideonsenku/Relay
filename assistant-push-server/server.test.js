const assert = require("node:assert/strict");
const { createHmac } = require("node:crypto");
const { once } = require("node:events");
const { mkdtemp, rm } = require("node:fs/promises");
const { tmpdir } = require("node:os");
const { join } = require("node:path");
const test = require("node:test");
const { createAssistantPushServer } = require("./server");

const registrationToken = "registration-for-local-fixture-only";
const webhookSecret = Buffer.from("webhook-secret-for-local-fixture");
const pushToken = "0123456789abcdef".repeat(4);

async function fixture(dbPath = ":memory:", sendPush) {
  const sent = [];
  const app = createAssistantPushServer({
    dbPath,
    registrationToken,
    webhookSecret,
    sendPush: sendPush || (async (row) => {
      sent.push(row);
      return 200;
    }),
  });
  app.server.listen(0, "127.0.0.1");
  await once(app.server, "listening");
  const origin = `http://127.0.0.1:${app.server.address().port}`;
  return {
    sent,
    close: app.close,
    async bind(id, method = "PUT", auth = registrationToken) {
      const result = await fetch(`${origin}/v1/assistant-activity/responses/${id}`, {
        method,
        headers: { authorization: `Bearer ${auth}` },
        body: JSON.stringify({ pushToken }),
      });
      return result.status;
    },
    async webhook(id, type = "response.completed", changeBody = false, age = 0) {
      const now = Math.floor(Date.now() / 1000);
      const timestamp = String(now - age);
      const messageID = `whmsg_${id}`;
      const body = JSON.stringify({ type, created_at: now, data: { id } });
      const signature = createHmac("sha256", webhookSecret)
        .update(`${messageID}.${timestamp}.${body}`).digest("base64");
      const response = await fetch(`${origin}/v1/openai-webhook`, {
        method: "POST",
        headers: {
          "webhook-id": messageID,
          "webhook-timestamp": timestamp,
          "webhook-signature": `v1,${signature}`,
        },
        body: changeBody ? `${body}\n` : body,
      });
      return response.status;
    },
  };
}

test("requires registration credential and a fresh signature over the unchanged body", async (t) => {
  const app = await fixture();
  t.after(app.close);
  assert.equal(await app.bind("resp_1", "PUT", "different-credential"), 401);
  assert.equal(await app.bind("resp_1"), 204);
  assert.equal(await app.webhook("resp_1", "response.completed", true), 400);
  assert.equal(await app.webhook("resp_1", "response.completed", false, 301), 400);
  assert.equal(app.sent.length, 0);
  assert.equal(await app.webhook("resp_1"), 204);
  assert.deepEqual(app.sent.map(({ phase }) => phase), ["ready"]);
  assert.equal(await app.webhook("resp_1"), 204);
  assert.equal(await app.bind("resp_1"), 204);
  assert.equal(app.sent.length, 1);
});

test("persists an early webhook across restart and delivers when the device registers", async () => {
  const directory = await mkdtemp(join(tmpdir(), "relay-push-test-"));
  try {
    const dbPath = join(directory, "push.db");
    const before = await fixture(dbPath);
    try {
      assert.equal(await before.webhook("resp_early", "response.cancelled"), 204);
      assert.equal(before.sent.length, 0);
    } finally {
      await before.close();
    }

    const after = await fixture(dbPath);
    try {
      assert.equal(await after.bind("resp_early"), 204);
      assert.deepEqual(after.sent.map(({ phase }) => phase), ["stopped"]);
    } finally {
      await after.close();
    }
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
});

test("replaces earlier responses for an activity and stops pushes when unregistered", async (t) => {
  const app = await fixture();
  t.after(app.close);
  assert.equal(await app.bind("resp_old"), 204);
  assert.equal(await app.bind("resp_new"), 204);
  assert.equal(await app.webhook("resp_old"), 204);
  assert.equal(app.sent.length, 0);
  assert.equal(await app.bind("resp_old", "DELETE"), 204);
  assert.equal(await app.webhook("resp_new", "response.failed"), 204);
  assert.deepEqual(app.sent.map(({ phase }) => phase), ["failed"]);
  assert.equal(await app.bind("resp_cancel"), 204);
  assert.equal(await app.bind("resp_cancel", "DELETE"), 204);
  assert.equal(await app.webhook("resp_cancel"), 204);
  assert.equal(app.sent.length, 1);
});
