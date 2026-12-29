import type { IncomingMessage, ServerResponse } from "node:http";

/** The JSON body, or null when it is missing, too big or not JSON. */
// biome-ignore lint/suspicious/noExplicitAny: the caller checks the fields it needs.
export async function readJson(request: IncomingMessage, maxBytes = 4096): Promise<any | null> {
  const chunks: Buffer[] = [];
  let size = 0;
  for await (const chunk of request) {
    size += chunk.length;
    if (size > maxBytes) return null;
    chunks.push(chunk);
  }
  try {
    return JSON.parse(Buffer.concat(chunks).toString("utf8"));
  } catch {
    return null;
  }
}

export function sendJson(response: ServerResponse, status: number, body: unknown) {
  response.writeHead(status, { "content-type": "application/json" });
  response.end(JSON.stringify(body));
}
