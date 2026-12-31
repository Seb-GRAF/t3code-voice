// VoiceEngine adapter for Codex's realtime voice, on the ChatGPT login of the user the
// companion runs as: its minutes draw from the plan's quota, not from the API key (#56).
//
// Each session runs its own `codex app-server`. The adapter starts an ephemeral Codex
// thread whose only tools are the companion's, as Codex dynamic tools. It then starts a
// realtime session on that thread over WebRTC with the iPhone's SDP offer. The voice model can
// only hand requests to the Codex thread; the thread calls the companion's tools
// (`item/tool/call`), and the voice model is told to say its final answer.

import { quoted } from "../../core/voiceConversation.ts";
import type { ImageFile } from "../../ports/t3Backend.ts";
import {
  type VoiceEngine,
  VoiceEngineError,
  type VoiceEvent,
  type VoiceSession,
  type VoiceSessionRequest,
} from "../../ports/voiceEngine.ts";
import {
  ANSWER_TIMEOUT_MS,
  type CodexAppServerOptions,
  type CodexRpc,
  startPinnedCodex,
  type WireJson,
  withTimeout,
} from "./codexRpc.ts";

export interface CodexLiveEngineOptions extends CodexAppServerOptions {
  /** The Codex model of the thread, e.g. "gpt-6.1-terra". */
  threadModel: string;
  /** The thread's reasoning effort, e.g. "low". */
  threadReasoningEffort: string;
}

/** OpenAI may take this long to answer the offer (spec #15, `POST /sessions`). */
const SDP_ANSWER_TIMEOUT_MS = 15_000;

/**
 * No event of the voice engine stops a voice. Asked to stop, the voice model says 1 to 3 s more
 * (real calls, 2026-12-30). A text it gets meanwhile would follow the answer that was cut without
 * a gap, and the phone, which plays nothing of that answer, would not hear where the text starts.
 */
const STOP_MS = 3_000;

/**
 * The voice model can hand a phrase over before its last words, and never says them later: Codex
 * gets "Dis à l'agent de". In real calls (2026-12-30) these words came 0.7 s after at most. What
 * the user added after a pause, or a passer-by said, came 1.2 s after at least.
 */
const PHRASE_END_MS = 1_000;

/** Silence after which this end leaves: Codex can answer 1.9 s after the hand-over. */
const PHRASE_END_SILENCE_MS = 500;

const RESUMED =
  "Le réseau a coupé l'appel, et il reprend ici. Tout ce que l'utilisateur a demandé avant est déjà " +
  "traité : n'en refais rien, et attends qu'il parle. Il a pu ne pas entendre ta dernière phrase.";

export class CodexLiveEngine implements VoiceEngine {
  readonly model = "gpt-live-1-codex";
  readonly billing = "plan_quota";
  /** No money leaves: the minutes draw from the plan's quota. */
  readonly usdPerMinute = 0;
  private readonly options: CodexLiveEngineOptions;

  constructor(options: CodexLiveEngineOptions) {
    this.options = options;
  }

  async openSession(
    request: VoiceSessionRequest,
    onEvent: (event: VoiceEvent) => void,
  ): Promise<VoiceSession> {
    let rpc: CodexRpc;
    try {
      rpc = await startPinnedCodex(this.options);
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      throw new VoiceEngineError(`Codex cannot be used: ${message}.`);
    }
    try {
      const started = await withTimeout(
        this.options.clock,
        ANSWER_TIMEOUT_MS,
        this.startThread(rpc, request),
        "codex did not start the thread in time",
      );
      const threadId = started?.thread?.id;
      if (typeof threadId !== "string") throw new Error("no thread id");
      const session = new CodexLiveSession({ ...this.options, rpc, threadId, onEvent });
      await session.start(request);
      return session;
    } catch (error) {
      rpc.close();
      const message = error instanceof Error ? error.message : String(error);
      throw new VoiceEngineError(`Codex refused the voice session: ${message}.`);
    }
  }

  /**
   * `isolatedDynamicTools` would leave out the user's whole Codex setup, but Codex refuses
   * realtime voice on such a thread: each source of tools is closed by its own setting.
   */
  private async startThread(rpc: CodexRpc, request: VoiceSessionRequest): Promise<WireJson> {
    const { config } = await rpc.request("config/read", {});
    return rpc.request("thread/start", {
      ephemeral: true,
      sandbox: "read-only",
      approvalPolicy: "never",
      environments: [],
      model: this.options.threadModel,
      config: {
        features: {
          shell_tool: false,
          apps: false,
          plugins: false,
          hooks: false,
          goals: false,
          image_generation: false,
        },
        agents: { enabled: false },
        memories: { use_memories: false },
        web_search: "disabled",
        mcp_servers: Object.fromEntries(
          Object.keys(config.mcp_servers).map((name) => [name, { enabled: false }]),
        ),
        // Codex starts the delegated turns itself: the effort is set on the thread.
        model_reasoning_effort: this.options.threadReasoningEffort,
      },
      developerInstructions: request.instructions,
      dynamicTools: request.tools.map((tool) => ({
        type: "function",
        name: tool.name,
        description: tool.description,
        inputSchema: tool.parameters,
      })),
    });
  }
}

interface CodexLiveSessionOptions extends CodexLiveEngineOptions {
  rpc: CodexRpc;
  threadId: string;
  onEvent: (event: VoiceEvent) => void;
}

class CodexLiveSession implements VoiceSession {
  sdpAnswer = "";
  private readonly options: CodexLiveSessionOptions;
  private readonly rpc: CodexRpc;
  private readonly threadId: string;
  /** Tool calls of the Codex thread still waiting for a result, by call id. */
  private readonly pendingCalls = new Map<string, (result: WireJson) => void>();
  /** The last answer worth speaking in each running turn of the thread, by turn id. */
  private readonly answers = new Map<string, string>();
  /** The turns of the thread under way: the user waits for their answer. */
  private readonly turns = new Set<string>();
  /** The state of the tasks that changed during a turn, or null. */
  private heldTasks: string | null = null;
  private resolveSdp: (sdp: string) => void = () => {};
  private rejectSdp: (error: Error) => void = () => {};
  private ended = false;
  /** Clock time by which the voice model said its last word of the answer the user cut. */
  private stopsBy = Number.NEGATIVE_INFINITY;
  /** During a pause, what to say after it. */
  private heldTexts: string[] | null = null;
  /** When the voice model last handed a phrase over, until the end of that phrase was given. */
  private handedAt = Number.NEGATIVE_INFINITY;
  /** The end of that phrase, heard after, until it leaves for Codex. */
  private phraseEnd = "";
  private cancelPhraseEnd = () => {};
  /** Whether openSession returned this session: only then does the core hear it closed. */
  private opened = false;

  constructor(options: CodexLiveSessionOptions) {
    this.options = options;
    this.rpc = options.rpc;
    this.threadId = options.threadId;
    this.rpc.onNotification((method, params) => this.receive(method, params));
    this.rpc.onRequest((method, params, reply) => this.answerRequest(method, params, reply));
    this.rpc.onExit(() => this.end("failed"));
  }

  async start(request: VoiceSessionRequest): Promise<void> {
    const sdp = new Promise<string>((resolve, reject) => {
      this.resolveSdp = resolve;
      this.rejectSdp = reject;
    });
    const realtime = this.rpc.request("thread/realtime/start", {
      threadId: this.threadId,
      outputModality: "audio",
      transport: { type: "webrtc", sdp: request.sdpOffer },
      version: "v3",
      clientManagedHandoffs: true,
      // By default the voice model announces each request it hands over, then says it again.
      delegationAckFiller: false,
      includeStartupContext: false,
      // Replaces Codex's own voice prompt (a coding companion) with ours.
      prompt: request.instructions,
      // Only the voice model gets the state: the Codex thread reads the current one with tools.
      initialItems: [
        ...request.said.map(({ speaker, text }) => ({ role: speaker, text })),
        ...(request.said.length > 0 ? [{ role: "developer", text: RESUMED }] : []),
        { role: "developer", text: request.tasks },
      ],
    });
    // Waiting on both at once: a failure of either one is always handled.
    const [, answer] = await withTimeout(
      this.options.clock,
      SDP_ANSWER_TIMEOUT_MS,
      Promise.all([realtime, sdp]),
      "codex did not answer the voice offer in time",
    );
    this.sdpAnswer = answer;
    this.opened = true;
  }

  /**
   * An instruction rather than `appendSpeech`: before the user spoke, the voice model stays
   * silent on 1 in 4 of those. When the tasks change at the same time, as after a start, it
   * stays silent on 3 in 5, or hands the same request over again.
   */
  speak(text: string): void {
    if (this.heldTexts !== null) {
      this.heldTexts.push(text);
      return;
    }
    const wait = this.stopsBy - this.options.clock.now();
    if (wait > 0) {
      this.options.clock.schedule(wait, () => this.speak(text));
      return;
    }
    this.instruct(
      `Dis maintenant à voix haute, lentement et en articulant, mot pour mot : ${quoted(text)}`,
    );
  }

  /** With something to say instead, it leaves its answer. Told only to be silent, it goes on later. */
  stopSpeaking(): void {
    this.stopsBy = this.options.clock.now() + STOP_MS;
    this.instruct(
      "L'utilisateur vient de couper ta réponse : elle est terminée, abandonne le reste. " +
        "Dis seulement « D'accord. », puis attends qu'il parle.",
    );
  }

  pause(): void {
    this.heldTexts = [];
    this.stopSpeaking();
  }

  resume(): void {
    const texts = this.heldTexts ?? [];
    this.heldTexts = null;
    if (texts.length > 0) this.speak(texts.join(" "));
  }

  /**
   * The voice model tells a state that changes while it waits for an answer, then mixes both:
   * "Pour «Migration», j'ai répondu oui", when the yes went to another task.
   */
  updateTasks(tasks: string): void {
    if (this.turns.size > 0) this.heldTasks = tasks;
    else this.instruct(tasks);
  }

  /**
   * To the Codex thread, which has the tools: the voice model hands over what it hears, but
   * not what is typed to it. The thread's answer is spoken like any other.
   */
  userTyped(text: string): void {
    this.rpc
      .request("turn/start", { threadId: this.threadId, input: [{ type: "text", text }] })
      .catch(() => this.options.onEvent({ type: "request_failed", cause: "other" }));
  }

  private heardUser(text: string) {
    const isEnd = this.options.clock.now() - this.handedAt < PHRASE_END_MS && text.trim() !== "";
    if (this.phraseEnd === "" && !isEnd) return;
    this.phraseEnd += text;
    this.cancelPhraseEnd();
    this.cancelPhraseEnd = this.options.clock.schedule(PHRASE_END_SILENCE_MS, () => {
      this.userTyped(this.phraseEnd.trim());
      this.phraseEnd = "";
      this.handedAt = Number.NEGATIVE_INFINITY;
    });
  }

  private instruct(text: string) {
    if (this.ended) return;
    this.rpc
      .request("thread/realtime/appendText", { threadId: this.threadId, role: "developer", text })
      .catch(() => {});
  }

  resolveToolCall(callId: string, result: unknown, photo?: ImageFile): void {
    const reply = this.pendingCalls.get(callId);
    if (reply === undefined) return;
    this.pendingCalls.delete(callId);
    const contentItems: WireJson[] = [{ type: "inputText", text: quoted(JSON.stringify(result)) }];
    if (photo !== undefined) {
      const base64 = Buffer.from(photo.bytes).toString("base64");
      const imageUrl = `data:${photo.contentType};base64,${base64}`;
      contentItems.push({ type: "inputImage", imageUrl });
    }
    reply({ success: true, contentItems });
  }

  async close(): Promise<void> {
    if (this.ended) return;
    await withTimeout(
      this.options.clock,
      ANSWER_TIMEOUT_MS,
      this.rpc.request("thread/realtime/stop", { threadId: this.threadId }),
      "codex did not stop the session in time",
    ).catch(() => {});
    this.end("closed");
  }

  private end(reason: "closed" | "failed") {
    if (this.ended) return;
    this.ended = true;
    this.cancelPhraseEnd();
    this.rejectSdp(new Error("the codex app-server stopped"));
    this.rpc.close();
    if (this.opened) this.options.onEvent({ type: "closed", reason });
  }

  private answerRequest(method: string, params: WireJson, reply: (result: WireJson) => void) {
    if (method === "item/tool/call" && params?.threadId === this.threadId) {
      const callId = params.callId;
      if (typeof callId !== "string" || typeof params.tool !== "string") {
        return reply({ success: false, contentItems: [] });
      }
      this.pendingCalls.set(callId, reply);
      this.options.onEvent({
        type: "tool_call",
        callId,
        name: params.tool,
        arguments: params.arguments ?? null,
      });
      return;
    }
    // The thread has no shell and no approval to give: anything else is refused.
    reply({ decision: "decline" });
  }

  private receive(method: string, params: WireJson) {
    if (params?.threadId !== this.threadId) return;
    switch (method) {
      case "thread/realtime/sdp":
        if (typeof params.sdp === "string") this.resolveSdp(params.sdp);
        return;
      case "thread/realtime/transcript/delta":
        if (typeof params.delta !== "string" || params.delta === "") return;
        if (params.role === "user") this.heardUser(params.delta);
        this.options.onEvent({
          type: "speech",
          speaker: params.role === "user" ? "user" : "assistant",
          text: params.delta,
        });
        return;
      case "thread/realtime/itemAdded":
        if (params.item?.type === "handoff_request") {
          this.handedAt = this.options.clock.now();
          this.phraseEnd = "";
          this.cancelPhraseEnd();
        }
        return;
      case "turn/started":
        this.turns.add(params.turn.id);
        return;
      case "item/started":
        if (params.item?.type === "userMessage") this.options.onEvent({ type: "request" });
        return;
      case "item/completed": {
        const spoken = speakableAnswer(params.item);
        if (spoken !== undefined && typeof params.turnId === "string") {
          this.answers.set(params.turnId, spoken);
        }
        return;
      }
      case "turn/completed": {
        const turnId = params.turn?.id;
        const answer = this.answers.get(turnId);
        this.answers.delete(turnId);
        this.turns.delete(turnId);
        if (this.turns.size === 0 && this.heldTasks !== null) {
          this.instruct(this.heldTasks);
          this.heldTasks = null;
        }
        if (answer !== undefined) this.speak(answer);
        else if (params.turn?.status === "failed") {
          const cause = causeOf(params.turn.error);
          this.options.onEvent({ type: "request_failed", cause });
        }
        return;
      }
      case "thread/realtime/error":
      case "thread/realtime/closed":
        this.end(method === "thread/realtime/error" ? "failed" : "closed");
        return;
    }
  }
}

function causeOf(error: WireJson): "quota" | "codex_login" | "other" {
  switch (error?.codexErrorInfo) {
    case "usageLimitExceeded":
      return "quota";
    case "unauthorized":
      return "codex_login";
    default:
      return "other";
  }
}

/** The thread's final answer, without its commentary. */
function speakableAnswer(item: WireJson): string | undefined {
  if (item?.type !== "agentMessage" || typeof item.text !== "string") return undefined;
  if (item.phase === "commentary") return undefined;
  const text = item.text.trim();
  // Every non-empty answer is spoken, however long (decided by Thomas in #56).
  if (text === "") return undefined;
  return text;
}
