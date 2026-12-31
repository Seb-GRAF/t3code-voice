// The voice engine: the speech model the iPhone streams audio to (GPT-Live today, the
// Realtime API later). The companion opens the session with the phone's SDP offer and keeps
// a control channel of its own, which carries the tool calls and the announcements.

import type { ImageFile } from "./t3Backend.ts";

/** A tool the voice model may call. `parameters` is a JSON Schema object. */
export interface VoiceTool {
  name: string;
  description: string;
  parameters: Record<string, unknown>;
}

export interface Said {
  speaker: "user" | "assistant";
  text: string;
}

export interface VoiceSessionRequest {
  /** The iPhone's WebRTC SDP offer. */
  sdpOffer: string;
  /** French instructions for the conversation. They hold no secret. */
  instructions: string;
  /** The state of the tasks when the session opens, in French. */
  tasks: string;
  said: Said[];
  tools: VoiceTool[];
}

/**
 * What the engine reports during a session. Arguments of a tool call are the parsed JSON
 * the model sent, or null when it was not valid JSON: the core checks every field.
 */
export type VoiceEvent =
  | { type: "tool_call"; callId: string; name: string; arguments: unknown }
  /**
   * Someone is speaking now. The engine has no "done speaking" event: a silence is the
   * absence of these events for a while. `text` is the next piece of the transcript: the core
   * checks a spoken "oui" with it, and gives the last ones to the session that replaces one whose
   * connection dropped. It stays in memory, never in a log.
   */
  | { type: "speech"; speaker: "user" | "assistant"; text: string }
  /**
   * What the user asked, or added to it, reached the model that calls the tools. Its calls until
   * now did not know of it. Only Codex says so.
   */
  | { type: "request" }
  /**
   * The engine gave up on what the user asked, and says nothing of it. The tools it called before
   * did their work.
   */
  | { type: "request_failed"; cause: "quota" | "codex_login" | "other" }
  /** The session ended, by the companion, the phone or the engine. Sent once. */
  | { type: "closed"; reason: "closed" | "failed" };

export interface VoiceSession {
  /** The SDP answer the iPhone applies to its peer connection. */
  readonly sdpAnswer: string;
  /** Says `text` to the user now, outside of any tool call. */
  speak(text: string): void;
  /** The user cut the assistant: what is left of its answer must not be said. */
  stopSpeaking(): void;
  /** A phone call took the sound of the phone: the answer stops, and the next ones wait for `resume`. */
  pause(): void;
  resume(): void;
  /** The user typed `text` instead of saying it: the assistant answers aloud. */
  userTyped(text: string): void;
  /** Replaces what the voice model knows of the tasks, without a word to the user. */
  updateTasks(tasks: string): void;
  /**
   * Sends the result of a tool call back to the model, with a picture to look at when there is
   * one. `result` must be JSON-serializable.
   */
  resolveToolCall(callId: string, result: unknown, photo?: ImageFile): void;
  /** Ends the session at the engine, which stops billing it. */
  close(): Promise<void>;
}

/**
 * Who pays for the minutes: the OpenAI API key in dollars, or the quota of a ChatGPT plan
 * (no money leaves, and the daily dollar budget does not count them).
 */
export type VoiceBilling = "usd" | "plan_quota";

export interface VoiceEngine {
  /** The model sessions run on, for the usage records. */
  readonly model: string;
  readonly billing: VoiceBilling;
  /** What one minute of open session costs, in US dollars, silence included. 0 on a plan. */
  readonly usdPerMinute: number;
  /** Throws VoiceEngineError when the engine refuses or cannot be reached. */
  openSession(
    request: VoiceSessionRequest,
    onEvent: (event: VoiceEvent) => void,
  ): Promise<VoiceSession>;
}

/** The engine could not open a session. The message holds no secret and no audio or text. */
export class VoiceEngineError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "VoiceEngineError";
  }
}
