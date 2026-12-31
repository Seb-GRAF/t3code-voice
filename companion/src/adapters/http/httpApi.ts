// Driving adapter: the HTTP API the iPhone app calls. It serves JSON over plain HTTP on
// loopback; the tunnel in front of it adds HTTPS.

import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import { type AddressInfo, isIPv6 } from "node:net";
import type { DevicePairing } from "../../core/pairing.ts";
import { type RateDecision, RateLimiter } from "../../core/rateLimiter.ts";
import { scrubSecrets } from "../../core/secrets.ts";
import type { ApiServerOptions, RunningApiServer } from "../../ports/apiServer.ts";
import type { DeviceAuth } from "../../ports/deviceAuth.ts";
import { readJson, sendJson } from "./json.ts";
import { answerThreadRoute, isModel } from "./threadRoutes.ts";

export interface RateLimit {
  limit: number;
  windowMs: number;
}

export interface HttpApiOptions extends ApiServerOptions {
  auth: DeviceAuth;
  devicePairing: DevicePairing;
  limits?: { perIp: RateLimit; perDevice: RateLimit };
  /** Current time in milliseconds; injectable for tests. */
  now?: () => number;
  /** Where operational warnings go; stderr by default. */
  log?: (line: string) => void;
}

const DEFAULT_LIMITS = {
  perIp: { limit: 1_200, windowMs: 60_000 },
  // Scrolling through a thread loads its pictures one by one.
  perDevice: { limit: 600, windowMs: 60_000 },
};

export async function startHttpApi(options: HttpApiOptions): Promise<RunningApiServer> {
  const limits = options.limits ?? DEFAULT_LIMITS;
  const perIp = new RateLimiter({ ...limits.perIp, now: options.now });
  const perDevice = new RateLimiter({ ...limits.perDevice, now: options.now });
  const log = options.log ?? ((line: string) => process.stderr.write(`${line}\n`));
  let warnedAboutProxy = false;

  const server = createServer((request, response) => {
    handle(request, response).catch((error: unknown) => {
      // For example a device list with loose permissions. The caller learns nothing.
      const message = error instanceof Error ? error.message : String(error);
      log(`t3-voice: request failed: ${scrubSecrets(message)}`);
      if (!response.headersSent) response.writeHead(500);
      response.end();
    });
  });
  // Slow clients must not hold connections open, but a photo takes a while on a poor network.
  server.headersTimeout = 10_000;
  server.requestTimeout = 120_000;

  await new Promise<void>((resolve, reject) => {
    server.once("error", reject);
    server.listen(options.port, options.host, () => resolve());
  });
  const { address, port } = server.address() as AddressInfo;

  return {
    url: `http://${address.includes(":") ? `[${address}]` : address}:${port}`,
    close: () =>
      new Promise((resolve) => {
        server.close(() => resolve());
        server.closeAllConnections();
      }),
  };

  async function handle(request: IncomingMessage, response: ServerResponse) {
    const peer = request.socket.remoteAddress ?? "unknown";
    const fromProxy = isLoopback(peer) && hasForwardingHeader(request);
    if (options.clientIpHeader === undefined && fromProxy && !warnedAboutProxy) {
      warnedAboutProxy = true;
      log(
        't3-voice: requests come through a proxy, but "server.clientIpHeader" is not set, ' +
          "so every caller shares one per-IP limit. Set it (cf-connecting-ip behind Cloudflare).",
      );
    }
    // Counted before the token check, so guessing tokens is throttled too.
    const ip = clientIp(request, peer, options.clientIpHeader);
    if (refused(response, perIp.take(rateKey(ip)))) return;

    const path = new URL(request.url ?? "/", "http://companion").pathname;
    const route = `${request.method} ${path}`;
    // The only route a device calls before it has a token.
    if (route === "POST /pair") return pair(request, response);

    const token = bearerToken(request);
    const authentication = token === null ? null : await options.auth.authenticate(token);
    if (authentication === null) return unauthorized(response);
    if (refused(response, perDevice.take(authentication.device.id))) return;
    if (authentication.replacementToken !== null) {
      // The app stores it and sends it from the next request on.
      response.setHeader("t3voice-token", authentication.replacementToken);
      response.setHeader("cache-control", "no-store");
    }

    switch (route) {
      case "POST /sessions":
        return openSession(request, response, authentication.device.id);
      case "GET /activity": {
        const activity = options.activity();
        if (activity === null) return sendJson(response, 503, { error: "t3_unavailable" });
        return sendJson(response, 200, activity);
      }
      case "GET /quota": {
        const quota = await options.planQuota();
        if (quota === null) return sendJson(response, 503, { error: "quota_unavailable" });
        return sendJson(response, 200, quota);
      }
      case "GET /voices": {
        const voices = await options.accountVoices.read().catch(() => null);
        if (voices === null) return sendJson(response, 503, { error: "voices_unavailable" });
        return sendJson(response, 200, voices);
      }
      case "PUT /voices/selected":
        return chooseVoice(request, response);
      case "PUT /devices/me/push":
        return savePushAddress(request, response, authentication.device.id);
      case "PUT /devices/me/push/pause":
        return pauseAlerts(request, response, authentication.device.id);
    }
    const eventsOf = /^\/sessions\/([A-Za-z0-9_-]{1,64})\/events$/.exec(path)?.[1];
    if (request.method === "POST" && eventsOf !== undefined) {
      return sessionEvent(request, response, authentication.device.id, eventsOf);
    }
    const textOf = /^\/sessions\/([A-Za-z0-9_-]{1,64})\/text$/.exec(path)?.[1];
    if (request.method === "POST" && textOf !== undefined) {
      return sessionText(request, response, authentication.device.id, textOf);
    }
    const preferencesOf = /^\/sessions\/([A-Za-z0-9_-]{1,64})\/preferences$/.exec(path)?.[1];
    if (request.method === "PUT" && preferencesOf !== undefined) {
      return sessionPreferences(request, response, authentication.device.id, preferencesOf);
    }
    const sessionId = /^\/sessions\/([A-Za-z0-9_-]{1,64})$/.exec(path)?.[1];
    if (request.method === "GET" && sessionId !== undefined) {
      const problem = options.voiceSessions.problemOf(authentication.device.id, sessionId);
      return sendJson(response, 200, { problem });
    }
    if (request.method === "DELETE" && sessionId !== undefined) {
      const closed = await options.voiceSessions.close(authentication.device.id, sessionId);
      if (!closed) return sendJson(response, 404, { error: "not_found" });
      response.writeHead(204);
      return response.end();
    }
    const isRevoked = () => options.isRevoked(authentication.device.id);
    if (await answerThreadRoute(request, response, options.threads, isRevoked)) return;
    return sendJson(response, 404, { error: "not_found" });
  }

  async function openSession(request: IncomingMessage, response: ServerResponse, deviceId: string) {
    const body = await readJson(request, MAX_OFFER_BYTES);
    const sdpOffer = body?.sdp;
    if (typeof sdpOffer !== "string" || !sdpOffer.startsWith("v=0")) {
      return sendJson(response, 400, { error: "invalid_offer" });
    }
    const timeZone = typeof body?.timeZone === "string" ? body.timeZone : null;
    const resumes = body?.resumes === true;
    const result = await options.voiceSessions.open(deviceId, { sdpOffer, timeZone, resumes });
    switch (result.status) {
      case "opened":
        response.writeHead(201, {
          "content-type": "application/json",
          "cache-control": "no-store",
        });
        return response.end(JSON.stringify({ sessionId: result.sessionId, sdp: result.sdpAnswer }));
      case "unavailable":
        return sendJson(response, 503, { error: "voice_unavailable", ...result.problem });
      case "failed":
        return sendJson(response, 502, { error: "voice_engine_failed" });
      case "budget_reached":
        return sendJson(response, 403, { error: "budget_reached" });
    }
  }

  /** Connected, reconnected, recovered, mute, unmute, cut, paused and resumed. */
  async function sessionEvent(
    request: IncomingMessage,
    response: ServerResponse,
    deviceId: string,
    sessionId: string,
  ) {
    const body = await readJson(request);
    let handled: boolean;
    switch (body?.type) {
      case "connected":
      case "mute":
      case "unmute":
      case "cut":
      case "paused":
      case "resumed":
        handled = options.voiceSessions.handleEvent(deviceId, sessionId, body.type);
        break;
      case "reconnected":
        if (typeof body.lostSeconds !== "number") {
          return sendJson(response, 400, { error: "invalid_event" });
        }
        handled = options.voiceSessions.handleReconnected(deviceId, sessionId, body.lostSeconds);
        break;
      case "recovered":
        if (typeof body.lostSeconds !== "number") {
          return sendJson(response, 400, { error: "invalid_event" });
        }
        handled = options.voiceSessions.handleRecovered(deviceId, sessionId, body.lostSeconds);
        break;
      default:
        return sendJson(response, 400, { error: "invalid_event" });
    }
    if (!handled) return sendJson(response, 404, { error: "not_found" });
    response.writeHead(204);
    return response.end();
  }

  /** What the user types to the assistant. */
  async function sessionText(
    request: IncomingMessage,
    response: ServerResponse,
    deviceId: string,
    sessionId: string,
  ) {
    const text = (await readJson(request, MAX_OFFER_BYTES))?.text;
    if (typeof text !== "string" || text.trim() === "") {
      return sendJson(response, 400, { error: "invalid_text" });
    }
    if (!options.voiceSessions.handleText(deviceId, sessionId, text)) {
      return sendJson(response, 404, { error: "not_found" });
    }
    response.writeHead(204);
    return response.end();
  }

  /** What the user chose in the app's settings. */
  async function sessionPreferences(
    request: IncomingMessage,
    response: ServerResponse,
    deviceId: string,
    sessionId: string,
  ) {
    const body = await readJson(request);
    const { announceFinished } = body ?? {};
    const newThreadModel = body?.newThreadModel ?? null;
    if (typeof announceFinished !== "boolean" || !isModel(newThreadModel)) {
      return sendJson(response, 400, { error: "invalid_preferences" });
    }
    const preferences = { announceFinished, newThreadModel };
    if (!options.voiceSessions.setPreferences(deviceId, sessionId, preferences)) {
      return sendJson(response, 404, { error: "not_found" });
    }
    response.writeHead(204);
    return response.end();
  }

  /** Changes the voice of the ChatGPT account, for its own app too. */
  async function chooseVoice(request: IncomingMessage, response: ServerResponse) {
    const id = (await readJson(request))?.id;
    if (typeof id !== "string") return sendJson(response, 400, { error: "invalid_voice" });
    try {
      await options.accountVoices.choose(id);
    } catch {
      return sendJson(response, 503, { error: "voices_unavailable" });
    }
    response.writeHead(204);
    return response.end();
  }

  async function savePushAddress(
    request: IncomingMessage,
    response: ServerResponse,
    deviceId: string,
  ) {
    const { token, topic } = (await readJson(request)) ?? {};
    // Both go into the request to Apple: one in its path, one in a header.
    if (!/^[0-9a-f]{64,200}$/.test(token) || !/^[A-Za-z0-9.-]{1,155}$/.test(topic)) {
      return sendJson(response, 400, { error: "invalid_push_address" });
    }
    await options.savePushAddress(deviceId, { token, topic });
    response.writeHead(204);
    response.end();
  }

  async function pauseAlerts(request: IncomingMessage, response: ServerResponse, deviceId: string) {
    const until = new Date((await readJson(request))?.until);
    if (Number.isNaN(until.getTime())) return sendJson(response, 400, { error: "invalid_date" });
    await options.pauseAlerts(deviceId, until);
    response.writeHead(204);
    response.end();
  }

  async function pair(request: IncomingMessage, response: ServerResponse) {
    const body = await readJson(request);
    const code = typeof body?.code === "string" ? body.code : "";
    const result = await options.devicePairing.pair(code, deviceName(body?.name));
    if (result.status === "limited") {
      return refused(response, { allowed: false, retryAfterMs: result.retryAfterMs });
    }
    if (result.status === "refused") return unauthorized(response);
    response.writeHead(200, { "content-type": "application/json", "cache-control": "no-store" });
    response.end(JSON.stringify({ token: result.token, device: result.device }));
  }
}

/** No detail: a caller must not learn whether a token or code exists, expired or was revoked. */
function unauthorized(response: ServerResponse) {
  response.writeHead(401);
  response.end();
}

/** A WebRTC offer with its ICE candidates takes a few kilobytes. */
const MAX_OFFER_BYTES = 64 * 1024;

function deviceName(value: unknown): string {
  // Printed by `t3-voice devices list`: no control characters, which could rewrite the terminal.
  const name = typeof value === "string" ? value.replace(/\p{Cc}/gu, "").trim() : "";
  return name === "" ? "iPhone" : name.slice(0, 64);
}

/** Answers 429 when the limiter refused the request. */
function refused(response: ServerResponse, decision: RateDecision): boolean {
  if (decision.allowed) return false;
  response.writeHead(429, { "retry-after": String(Math.ceil(decision.retryAfterMs / 1000)) });
  response.end();
  return true;
}

function clientIp(request: IncomingMessage, peer: string, header: string | undefined): string {
  // Only a local proxy (cloudflared) may say who the caller is; anyone else could lie.
  if (header === undefined || !isLoopback(peer)) return peer;
  const forwarded = request.headers[header.toLowerCase()];
  if (typeof forwarded !== "string") return peer;
  // A list ("client, proxy") may start with values the caller wrote; the proxy appends
  // the address it saw, so only the last one can be trusted.
  const last = forwarded.split(",").at(-1)?.trim() ?? "";
  return last === "" ? peer : last;
}

/** IPv6 callers usually hold a whole /64, so they are counted by that prefix. */
function rateKey(ip: string): string {
  const address = ip.split("%")[0] ?? ip;
  if (!isIPv6(address) || address.includes(".")) return ip;
  const [head = "", tail] = address.split("::");
  const headGroups = head === "" ? [] : head.split(":");
  const tailGroups = tail === undefined || tail === "" ? [] : tail.split(":");
  const zeros = Array(8 - headGroups.length - tailGroups.length).fill("0");
  const groups = tail === undefined ? headGroups : [...headGroups, ...zeros, ...tailGroups];
  return `${groups
    .slice(0, 4)
    .map((group) => group.toLowerCase().replace(/^0+(?=.)/, ""))
    .join(":")}::/64`;
}

function hasForwardingHeader(request: IncomingMessage): boolean {
  const headers = request.headers;
  return (
    headers["cf-connecting-ip"] !== undefined ||
    headers["x-forwarded-for"] !== undefined ||
    headers.forwarded !== undefined
  );
}

function isLoopback(address: string): boolean {
  return address === "::1" || address.startsWith("127.") || address.startsWith("::ffff:127.");
}

function bearerToken(request: IncomingMessage): string | null {
  const match = /^Bearer ([^\s]+)$/.exec(request.headers.authorization ?? "");
  return match?.[1] ?? null;
}
