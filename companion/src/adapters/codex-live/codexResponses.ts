// The summarizer's text requests, on the ChatGPT plan instead of the API key: each one is a
// single turn of an ephemeral Codex thread, on a short-lived `codex app-server`.

import {
  type CodexAppServerOptions,
  type CodexRpc,
  startPinnedCodex,
  type WireJson,
  withTimeout,
} from "./codexRpc.ts";

const TURN_TIMEOUT_MS = 30_000;

/** Takes and answers the bodies of OpenAI's Responses API that the summarizer uses. */
export function codexResponses(options: CodexAppServerOptions) {
  return {
    async createResponse(body: WireJson): Promise<{ status: number; body: WireJson }> {
      const rpc = await startPinnedCodex(options);
      try {
        const text = await withTimeout(
          options.clock,
          TURN_TIMEOUT_MS,
          answerOf(rpc, body),
          "codex did not answer the summary in time",
        );
        const message = { type: "message", content: [{ type: "output_text", text }] };
        return { status: 200, body: { output: [message] } };
      } finally {
        rpc.close();
      }
    },
  };
}

async function answerOf(rpc: CodexRpc, body: WireJson): Promise<string> {
  let text = "";
  const completed = new Promise<void>((resolve, reject) => {
    rpc.onExit(() => reject(new Error("the codex app-server stopped")));
    rpc.onNotification((method, params) => {
      if (method === "item/completed" && params.item.type === "agentMessage") {
        text = params.item.text;
      }
      if (method === "turn/completed") resolve();
    });
  });
  const run = async () => {
    const { thread } = await rpc.request("thread/start", {
      ephemeral: true,
      sandbox: "read-only",
      approvalPolicy: "never",
      model: body.model,
      config: { features: { shell_tool: false }, model_reasoning_effort: "low" },
      isolatedDynamicTools: true,
      environments: [],
      baseInstructions: body.instructions,
      developerInstructions: "",
      dynamicTools: [],
    });
    await rpc.request("turn/start", {
      threadId: thread.id,
      input: [{ type: "text", text: body.input }],
      outputSchema: body.text.format.schema,
    });
  };
  await Promise.all([run(), completed]);
  return text;
}
