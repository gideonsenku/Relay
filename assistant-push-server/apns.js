const { readFileSync } = require("node:fs");
const { createPrivateKey, sign } = require("node:crypto");
const { connect } = require("node:http2");

function createAPNsSender({ environment, keyPath, keyID, teamID, bundleID }) {
  const host = environment === "sandbox"
    ? "https://api.sandbox.push.apple.com"
    : "https://api.push.apple.com";
  const privateKey = createPrivateKey(readFileSync(keyPath));
  if (privateKey.asymmetricKeyDetails?.namedCurve !== "prime256v1") {
    throw new Error("APNS_KEY_PATH must point to a P-256 private key");
  }
  const header = Buffer.from(JSON.stringify({ alg: "ES256", kid: keyID })).toString("base64url");
  let jwt;
  let issuedAt = 0;
  let session;

  function providerToken(now) {
    if (now - issuedAt < 45 * 60 && jwt) return jwt;
    const payload = Buffer.from(JSON.stringify({ iss: teamID, iat: now })).toString("base64url");
    const signed = `${header}.${payload}`;
    const signature = sign("sha256", Buffer.from(signed), {
      key: privateKey,
      dsaEncoding: "ieee-p1363",
    }).toString("base64url");
    issuedAt = now;
    jwt = `${signed}.${signature}`;
    return jwt;
  }

  function connection() {
    if (session && !session.closed && !session.destroyed) return session;
    const current = connect(host);
    session = current;
    current.on("error", () => current.destroy());
    current.on("goaway", () => current.close());
    return current;
  }

  return function send({ pushToken, phase }) {
    const now = Math.floor(Date.now() / 1000);
    const body = JSON.stringify({
      aps: {
        timestamp: now,
        event: "update",
        "content-state": { phase },
      },
    });
    return new Promise((resolve, reject) => {
      const request = connection().request({
        ":method": "POST",
        ":path": `/3/device/${pushToken}`,
        "apns-topic": `${bundleID}.push-type.liveactivity`,
        "apns-push-type": "liveactivity",
        "apns-priority": "10",
        "apns-expiration": String(now + 300),
        authorization: `bearer ${providerToken(now)}`,
        "content-type": "application/json",
      });
      let status;
      request.on("response", (headers) => { status = headers[":status"]; });
      request.on("error", reject);
      request.once("close", () => {
        if (status === undefined) reject(new Error("APNs closed the stream"));
      });
      request.once("end", () => resolve(status));
      request.setTimeout(5000, () => request.destroy(new Error("APNs request timed out")));
      request.resume();
      request.end(body);
    });
  };
}

module.exports = { createAPNsSender };
