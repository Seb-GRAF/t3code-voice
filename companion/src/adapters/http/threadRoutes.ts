// The routes behind the app's screens: T3's threads, their messages, models and pictures.
// What changes is sent as server-sent events.

import type { IncomingMessage, ServerResponse } from "node:http";
import {
  type ModelChoice,
  type Threads,
  ThreadsError,
  type ThreadsErrorCode,
  type ThreadWatcher,
} from "../../ports/apiServer.ts";
import type { Attachment, ImageFile } from "../../ports/t3Backend.ts";
import { readBody, readJson, sendJson } from "./json.ts";

const STATUS: Record<ThreadsErrorCode, number> = {
  t3_unavailable: 503,
  not_found: 404,
  unknown_model: 400,
  unknown_effort: 400,
  invalid_answers: 400,
  invalid_attachment: 400,
  no_longer_waits: 409,
};

/** A long prompt, pasted text included. */
const MAX_TEXT_BYTES = 256 * 1024;

/** The largest picture T3 takes. */
const MAX_IMAGE_BYTES = 10 * 1024 * 1024;

/** Keeps a stream open through proxies, and notices a revoked device. */
const HEARTBEAT_MS = 15_000;

/** Answers the request when it is one of these routes; false otherwise. */
export async function answerThreadRoute(
  request: IncomingMessage,
  response: ServerResponse,
  threads: Threads,
  isRevoked: () => Promise<boolean>,
): Promise<boolean> {
  const url = new URL(request.url ?? "/", "http://companion");
  const [, collection, id = "", action = "", itemId = ""] = url.pathname
    .split("/")
    .map(decodeURIComponent);
  const query = (name: string) => url.searchParams.get(name);
  const path = [collection, id && ":id", action, itemId && ":id"].filter(Boolean).join("/");
  try {
    switch (`${request.method} ${path}`) {
      case "GET events":
        await stream(response, isRevoked, async (watcher) => threads.watch(watcher));
        return true;
      case "GET models":
        sendJson(response, 200, await threads.models());
        return true;
      case "GET threads":
        sendJson(response, 200, threads.list(query("q") ?? "", query("before")));
        return true;
      case "POST threads": {
        const body = await readJson(request, MAX_TEXT_BYTES);
        const commandId = body?.commandId ?? null;
        const attachments = body?.attachments ?? [];
        if (
          !isCommandId(commandId) ||
          !isAttachments(attachments) ||
          !isContent(body?.text, attachments) ||
          typeof body.projectId !== "string" ||
          !isModel(body.model)
        ) {
          return refuse(response, "invalid_thread");
        }
        const { projectId, text, model } = body;
        const thread = { commandId, projectId, text, attachments, model };
        sendJson(response, 201, await threads.start(thread));
        return true;
      }
      case "GET threads/:id/events":
        await stream(response, isRevoked, (watcher) => threads.open(id, watcher));
        return true;
      case "GET threads/:id/messages":
        sendJson(response, 200, await threads.olderMessages(id, query("before") ?? ""));
        return true;
      case "POST threads/:id/messages": {
        const body = await readJson(request, MAX_TEXT_BYTES);
        const commandId = body?.commandId ?? null;
        const attachments = body?.attachments ?? [];
        const decisions = body?.decisions ?? [];
        if (
          !isCommandId(commandId) ||
          !isAttachments(attachments) ||
          !isTexts(decisions) ||
          !isContent(body?.text, attachments) ||
          !(body.mode === "queue" || body.mode === "steer") ||
          !isModel(body.model)
        ) {
          return refuse(response, "invalid_message");
        }
        const { text, mode, model } = body;
        const message = { commandId, text, attachments, mode, model, decisions };
        sendJson(response, 202, await threads.send(id, message));
        return true;
      }
      case "POST threads/:id/stop":
        await threads.stop(id);
        return done(response);
      case "POST threads/:id/settle":
        await threads.settle(id);
        return done(response);
      case "POST threads/:id/requests/:id": {
        const body = await readJson(request, MAX_TEXT_BYTES);
        const attachments = body?.attachments ?? {};
        if (body?.decision === "accept" || body?.decision === "decline") {
          await threads.decide(id, itemId, body.decision);
        } else if (isAnswers(body?.answers) && isAttachmentsByQuestion(attachments)) {
          await threads.answer(id, itemId, body.answers, attachments);
        } else {
          return refuse(response, "invalid_answers");
        }
        return done(response);
      }
      case "GET threads/:id/image": {
        const attachment = query("attachment");
        sendImage(
          response,
          attachment === null
            ? await threads.image(id, query("path") ?? "")
            : await threads.attachedImage(attachment),
        );
        return true;
      }
      case "POST attachments": {
        const contentType = "image/jpeg";
        if (request.headers["content-type"] !== contentType) {
          return refuse(response, "invalid_attachment");
        }
        const bytes = await readBody(request, MAX_IMAGE_BYTES);
        if (bytes === null) {
          sendJson(response, 413, { error: "too_large" });
          return true;
        }
        const name = query("name") ?? "photo.jpg";
        sendJson(response, 201, await threads.attach(name, { contentType, bytes }));
        return true;
      }
      case "DELETE attachments/:id":
        await threads.detach(id);
        return done(response);
      default:
        return false;
    }
  } catch (error) {
    if (!(error instanceof ThreadsError)) throw error;
    sendJson(response, STATUS[error.code], { error: error.code });
    return true;
  }
}

/** Sends the events `start` gives, until the app leaves, they end, or the device is revoked. */
async function stream<Event extends { event: string; data: unknown }>(
  response: ServerResponse,
  isRevoked: () => Promise<boolean>,
  start: (watcher: ThreadWatcher<Event>) => Promise<() => void>,
) {
  response.setHeader("content-type", "text/event-stream");
  response.setHeader("cache-control", "no-store");
  const stop = await start({
    send: ({ event, data }) => {
      response.write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);
    },
    end: () => response.end(),
  });
  // The app may have left meanwhile, or T3 dropped the stream.
  if (response.destroyed || response.writableEnded) return stop();
  // iOS says nothing of the response before the first byte of its body.
  response.write(":\n\n");
  const heartbeat = setInterval(() => {
    isRevoked().then(
      (revoked) => (revoked ? response.end() : response.write(":\n\n")),
      () => response.end(),
    );
  }, HEARTBEAT_MS);
  response.once("close", () => {
    clearInterval(heartbeat);
    stop();
  });
}

function sendImage(response: ServerResponse, { contentType, bytes }: ImageFile) {
  response.writeHead(200, {
    "content-type": contentType,
    "cache-control": "private, max-age=86400",
  });
  response.end(bytes);
}

function done(response: ServerResponse): true {
  response.writeHead(204);
  response.end();
  return true;
}

function refuse(response: ServerResponse, error: string): true {
  sendJson(response, 400, { error });
  return true;
}

function isText(value: unknown): value is string {
  return typeof value === "string" && value.trim() !== "";
}

/** What the user writes, words or pictures. */
function isContent(text: unknown, attachments: Attachment[]): text is string {
  return isText(text) || (typeof text === "string" && attachments.length > 0);
}

function isAttachments(value: unknown): value is Attachment[] {
  return (
    Array.isArray(value) &&
    value.every((each) => {
      const { type, id, name, mimeType, sizeBytes } = Object(each);
      return (
        type === "image" &&
        typeof id === "string" &&
        typeof name === "string" &&
        typeof mimeType === "string" &&
        typeof sizeBytes === "number"
      );
    })
  );
}

function isAttachmentsByQuestion(value: unknown): value is Record<string, Attachment[]> {
  return typeof value === "object" && value !== null && Object.values(value).every(isAttachments);
}

function isCommandId(value: unknown): value is string | null {
  return value === null || isText(value);
}

export function isModel(value: unknown): value is ModelChoice | null {
  if (value === null) return true;
  const { instanceId, model, effort } = Object(value);
  return (
    typeof instanceId === "string" &&
    typeof model === "string" &&
    (effort === null || typeof effort === "string")
  );
}

function isAnswers(value: unknown): value is Record<string, string[]> {
  return typeof value === "object" && value !== null && Object.values(value).every(isTexts);
}

function isTexts(value: unknown): value is string[] {
  return Array.isArray(value) && value.every((text) => typeof text === "string");
}
