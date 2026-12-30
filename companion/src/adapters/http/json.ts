import type { IncomingMessage, ServerResponse } from "node:http";

/** The JSON body, or null when it is missing, too big or not JSON. */
// biome-ignore lint/suspicious/noExplicitAny: the caller checks the fields it needs.
export async function readJson(request: IncomingMessage, maxBytes = 4096): Promise<any | null> {
  const body = await readBody(request, maxBytes);
  if (body === null) return null;
  try {
    return JSON.parse(body.toString("utf8"));
  } catch {
    return null;
  }
}

/** The body, or null when it is too big. */
export async function readBody(request: IncomingMessage, maxBytes: number): Promise<Buffer | null> {
  // Refused before it is read: stopping in the middle would close the socket with no answer.
  if (Number(request.headers["content-length"]) > maxBytes) return null;
  const chunks: Buffer[] = [];
  let size = 0;
  for await (const chunk of request) {
    size += chunk.length;
    if (size > maxBytes) return null;
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

export function sendJson(response: ServerResponse, status: number, body: unknown) {
  response.writeHead(status, { "content-type": "application/json" });
  response.end(JSON.stringify(body));
}
