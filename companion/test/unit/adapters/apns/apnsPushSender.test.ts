// The APNs push sender against a local HTTP/2 server that stands in for Apple.

import assert from "node:assert/strict";
import { generateKeyPairSync, verify } from "node:crypto";
import { createServer, type Http2Server, type IncomingHttpHeaders } from "node:http2";
import type { AddressInfo } from "node:net";
import { afterEach, beforeEach, describe, test } from "node:test";
import { ApnsPushSender } from "../../../../src/adapters/apns/apnsPushSender.ts";
import type { PairedDevice } from "../../../../src/ports/deviceAuth.ts";
import type { PushNotification } from "../../../../src/ports/pushSender.ts";
import { pairedDevice } from "../../builders.ts";
import { FakeClock } from "../../fakePorts.ts";

const { privateKey, publicKey } = generateKeyPairSync("ec", {
  namedCurve: "P-256",
  privateKeyEncoding: { type: "pkcs8", format: "pem" },
  publicKeyEncoding: { type: "spki", format: "pem" },
});
const PHONE = { token: "ab".repeat(32), topic: "com.example.t3voice" };
const NEWS: PushNotification = {
  threadId: "t1",
  spokenName: "tests Reviews",
  project: "Joombo",
  state: "completed",
};

let apple: Http2Server;
let received: Array<{ headers: IncomingHttpHeaders; body: unknown }>;
let answer: { status: number; body: string };
let clock: FakeClock;

beforeEach(async () => {
  received = [];
  answer = { status: 200, body: "" };
  clock = new FakeClock();
  apple = createServer((request, response) => {
    let body = "";
    request.on("data", (chunk) => {
      body += chunk;
    });
    request.on("end", () => {
      received.push({ headers: request.headers, body: JSON.parse(body) });
      response.writeHead(answer.status);
      response.end(answer.body);
    });
  });
  await new Promise<void>((resolve) => apple.listen(0, "127.0.0.1", resolve));
});

afterEach(() => {
  apple.close();
});

function senderFor(devices: PairedDevice[]) {
  return new ApnsPushSender({
    url: `http://127.0.0.1:${(apple.address() as AddressInfo).port}`,
    key: { keyId: "KEY1234567", teamId: "TEAM123456", privateKey },
    loadDevices: async () => devices,
    clock,
  });
}

describe("ApnsPushSender", () => {
  test("sends the task's id, its name, its project and its state, and nothing else", async () => {
    await senderFor([pairedDevice({ push: PHONE })]).send(NEWS);

    assert.equal(received.length, 1);
    const { headers, body } = received[0] ?? assert.fail();
    assert.equal(headers[":method"], "POST");
    assert.equal(headers[":path"], `/3/device/${PHONE.token}`);
    assert.equal(headers["apns-topic"], "com.example.t3voice");
    assert.equal(headers["apns-push-type"], "alert");
    assert.deepEqual(body, {
      aps: { alert: { title: "tests Reviews · Joombo", body: "C'est plié." }, sound: "default" },
      threadId: NEWS.threadId,
    });
  });

  test("signs a token with the key, and keeps it for 50 minutes", async () => {
    const sender = senderFor([pairedDevice({ push: PHONE })]);
    await sender.send(NEWS);
    clock.advance(49 * 60_000);
    await sender.send(NEWS);
    clock.advance(60_000);
    await sender.send(NEWS);

    const tokens = received.map(({ headers }) => String(headers.authorization));
    assert.equal(tokens[0], tokens[1]);
    assert.notEqual(tokens[1], tokens[2]);
    const [head = "", claims = "", signature = ""] = (tokens[2] ?? "")
      .replace("bearer ", "")
      .split(".");
    const decoded = [head, claims].map((part) =>
      JSON.parse(String(Buffer.from(part, "base64url"))),
    );
    assert.deepEqual(decoded, [
      { alg: "ES256", kid: "KEY1234567" },
      { iss: "TEAM123456", iat: clock.now() / 1000 },
    ]);
    assert.ok(
      verify(
        "sha256",
        Buffer.from(`${head}.${claims}`),
        { key: publicKey, dsaEncoding: "ieee-p1363" },
        Buffer.from(signature, "base64url"),
      ),
    );
  });

  test("leaves out a revoked iPhone, and fails when none is left", async () => {
    const revoked = pairedDevice({ push: PHONE, revokedAt: "2026-10-26T11:00:00.000Z" });

    await assert.rejects(senderFor([revoked, pairedDevice({ id: "d2" })]).send(NEWS), {
      name: "ApnsError: no paired iPhone allows notifications",
    });
    assert.deepEqual(received, []);
  });

  test("a refusal gives Apple's reason, which the log shows", async () => {
    answer = { status: 403, body: '{"reason":"InvalidProviderToken"}' };

    await assert.rejects(senderFor([pairedDevice({ push: PHONE })]).send(NEWS), {
      name: 'ApnsError: 403 {"reason":"InvalidProviderToken"}',
    });
  });

  test("fails when Apple cannot be reached", async () => {
    const sender = senderFor([pairedDevice({ push: PHONE })]);
    await new Promise((resolve) => apple.close(resolve));

    await assert.rejects(sender.send(NEWS));
  });
});
