// Seam 2: real HTTP requests against the companion's API, built on in-memory fakes.

import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { afterEach, describe, test } from "node:test";
import { setTimeout as delay } from "node:timers/promises";
import { revokeDevice } from "../../../../src/adapters/cli/devices.ts";
import { OpaqueTokenAuth } from "../../../../src/adapters/device-auth/opaqueTokenAuth.ts";
import { type HttpApiOptions, startHttpApi } from "../../../../src/adapters/http/httpApi.ts";
import { AppThreads } from "../../../../src/core/appThreads.ts";
import { DecisionAnswers } from "../../../../src/core/decisionAnswers.ts";
import { DevicePairing, openPairingWindow } from "../../../../src/core/pairing.ts";
import { ShellState } from "../../../../src/core/shellState.ts";
import { ThreadLauncher } from "../../../../src/core/threadLauncher.ts";
import { VoiceSessionManager } from "../../../../src/core/voiceSessions.ts";
import { DEFAULT_SESSION_LIMITS } from "../../../../src/ports/configStore.ts";
import type { PairedDevice } from "../../../../src/ports/deviceAuth.ts";
import type { Thread } from "../../../../src/ports/t3Backend.ts";
import { pairedDevice, project, thread } from "../../builders.ts";
import {
  FakeAccountVoices,
  FakeClock,
  FakeDeviceAuth,
  FakePlanQuota,
  FakeT3Backend,
  FakeVoiceEngine,
  InMemoryConfigStore,
  InMemoryTaskRegistry,
  planQuota,
  unusedAnnouncements,
  unusedVoiceTasks,
} from "../../fakePorts.ts";

// Every route of the spec (#15, "HTTP API"). POST /pair takes a pairing code instead of a
// token, and answers 401 the same way while no pairing window is open.
const ROUTES: Array<[string, string]> = [
  ["POST", "/pair"],
  ["POST", "/sessions"],
  ["POST", "/sessions/s1/events"],
  ["GET", "/sessions/s1"],
  ["DELETE", "/sessions/s1"],
  ["PUT", "/devices/me/push"],
  ["PUT", "/devices/me/push/pause"],
  ["POST", "/requests/r1/respond"],
  ["GET", "/activity"],
  ["POST", "/sessions/s1/text"],
  ["PUT", "/sessions/s1/preferences"],
  ["GET", "/quota"],
  ["GET", "/voices"],
  ["PUT", "/voices/selected"],
  ["GET", "/events"],
  ["GET", "/models"],
  ["GET", "/threads"],
  ["POST", "/threads"],
  ["GET", "/threads/t1/events"],
  ["GET", "/threads/t1/messages"],
  ["POST", "/threads/t1/messages"],
  ["POST", "/threads/t1/stop"],
  ["POST", "/threads/t1/settle"],
  ["POST", "/threads/t1/requests/r1"],
  ["GET", "/threads/t1/image"],
  ["POST", "/attachments"],
  ["DELETE", "/attachments/a1"],
];

let stopServer: (() => Promise<void>) | null = null;

afterEach(async () => {
  await stopServer?.();
  stopServer = null;
});

/** The app's threads on a fake T3; with null, on a T3 that is away. */
function appThreads(threads: Thread[] | null = []) {
  const shell = new ShellState();
  shell.apply({
    type: "snapshot",
    sequence: 1,
    projects: [project("p1", "Joombo")],
    threads: threads ?? [],
  });
  const backend = new FakeT3Backend();
  const app = new AppThreads({
    backend,
    registry: new InMemoryTaskRegistry(),
    shell: () => (threads === null ? null : shell),
    launcher: new ThreadLauncher({ backend, clock: new FakeClock(), newId: () => "id" }),
    decisionAnswers: new DecisionAnswers(new InMemoryTaskRegistry()),
    imageFiles: {
      read: async () => ({ contentType: "image/png", bytes: new Uint8Array([1, 2, 3]) }),
    },
    requests: () => new Map(),
    newId: () => "id",
  });
  return { app, backend };
}

async function startApi(options: Partial<HttpApiOptions> = {}): Promise<string> {
  const api = await startHttpApi({
    host: "127.0.0.1",
    port: 0,
    auth: new FakeDeviceAuth(),
    devicePairing: new DevicePairing({
      store: new InMemoryConfigStore(),
      auth: new FakeDeviceAuth(),
    }),
    activity: () => ({ running: [], finished: [] }),
    voiceSessions: new VoiceSessionManager({
      engine: new FakeVoiceEngine(),
      shell: () => null,
      announcements: unusedAnnouncements(),
      registry: new InMemoryTaskRegistry(),
      limits: DEFAULT_SESSION_LIMITS,
      isRevoked: async () => false,
      tasks: unusedVoiceTasks(),
      clock: new FakeClock(),
      log: () => {},
    }),
    threads: appThreads().app,
    planQuota: async () => null,
    accountVoices: new FakeAccountVoices(),
    isRevoked: async () => false,
    savePushAddress: async () => {},
    pauseAlerts: async () => {},
    ...options,
  });
  stopServer = api.close;
  return api.url;
}

describe("HTTP API authentication", () => {
  test("every route answers 401 with no detail when the request has no token", async () => {
    const url = await startApi();

    for (const [method, path] of ROUTES) {
      const response = await fetch(`${url}${path}`, { method });
      assert.equal(response.status, 401, `${method} ${path}`);
      assert.equal(await response.text(), "", `${method} ${path}`);
    }
  });

  test("an unknown token and a malformed header are rejected like a missing token", async () => {
    const auth = new FakeDeviceAuth();
    auth.addDevice("good-token");
    const url = await startApi({ auth });

    for (const authorization of [
      "Bearer wrong-token",
      "good-token",
      "Basic good-token",
      "Bearer",
    ]) {
      const response = await fetch(`${url}/activity`, { headers: { authorization } });
      assert.equal(response.status, 401, authorization);
      assert.equal(await response.text(), "", authorization);
    }
  });

  test("a valid token gets past the check", async () => {
    const auth = new FakeDeviceAuth();
    auth.addDevice("good-token");
    const url = await startApi({ auth });

    const response = await fetch(`${url}/activity`, {
      headers: { authorization: "Bearer good-token" },
    });
    assert.equal(response.status, 200);
  });

  test("a revoked token is rejected on the next request", async () => {
    const auth = new FakeDeviceAuth();
    auth.addDevice("good-token");
    const url = await startApi({ auth });
    const request = () =>
      fetch(`${url}/activity`, { headers: { authorization: "Bearer good-token" } });

    assert.equal((await request()).status, 200);
    auth.revoke("good-token");
    assert.equal((await request()).status, 401);
  });
});

describe("HTTP API with opaque device tokens", () => {
  const TOKEN = "kq3V8o2Yc1rJm0bT6wXpZf4hN9sL7dAeGuQiRyEvOtM";

  const storedDevice = (fields: Partial<PairedDevice> = {}) =>
    pairedDevice({ tokenSha256: createHash("sha256").update(TOKEN).digest("hex"), ...fields });

  async function requestWith(devices: PairedDevice[], token: string): Promise<number> {
    const store = new InMemoryConfigStore();
    store.devices = devices;
    const url = await startApi({ auth: new OpaqueTokenAuth(store) });
    const response = await fetch(`${url}/activity`, {
      headers: { authorization: `Bearer ${token}` },
    });
    await response.body?.cancel();
    return response.status;
  }

  test("a token whose hash is in the device list gets past the check", async () => {
    assert.equal(await requestWith([storedDevice()], TOKEN), 200);
  });

  test("the stored hash is not a token", async () => {
    assert.equal(await requestWith([storedDevice()], storedDevice().tokenSha256), 401);
  });

  test("a revoked device is rejected", async () => {
    const revoked = storedDevice({ revokedAt: "2026-10-26T11:00:00.000Z" });
    assert.equal(await requestWith([revoked], TOKEN), 401);
  });

  test("nothing gets past the check while no device is paired", async () => {
    assert.equal(await requestWith([], TOKEN), 401);
  });
});

describe("PUT /devices/me/push", () => {
  test("saves where Apple reaches the device, and refuses what is not an address", async () => {
    const auth = new FakeDeviceAuth();
    auth.addDevice("phone-1");
    const saved: unknown[] = [];
    const url = await startApi({
      auth,
      savePushAddress: async (deviceId, address) => {
        saved.push({ deviceId, ...address });
      },
    });
    const put = async (body: unknown) => {
      const response = await fetch(`${url}/devices/me/push`, {
        method: "PUT",
        headers: { authorization: "Bearer phone-1", "content-type": "application/json" },
        body: JSON.stringify(body),
      });
      return response.status;
    };
    const token = "0123456789abcdef".repeat(4);

    assert.equal(await put({ token, topic: "com.example.t3voice" }), 204);
    assert.equal(await put({ token: "../../evil", topic: "com.example.t3voice" }), 400);
    assert.equal(await put({ token, topic: "a\nb: c" }), 400);
    assert.equal(saved.length, 1);
    assert.deepEqual(
      { ...(saved[0] as object), deviceId: "" },
      {
        deviceId: "",
        token,
        topic: "com.example.t3voice",
      },
    );
  });
});

describe("PUT /devices/me/push/pause", () => {
  test("pauses the alerts until a date, and refuses what is not one", async () => {
    const auth = new FakeDeviceAuth();
    auth.addDevice("phone-1");
    const pauses: Date[] = [];
    const url = await startApi({ auth, pauseAlerts: async (_, until) => void pauses.push(until) });
    const put = async (body: unknown) => {
      const response = await fetch(`${url}/devices/me/push/pause`, {
        method: "PUT",
        headers: { authorization: "Bearer phone-1", "content-type": "application/json" },
        body: JSON.stringify(body),
      });
      return response.status;
    };

    assert.equal(await put({ until: "2026-12-31T08:00:00.000Z" }), 204);
    assert.equal(await put({ until: "demain" }), 400);
    assert.equal(await put({}), 400);
    assert.deepEqual(pauses, [new Date("2026-12-31T08:00:00.000Z")]);
  });
});

describe("GET /quota", () => {
  test("gives what is left of the plan, or 503 when it cannot be read", async () => {
    const auth = new FakeDeviceAuth();
    auth.addDevice("phone-1");
    const left = { fiveHourPercentLeft: null, weekPercentLeft: 63, callsStopUnder: 20 };
    let quota: typeof left | null = left;
    const url = await startApi({ auth, planQuota: async () => quota });
    const read = () => fetch(`${url}/quota`, { headers: { authorization: "Bearer phone-1" } });

    assert.deepEqual(await (await read()).json(), left);
    quota = null;
    const unreadable = await read();
    assert.equal(unreadable.status, 503);
    assert.deepEqual(await unreadable.json(), { error: "quota_unavailable" });
  });
});

describe("the voices of the account", () => {
  test("gives them, changes the one that speaks, and answers 503 without Codex", async () => {
    const auth = new FakeDeviceAuth();
    auth.addDevice("phone-1");
    const accountVoices = new FakeAccountVoices();
    const url = await startApi({ auth, accountVoices });
    const headers = { authorization: "Bearer phone-1" };
    const read = () => fetch(`${url}/voices`, { headers });
    const choose = (body: unknown) =>
      fetch(`${url}/voices/selected`, { method: "PUT", headers, body: JSON.stringify(body) });

    assert.equal((await choose({ id: "aube" })).status, 204);
    assert.deepEqual(await (await read()).json(), { ...accountVoices.list, selected: "aube" });
    assert.equal((await choose({ id: 3 })).status, 400);
    accountVoices.isAway = true;
    assert.equal((await read()).status, 503);
    assert.equal((await choose({ id: "flint" })).status, 503);
  });
});

describe("typed text (POST /sessions/:id/text)", () => {
  test("reaches the engine of the device's own session", async () => {
    const auth = new FakeDeviceAuth();
    auth.addDevice("phone-1", { id: "d1", name: "iPhone" });
    auth.addDevice("phone-2", { id: "d2", name: "iPad" });
    const engine = new FakeVoiceEngine();
    const voiceSessions = new VoiceSessionManager({
      engine,
      shell: () => null,
      announcements: unusedAnnouncements(),
      registry: new InMemoryTaskRegistry(),
      limits: DEFAULT_SESSION_LIMITS,
      isRevoked: async () => false,
      tasks: unusedVoiceTasks(),
      clock: new FakeClock(),
      log: () => {},
    });
    const url = await startApi({ auth, voiceSessions });
    const opened = await voiceSessions.open("d1", { sdpOffer: "v=0", timeZone: null });
    assert.equal(opened.status, "opened");
    const type = async (token: string, body: unknown) => {
      const response = await fetch(`${url}/sessions/${opened.sessionId}/text`, {
        method: "POST",
        headers: { authorization: `Bearer ${token}` },
        body: JSON.stringify(body),
      });
      return response.status;
    };

    assert.equal(await type("phone-1", { text: "Où en sont mes tâches ?" }), 204);
    assert.equal(await type("phone-1", { text: " " }), 400);
    assert.equal(await type("phone-2", { text: "Bonjour" }), 404);
    assert.deepEqual(engine.last.typed, ["Où en sont mes tâches ?"]);
  });
});

describe("T3's threads", () => {
  const ID = "thread:delegated-task:command%3Amcp%3A1";

  async function threadsApi(
    threads: Thread[] | null = [thread(ID)],
    options: Partial<HttpApiOptions> = {},
  ) {
    const auth = new FakeDeviceAuth();
    auth.addDevice("phone-1");
    const { app, backend } = appThreads(threads);
    const url = await startApi({ auth, threads: app, ...options });
    const request = (method: string, path: string, body?: unknown) =>
      fetch(`${url}${path}`, {
        method,
        headers: { authorization: "Bearer phone-1" },
        body: body === undefined ? undefined : JSON.stringify(body),
      });
    const sendPhoto = (bytes: Uint8Array, contentType = "image/jpeg") =>
      fetch(`${url}/attachments?name=${encodeURIComponent("été.jpg")}`, {
        method: "POST",
        headers: { authorization: "Bearer phone-1", "content-type": contentType },
        body: bytes,
      });
    return { backend, request, sendPhoto };
  }

  const errorOf = async (response: Response) => [
    response.status,
    ((await response.json()) as { error: string }).error,
  ];

  /** Reads the events of a stream one by one; null once it ended. */
  function eventsOf(response: Response) {
    const reader = response.body?.pipeThrough(new TextDecoderStream()).getReader();
    assert.ok(reader);
    let received = "";
    const next = async (): Promise<{
      event: string;
      data: ReturnType<typeof JSON.parse>;
    } | null> => {
      while (!received.includes("\n\n")) {
        const { done, value } = await reader.read();
        if (done) return null;
        received += value;
      }
      const [block = ""] = received.split("\n\n", 1);
      received = received.slice(block.length + 2);
      if (block === ":") return next();
      const [name = "", data = ""] = block.split("\n");
      return { event: name.replace("event: ", ""), data: JSON.parse(data.replace("data: ", "")) };
    };
    return { next, leave: () => reader.cancel() };
  }

  const written = (text: string, streaming: boolean) => ({
    id: "m1",
    role: "assistant" as const,
    text,
    runId: null,
    createdAt: "2026-10-26T10:00:00.000Z",
    streaming,
    images: [],
  });

  test("an open thread streams its messages as the agent writes, until the app leaves", async () => {
    const { backend, request } = await threadsApi();

    const response = await request("GET", `/threads/${encodeURIComponent(ID)}/events`);

    assert.equal(response.headers.get("content-type"), "text/event-stream");
    const { next, leave } = eventsOf(response);
    const t3 = backend.followers.get(ID);
    t3?.onEvent({ type: "snapshot", messages: [], steps: [] });
    assert.equal((await next())?.event, "snapshot");
    t3?.onEvent({ type: "message", message: written("C'est\n\nfait.", true) });
    const { event, data } = (await next()) ?? {};
    assert.equal(event, "message");
    assert.equal(data.text, "C'est\n\nfait.");

    await leave();
    while (backend.followers.size > 0) await delay(5);
  });

  test("a stream ends when T3 drops it", async () => {
    const { backend, request } = await threadsApi();
    const { next } = eventsOf(await request("GET", `/threads/${encodeURIComponent(ID)}/events`));

    backend.followers.get(ID)?.onEnd();

    assert.equal(await next(), null);
  });

  test("a stream open when its device is revoked ends within 15 seconds", async (context) => {
    context.mock.timers.enable({ apis: ["setInterval"] });
    let revoked = false;
    const { request } = await threadsApi([], { isRevoked: async () => revoked });
    const { next } = eventsOf(await request("GET", "/events"));

    revoked = true;
    context.mock.timers.tick(15_000);

    assert.equal(await next(), null);
  });

  test("what cannot be done answers with a code the app can tell the user", async () => {
    const { backend, request } = await threadsApi([thread("t1")]);
    const message = { text: "Continue", mode: "queue", model: null };

    assert.deepEqual(await errorOf(await request("POST", "/threads/nope/messages", message)), [
      404,
      "not_found",
    ]);
    assert.deepEqual(
      await errorOf(await request("POST", "/threads/t1/messages", { ...message, text: " " })),
      [400, "invalid_message"],
    );
    assert.deepEqual(
      await errorOf(
        await request("POST", "/threads/t1/messages", {
          ...message,
          model: { instanceId: "claudeAgent", model: "nope", effort: null },
        }),
      ),
      [400, "unknown_model"],
    );
    assert.deepEqual(await errorOf(await request("POST", "/threads/t1/requests/r1", {})), [
      400,
      "invalid_answers",
    ]);
    assert.deepEqual(
      await errorOf(await request("POST", "/threads/t1/requests/r1", { decision: "accept" })),
      [409, "no_longer_waits"],
    );
    assert.deepEqual(backend.commands, []);

    await stopServer?.();
    const away = await threadsApi(null);
    assert.deepEqual(await errorOf(await away.request("GET", "/threads")), [503, "t3_unavailable"]);
  });

  test("a photo goes to T3, then with a message that needs no words, until it is dropped", async () => {
    const { backend, request, sendPhoto } = await threadsApi([thread("t1")]);
    const message = { text: "", mode: "queue", model: null };

    const response = await sendPhoto(new Uint8Array([1, 2, 3]));

    assert.equal(response.status, 201);
    const photo = (await response.json()) as { id: string };
    const { id } = photo;
    assert.deepEqual(photo, {
      type: "image",
      id,
      name: "été.jpg",
      mimeType: "image/jpeg",
      sizeBytes: 3,
    });
    const withPhoto = { ...message, attachments: [photo] };
    assert.equal((await request("POST", "/threads/t1/messages", withPhoto)).status, 202);
    const [sent] = backend.commands;
    assert.deepEqual(sent?.type === "send" && sent.attachments, [photo]);
    assert.deepEqual(await errorOf(await request("POST", "/threads/t1/messages", message)), [
      400,
      "invalid_message",
    ]);
    assert.equal((await request("DELETE", `/attachments/${id}`)).status, 204);
    assert.deepEqual(await errorOf(await request("POST", "/threads/t1/messages", withPhoto)), [
      400,
      "invalid_attachment",
    ]);
  });

  test("only a JPEG of 10 MiB at most is taken", async () => {
    const { backend, sendPhoto } = await threadsApi();
    const limit = 10 * 1024 * 1024;

    assert.equal((await sendPhoto(new Uint8Array(limit))).status, 201);
    assert.deepEqual(await errorOf(await sendPhoto(new Uint8Array(limit + 1))), [413, "too_large"]);
    assert.deepEqual(await errorOf(await sendPhoto(new Uint8Array([1]), "image/png")), [
      400,
      "invalid_attachment",
    ]);
    assert.equal(backend.uploads.size, 1);
  });

  test("a picture a message shows is served, and no other file", async () => {
    const { backend, request } = await threadsApi([thread("t1")]);
    const { next } = eventsOf(await request("GET", "/threads/t1/events"));
    const messages = [written("Voici : ![écran](/tmp/a b.png)", false)];
    backend.followers.get("t1")?.onEvent({ type: "snapshot", messages, steps: [] });
    await next();
    const image = (path: string) =>
      request("GET", `/threads/t1/image?path=${encodeURIComponent(path)}`);

    const shown = await image("/tmp/a b.png");

    assert.equal(shown.headers.get("content-type"), "image/png");
    assert.deepEqual(new Uint8Array(await shown.arrayBuffer()), new Uint8Array([1, 2, 3]));
    assert.equal((await image("/tmp/other.png")).status, 404);
  });
});

describe("HTTP API rate limits", () => {
  const generous = { limit: 100, windowMs: 60_000 };

  test("an IP that sends too many requests gets 429, even without a token", async () => {
    const url = await startApi({
      limits: { perIp: { limit: 2, windowMs: 60_000 }, perDevice: generous },
    });

    assert.equal((await fetch(`${url}/activity`)).status, 401);
    assert.equal((await fetch(`${url}/activity`)).status, 401);
    const limited = await fetch(`${url}/activity`);
    assert.equal(limited.status, 429);
    assert.equal(limited.headers.get("retry-after"), "60");
    assert.equal(await limited.text(), "");
  });

  test("the client IP comes from the configured header, so callers behind a tunnel are counted apart", async () => {
    const url = await startApi({
      clientIpHeader: "cf-connecting-ip",
      limits: { perIp: { limit: 1, windowMs: 60_000 }, perDevice: generous },
    });
    const from = (ip: string) => fetch(`${url}/activity`, { headers: { "cf-connecting-ip": ip } });

    assert.equal((await from("203.0.113.1")).status, 401);
    assert.equal((await from("203.0.113.2")).status, 401);
    assert.equal((await from("203.0.113.1")).status, 429);
  });

  test("without a configured header, the header is ignored", async () => {
    const url = await startApi({
      limits: { perIp: { limit: 1, windowMs: 60_000 }, perDevice: generous },
    });
    const from = (ip: string) => fetch(`${url}/activity`, { headers: { "cf-connecting-ip": ip } });

    assert.equal((await from("203.0.113.1")).status, 401);
    assert.equal((await from("203.0.113.2")).status, 429);
  });

  test("IPv6 callers in the same /64 share one count", async () => {
    const url = await startApi({
      clientIpHeader: "cf-connecting-ip",
      limits: { perIp: { limit: 1, windowMs: 60_000 }, perDevice: generous },
    });
    const from = (ip: string) => fetch(`${url}/activity`, { headers: { "cf-connecting-ip": ip } });

    assert.equal((await from("2001:db8:1:2::1")).status, 401);
    assert.equal((await from("2001:db8:1:2:ffff:ffff:ffff:ffff")).status, 429);
    assert.equal((await from("2001:db8:1:3::1")).status, 401);
  });

  test("a header that lists several IPs counts the last one, which the proxy added", async () => {
    const url = await startApi({
      clientIpHeader: "x-forwarded-for",
      limits: { perIp: { limit: 1, windowMs: 60_000 }, perDevice: generous },
    });
    const from = (ip: string) => fetch(`${url}/activity`, { headers: { "x-forwarded-for": ip } });

    assert.equal((await from("198.51.100.1, 203.0.113.9")).status, 401);
    assert.equal((await from("198.51.100.2, 203.0.113.9")).status, 429);
  });

  test("warns once when a proxy forwards requests but no client IP header is configured", async () => {
    const logs: string[] = [];
    const url = await startApi({ log: (line) => logs.push(line) });
    const viaProxy = () =>
      fetch(`${url}/activity`, { headers: { "cf-connecting-ip": "203.0.113.1" } });

    await viaProxy();
    await viaProxy();
    assert.equal(logs.length, 1);
    assert.match(logs[0] ?? "", /server\.clientIpHeader/);
  });

  test("a device that sends too many requests gets 429 from any IP; other devices are not affected", async () => {
    const auth = new FakeDeviceAuth();
    auth.addDevice("token-a", { id: "a", name: "iPhone A" });
    auth.addDevice("token-b", { id: "b", name: "iPhone B" });
    const url = await startApi({
      auth,
      clientIpHeader: "cf-connecting-ip",
      limits: { perIp: generous, perDevice: { limit: 2, windowMs: 60_000 } },
    });
    const request = (token: string, ip: string) =>
      fetch(`${url}/activity`, {
        headers: { authorization: `Bearer ${token}`, "cf-connecting-ip": ip },
      });

    assert.equal((await request("token-a", "203.0.113.1")).status, 200);
    assert.equal((await request("token-a", "203.0.113.2")).status, 200);
    assert.equal((await request("token-a", "203.0.113.3")).status, 429);
    assert.equal((await request("token-b", "203.0.113.1")).status, 200);
  });

  test("the window is measured with the injected clock", async () => {
    const clock = { now: 0 };
    const url = await startApi({
      now: () => clock.now,
      limits: { perIp: { limit: 1, windowMs: 60_000 }, perDevice: generous },
    });

    assert.equal((await fetch(`${url}/activity`)).status, 401);
    clock.now = 59_000;
    const limited = await fetch(`${url}/activity`);
    assert.equal(limited.status, 429);
    assert.equal(limited.headers.get("retry-after"), "1");
    clock.now = 60_000;
    assert.equal((await fetch(`${url}/activity`)).status, 401);
  });
});

interface PairedResponse {
  token: string;
  device: { id: string; name: string };
}

describe("Pairing (POST /pair)", () => {
  async function startPairingApi(options: Partial<HttpApiOptions> = {}) {
    const clock = { now: Date.parse("2026-10-26T12:00:00.000Z") };
    const store = new InMemoryConfigStore();
    const auth = new FakeDeviceAuth(store);
    const devicePairing = new DevicePairing({ store, auth, now: () => clock.now });
    const url = await startApi({ auth, devicePairing, ...options });
    const openWindow = () => openPairingWindow(store, clock.now);
    const pair = (body: unknown) =>
      fetch(`${url}/pair`, { method: "POST", body: JSON.stringify(body) });
    const activity = (token: string) =>
      fetch(`${url}/activity`, { headers: { authorization: `Bearer ${token}` } });
    return { url, clock, store, auth, openWindow, pair, activity };
  }

  test("a valid code during the window gives a device token that passes the check", async () => {
    const api = await startPairingApi();
    const { code } = await api.openWindow();

    const response = await api.pair({ code, name: "iPhone de Thomas" });

    assert.equal(response.status, 200);
    assert.equal(response.headers.get("cache-control"), "no-store");
    const body = (await response.json()) as PairedResponse;
    assert.equal(body.device.name, "iPhone de Thomas");
    assert.equal(typeof body.token, "string");
    assert.equal((await api.activity(body.token)).status, 200);
  });

  test("the window is closed by default: no code is accepted before `t3-voice pair`", async () => {
    const api = await startPairingApi();

    const response = await api.pair({ code: "AAAAAAAAAAAAAAAAAAAAAA", name: "iPhone" });

    assert.equal(response.status, 401);
    assert.equal(await response.text(), "");
  });

  test("a code works once", async () => {
    const api = await startPairingApi();
    const { code } = await api.openWindow();

    assert.equal((await api.pair({ code, name: "iPhone" })).status, 200);
    const second = await api.pair({ code, name: "Another phone" });
    assert.equal(second.status, 401);
    assert.equal(await second.text(), "");
    assert.equal(api.auth.devices.size, 1);
  });

  test("two requests sent at the same time with the same code pair one device", async () => {
    const api = await startPairingApi();
    const { code } = await api.openWindow();
    // A slow disk: both requests read the window before either one uses the code up.
    const load = api.store.loadPairingWindow.bind(api.store);
    api.store.loadPairingWindow = async (codeSha256) => {
      const window = await load(codeSha256);
      await new Promise((resolve) => setTimeout(resolve, 20));
      return window;
    };

    const statuses = await Promise.all([
      api.pair({ code, name: "iPhone" }).then((response) => response.status),
      api.pair({ code, name: "iPhone" }).then((response) => response.status),
    ]);

    assert.deepEqual(statuses.sort(), [200, 401]);
    assert.equal(api.auth.devices.size, 1);
  });

  test("a code still works after the device could not be saved", async () => {
    const api = await startPairingApi({ log: () => {} });
    const { code } = await api.openWindow();
    api.auth.failNextRegister = true;

    assert.equal((await api.pair({ code, name: "iPhone" })).status, 500);
    assert.equal((await api.pair({ code, name: "iPhone" })).status, 200);
  });

  test("a code expires 5 minutes after the window opened", async () => {
    const api = await startPairingApi();
    const { code } = await api.openWindow();

    api.clock.now += 5 * 60_000;
    const response = await api.pair({ code, name: "iPhone" });

    assert.equal(response.status, 401);
    assert.equal(api.auth.devices.size, 0);
  });

  test("a code still works just before the window closes", async () => {
    const api = await startPairingApi();
    const { code } = await api.openWindow();

    api.clock.now += 5 * 60_000 - 1;
    assert.equal((await api.pair({ code, name: "iPhone" })).status, 200);
  });

  test("two windows can be open at once, and each code works once", async () => {
    const api = await startPairingApi();
    const first = await api.openWindow();
    const second = await api.openWindow();

    assert.equal((await api.pair({ code: first.code, name: "iPhone" })).status, 200);
    assert.equal((await api.pair({ code: second.code, name: "iPad" })).status, 200);
    assert.equal((await api.pair({ code: first.code, name: "Another" })).status, 401);
  });

  describe("failed attempts are limited for all callers together", () => {
    // Each attempt comes from its own address, so the per-IP limit never applies.
    async function startBehindTunnel() {
      const api = await startPairingApi({ clientIpHeader: "cf-connecting-ip" });
      let caller = 0;
      const pairFromNewIp = (code: string) => {
        caller++;
        return fetch(`${api.url}/pair`, {
          method: "POST",
          headers: { "cf-connecting-ip": `198.51.100.${caller}` },
          body: JSON.stringify({ code, name: "iPhone" }),
        });
      };
      return { ...api, pairFromNewIp };
    }

    test("after 10 wrong codes in 10 minutes, even the right code gets 429", async () => {
      const api = await startBehindTunnel();
      const { code } = await api.openWindow();

      for (let attempt = 1; attempt <= 10; attempt++) {
        assert.equal((await api.pairFromNewIp("wrong-code")).status, 401, `attempt ${attempt}`);
      }
      const limited = await api.pairFromNewIp(code);

      assert.equal(limited.status, 429);
      assert.equal(limited.headers.get("retry-after"), "600");
      assert.equal(await limited.text(), "");
      assert.equal(api.auth.devices.size, 0);
    });

    test("9 wrong codes do not block the right one", async () => {
      const api = await startBehindTunnel();
      const { code } = await api.openWindow();

      for (let attempt = 1; attempt <= 9; attempt++) await api.pairFromNewIp("wrong-code");

      assert.equal((await api.pairFromNewIp(code)).status, 200);
    });

    test("pairing works again once the 10 minutes are over", async () => {
      const api = await startBehindTunnel();
      for (let attempt = 1; attempt <= 10; attempt++) await api.pairFromNewIp("wrong-code");

      api.clock.now += 10 * 60_000;
      const { code } = await api.openWindow();

      assert.equal((await api.pairFromNewIp(code)).status, 200);
    });
  });
});

describe("Device tokens issued by pairing", () => {
  const DAY = 86_400_000;

  async function pairedPhone() {
    const clock = { now: Date.parse("2026-10-26T12:00:00.000Z") };
    const store = new InMemoryConfigStore();
    const auth = new OpaqueTokenAuth(store, { now: () => clock.now });
    const url = await startApi({
      auth,
      devicePairing: new DevicePairing({ store, auth, now: () => clock.now }),
    });
    const { code } = await openPairingWindow(store, clock.now);
    const paired = await fetch(`${url}/pair`, {
      method: "POST",
      body: JSON.stringify({ code, name: "iPhone de Thomas" }),
    });
    const { token } = (await paired.json()) as PairedResponse;
    const activity = (bearer: string) =>
      fetch(`${url}/activity`, { headers: { authorization: `Bearer ${bearer}` } });
    return { clock, store, token, activity };
  }

  test("the device list keeps a hash of the token, never the token", async () => {
    const phone = await pairedPhone();

    assert.equal((await phone.activity(phone.token)).status, 200);
    const saved = JSON.stringify(phone.store.devices);
    assert.ok(!saved.includes(phone.token));
    assert.equal(phone.store.devices[0]?.name, "iPhone de Thomas");
    assert.equal(
      phone.store.devices[0]?.tokenSha256,
      createHash("sha256").update(phone.token).digest("hex"),
    );
  });

  test("a token younger than 30 days is not replaced", async () => {
    const phone = await pairedPhone();

    phone.clock.now += 30 * DAY - 1;
    const response = await phone.activity(phone.token);

    assert.equal(response.status, 200);
    assert.equal(response.headers.get("t3voice-token"), null);
  });

  test("a 30-day-old token gets a replacement; the old one works until the new one is used", async () => {
    const phone = await pairedPhone();
    phone.clock.now += 30 * DAY;

    const rotated = await phone.activity(phone.token);
    const replacement = rotated.headers.get("t3voice-token") ?? "";

    assert.equal(rotated.status, 200);
    assert.equal(rotated.headers.get("cache-control"), "no-store");
    assert.ok(replacement !== "" && replacement !== phone.token);
    const first = await phone.activity(replacement);
    assert.equal(first.status, 200);
    assert.equal(first.headers.get("t3voice-token"), null);
    assert.equal((await phone.activity(phone.token)).status, 401);
    assert.equal((await phone.activity(replacement)).status, 200);
  });

  test("requests sent together with the old token get one replacement", async () => {
    const phone = await pairedPhone();
    phone.clock.now += 30 * DAY;

    const responses = await Promise.all([phone.activity(phone.token), phone.activity(phone.token)]);

    const replacements = responses.map((response) => response.headers.get("t3voice-token"));
    assert.deepEqual(
      responses.map((response) => response.status),
      [200, 200],
    );
    assert.equal(replacements.filter((token) => token !== null).length, 1);
  });

  test("a device that missed its replacement gets a new one a minute later", async () => {
    const phone = await pairedPhone();
    phone.clock.now += 30 * DAY;
    const lost = (await phone.activity(phone.token)).headers.get("t3voice-token") ?? "";

    phone.clock.now += 60_000;
    const again = await phone.activity(phone.token);
    const replacement = again.headers.get("t3voice-token") ?? "";

    assert.equal(again.status, 200);
    assert.ok(replacement !== "" && replacement !== lost);
    assert.equal((await phone.activity(lost)).status, 401, "only the latest replacement counts");
    assert.equal((await phone.activity(replacement)).status, 200);
  });

  test("a phone that starts using its replacement while an old request gets a newer one can use either", async () => {
    const phone = await pairedPhone();
    phone.clock.now += 30 * DAY;
    const first = (await phone.activity(phone.token)).headers.get("t3voice-token") ?? "";
    phone.clock.now += 60_000;
    // A slow disk: both requests read the device list before either one changes it.
    const load = phone.store.loadDevices.bind(phone.store);
    phone.store.loadDevices = async () => {
      const devices = await load();
      await new Promise((resolve) => setTimeout(resolve, 20));
      return devices;
    };

    const [withOld, withFirst] = await Promise.all([
      phone.activity(phone.token),
      phone.activity(first),
    ]);
    const second = withOld.headers.get("t3voice-token") ?? "";

    assert.deepEqual([withOld.status, withFirst.status], [200, 200]);
    assert.ok(second !== "");
    assert.equal((await phone.activity(first)).status, 200, "the token the phone switched to");
    assert.equal((await phone.activity(second)).status, 200, "the token the phone was just sent");
    assert.equal((await phone.activity(phone.token)).status, 401);
  });

  test("`t3-voice devices revoke` rejects the token and its pending replacement at the next request", async () => {
    const phone = await pairedPhone();
    phone.clock.now += 30 * DAY;
    const replacement = (await phone.activity(phone.token)).headers.get("t3voice-token") ?? "";
    const id = phone.store.devices[0]?.id ?? "";

    await revokeDevice({ store: phone.store, id, now: () => phone.clock.now, out: () => {} });

    assert.equal((await phone.activity(phone.token)).status, 401);
    assert.equal((await phone.activity(replacement)).status, 401);
  });
});

describe("Voice sessions (POST /sessions, POST /sessions/:id/events, DELETE /sessions/:id)", () => {
  // A real WebRTC offer is a few kilobytes: bigger than the other routes' body limit.
  const OFFER = `v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\n${"a=candidate:1 1 udp 1 192.0.2.1 9 typ host\r\n".repeat(150)}`;

  function voiceApi(limits = DEFAULT_SESSION_LIMITS) {
    const engine = new FakeVoiceEngine();
    const auth = new FakeDeviceAuth();
    auth.addDevice("phone-1", { id: "d1", name: "iPhone" });
    auth.addDevice("phone-2", { id: "d2", name: "iPad" });
    const voiceSessions = new VoiceSessionManager({
      engine,
      shell: () => null,
      announcements: unusedAnnouncements(),
      registry: new InMemoryTaskRegistry(),
      limits,
      isRevoked: async () => false,
      tasks: unusedVoiceTasks(),
      clock: new FakeClock(),
      log: () => {},
    });
    return { engine, auth, voiceSessions };
  }

  const openSession = (url: string, body: unknown, token = "phone-1") =>
    fetch(`${url}/sessions`, {
      method: "POST",
      headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: typeof body === "string" ? body : JSON.stringify(body),
    });

  test("an SDP offer gets the engine's SDP answer and a session id, not cached", async () => {
    const { engine, auth, voiceSessions } = voiceApi();
    const url = await startApi({ auth, voiceSessions });

    const response = await openSession(url, { sdp: OFFER, timeZone: "Europe/Paris" });

    assert.equal(response.status, 201);
    assert.equal(response.headers.get("cache-control"), "no-store");
    const body = (await response.json()) as { sdp: string; sessionId: string };
    assert.equal(body.sdp, `answer to ${OFFER}`);
    assert.match(body.sessionId, /^[A-Za-z0-9_-]{16,}$/);
    assert.ok(OFFER.length > 4096);
    assert.equal(engine.last.request.sdpOffer, OFFER);
  });

  test("a body without an SDP offer, not JSON or over 64 KB gets 400 and reaches no engine", async () => {
    const { engine, auth, voiceSessions } = voiceApi();
    const url = await startApi({ auth, voiceSessions });

    for (const body of [
      {},
      { sdp: 42 },
      { sdp: "hello" },
      "not json",
      { sdp: `v=0\r\n${"a".repeat(70_000)}` },
    ]) {
      const response = await openSession(url, body);
      assert.equal(response.status, 400);
      assert.deepEqual(await response.json(), { error: "invalid_offer" });
    }
    assert.equal(engine.sessions.length, 0);
  });

  test("503 when too little of the plan is left, with when it is back", async () => {
    const { auth, engine } = voiceApi();
    const quota = new FakePlanQuota();
    quota.reading = planQuota(3, 60);
    const voiceSessions = new VoiceSessionManager({
      engine: null,
      plan: { engine, quota, minPercentLeft: 5 },
      shell: () => null,
      announcements: unusedAnnouncements(),
      registry: new InMemoryTaskRegistry(),
      limits: DEFAULT_SESSION_LIMITS,
      isRevoked: async () => false,
      tasks: unusedVoiceTasks(),
      clock: new FakeClock(),
      log: () => {},
    });
    const url = await startApi({ auth, voiceSessions });

    const response = await openSession(url, { sdp: OFFER });

    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), {
      error: "voice_unavailable",
      reason: "quota",
      backAt: "2026-10-26T15:00:00.000Z",
    });
  });

  test("502 when the engine refuses the offer", async () => {
    const { engine, auth, voiceSessions } = voiceApi();
    engine.failNextOpen = true;
    const url = await startApi({ auth, voiceSessions });

    const response = await openSession(url, { sdp: OFFER });

    assert.equal(response.status, 502);
    assert.deepEqual(await response.json(), { error: "voice_engine_failed" });
  });

  test("403 once today's sessions cost the daily budget", async () => {
    const { engine, auth, voiceSessions } = voiceApi({
      ...DEFAULT_SESSION_LIMITS,
      dailyBudgetUsd: 0,
    });
    const url = await startApi({ auth, voiceSessions });

    const response = await openSession(url, { sdp: OFFER });

    assert.equal(response.status, 403);
    assert.deepEqual(await response.json(), { error: "budget_reached" });
    assert.equal(engine.sessions.length, 0);
  });

  test("events reach the device's own session: 204, else 404 or 400", async () => {
    const { engine, auth, voiceSessions } = voiceApi();
    const url = await startApi({ auth, voiceSessions });
    const { sessionId } = (await (await openSession(url, { sdp: OFFER })).json()) as {
      sessionId: string;
    };
    const send = (body: unknown, token = "phone-1", id = sessionId) =>
      fetch(`${url}/sessions/${id}/events`, {
        method: "POST",
        headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
        body: JSON.stringify(body),
      });

    assert.equal((await send({ type: "mute" })).status, 204);
    assert.equal((await send({ type: "unmute" })).status, 204);
    assert.equal((await send({ type: "cut" })).status, 204);
    assert.equal(engine.last.stops, 1);
    assert.equal((await send({ type: "mute" }, "phone-2")).status, 404);
    assert.equal((await send({ type: "mute" }, "phone-1", "other")).status, 404);
    assert.equal((await send({ type: "reconnected", lostSeconds: 12 })).status, 204);
    assert.match(engine.last.spoken[0] ?? "", /Me revoilà/);
    assert.equal((await send({ type: "reconnected" })).status, 400);
    assert.equal((await send({ type: "recovered", lostSeconds: 8 })).status, 204);
    assert.equal((await send({ type: "recovered" })).status, 400);
    const unknown = await send({ type: "dance" });
    assert.equal(unknown.status, 400);
    assert.deepEqual(await unknown.json(), { error: "invalid_event" });
  });

  test("the phone asks why its session ended", async () => {
    const { engine, auth, voiceSessions } = voiceApi();
    const url = await startApi({ auth, voiceSessions });
    const { sessionId } = (await (await openSession(url, { sdp: OFFER })).json()) as {
      sessionId: string;
    };
    engine.last.emit({ type: "closed", reason: "closed" });
    const problem = async (token: string) => {
      const response = await fetch(`${url}/sessions/${sessionId}`, {
        headers: { authorization: `Bearer ${token}` },
      });
      assert.equal(response.status, 200);
      return response.json();
    };

    assert.deepEqual(await problem("phone-1"), {
      problem: { reason: "engine_closed", backAt: null },
    });
    assert.deepEqual(await problem("phone-2"), { problem: null });
  });

  test("preferences reach the device's own session: 204, else 404 or 400", async () => {
    const { auth, voiceSessions } = voiceApi();
    const url = await startApi({ auth, voiceSessions });
    const { sessionId } = (await (await openSession(url, { sdp: OFFER })).json()) as {
      sessionId: string;
    };
    const put = async (body: unknown, token = "phone-1") => {
      const response = await fetch(`${url}/sessions/${sessionId}/preferences`, {
        method: "PUT",
        headers: { authorization: `Bearer ${token}` },
        body: JSON.stringify(body),
      });
      return response.status;
    };
    const newThreadModel = { instanceId: "codex", model: "gpt-6.1-terra", effort: null };

    assert.equal(await put({ announceFinished: false, newThreadModel }), 204);
    assert.equal(await put({ announceFinished: true }), 204);
    assert.equal(await put({ announceFinished: true }, "phone-2"), 404);
    assert.equal(await put({ announceFinished: "no" }), 400);
    assert.equal(await put({ announceFinished: true, newThreadModel: "opus" }), 400);
  });

  test("DELETE ends the device's own session and answers 204, then 404", async () => {
    const { engine, auth, voiceSessions } = voiceApi();
    const url = await startApi({ auth, voiceSessions });
    const { sessionId } = (await (await openSession(url, { sdp: OFFER })).json()) as {
      sessionId: string;
    };
    const end = (token: string) =>
      fetch(`${url}/sessions/${sessionId}`, {
        method: "DELETE",
        headers: { authorization: `Bearer ${token}` },
      });

    const byOtherDevice = await end("phone-2");
    assert.equal(byOtherDevice.status, 404);
    assert.equal(engine.last.closed, false);

    const byOwner = await end("phone-1");
    assert.equal(byOwner.status, 204);
    assert.equal(engine.last.closed, true);
    assert.equal((await end("phone-1")).status, 404);
  });

  test("opening sessions counts against the device's rate limit", async () => {
    const { engine, auth, voiceSessions } = voiceApi();
    const url = await startApi({
      auth,
      voiceSessions,
      limits: {
        perIp: { limit: 100, windowMs: 60_000 },
        perDevice: { limit: 2, windowMs: 60_000 },
      },
    });

    assert.equal((await openSession(url, { sdp: OFFER })).status, 201);
    assert.equal((await openSession(url, { sdp: OFFER })).status, 201);
    assert.equal((await openSession(url, { sdp: OFFER })).status, 429);
    assert.equal(engine.sessions.length, 2);
  });
});
