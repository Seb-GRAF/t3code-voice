// The HTTP API as `t3-voice serve` starts it.

import type { AccountVoices } from "./accountVoices.ts";
import type { PushAddress } from "./deviceAuth.ts";
import type { CodexProblem } from "./planQuota.ts";
import type { AgentRequest, AttachedImage, Attachment, ImageFile } from "./t3Backend.ts";

export interface ApiServerOptions {
  host: string;
  port: number;
  /** Header a local proxy sets to the caller's IP, e.g. "cf-connecting-ip". */
  clientIpHeader?: string;
  /** What GET /activity answers, or null while the companion is not connected to T3. */
  activity(): Activity | null;
  voiceSessions: VoiceSessions;
  threads: Threads;
  /** What is left of the ChatGPT plan calls draw from, or null when it cannot be read. */
  planQuota(): Promise<PlanLeft | null>;
  accountVoices: AccountVoices;
  isRevoked(deviceId: string): Promise<boolean>;
  savePushAddress(deviceId: string, address: PushAddress): Promise<void>;
  /** Sends no notification before `until`. A date that is over ends the pause. */
  pauseAlerts(deviceId: string, until: Date): Promise<void>;
}

export interface RunningApiServer {
  url: string;
  close(): Promise<void>;
}

/** In whole percents. A window the plan does not have is null. */
export interface PlanLeft {
  fiveHourPercentLeft: number | null;
  weekPercentLeft: number | null;
  /** Under this share, no call opens. Null when calls then use the OpenAI key. */
  callsStopUnder: number | null;
}

/** The small task list the app shows. */
export interface Activity {
  running: ActivityItem[];
  finished: ActivityItem[];
}

export type ActivityState =
  | "running"
  | "waiting_for_input"
  | "waiting_for_approval"
  | "completed"
  | "failed";

export interface ActivityItem {
  threadId: string;
  title: string;
  /** The project's title, or null when T3 did not send the project. */
  project: string | null;
  state: ActivityState;
  /** ISO date of the thread's last change. */
  updatedAt: string;
}

/** Voice sessions, as the HTTP API opens and ends them for a paired device. */
export interface VoiceSessions {
  /**
   * Opens a session for the device with its SDP offer. A session the device still has open
   * is closed first: a device has one session at most.
   */
  open(deviceId: string, request: OpenSessionRequest): Promise<OpenSessionResult>;
  /** Ends the device's session. False when the device has no session with this id. */
  close(deviceId: string, sessionId: string): Promise<boolean>;
  /** Why this session of the device ended, or null when the user or a limit ended it. */
  problemOf(deviceId: string, sessionId: string): CallProblem | null;
  /** An event from the app about its session. False when the device has no session with this id. */
  handleEvent(deviceId: string, sessionId: string, event: SessionEvent): boolean;
  /**
   * The phone hears the voice engine again, in this new session, after it heard nothing for
   * `lostSeconds`. False when the device has no session with this id.
   */
  handleReconnected(deviceId: string, sessionId: string, lostSeconds: number): boolean;
  handleRecovered(deviceId: string, sessionId: string, lostSeconds: number): boolean;
  /** The user types to the assistant. False when the device has no session with this id. */
  handleText(deviceId: string, sessionId: string, text: string): boolean;
  /** What the user chose in the app. False when the device has no session with this id. */
  setPreferences(deviceId: string, sessionId: string, preferences: CallPreferences): boolean;
}

/** The app's settings a session follows. */
export interface CallPreferences {
  /** Whether a completed task is announced. What waits for the user and failures always are. */
  announceFinished: boolean;
  /** The model of the tasks they start without naming one; null for each project's own. */
  newThreadModel: ModelChoice | null;
}

/**
 * "connected": the phone hears the voice engine from now on. "mute": the app turned its
 * microphone off (the user, the AirPods, or the AirPods removed). "cut": the user cut the
 * assistant, and the app plays nothing more of its answer. "paused": a phone call, an alarm or
 * Siri took the sound of the phone. "resumed": the phone has it again.
 */
export type SessionEvent = "connected" | "mute" | "unmute" | "cut" | "paused" | "resumed";

export interface OpenSessionRequest {
  /** The iPhone's WebRTC SDP offer. */
  sdpOffer: string;
  /** The device's IANA time zone ("Europe/Paris"), for "today"; null for the server's own. */
  timeZone: string | null;
  resumes?: boolean;
}

/**
 * Why the companion opens no session, or ended one the user did not end, for the app to say what
 * they can do. `stopping` is `serve` that stops, `engine_closed` the voice engine that ended the
 * session by itself.
 */
export interface CallProblem {
  reason: "quota" | CodexProblem | "stopping" | "engine_closed";
  /** When enough of the plan's quota is back (ISO date), or null when it is not known. */
  backAt: string | null;
}

export type OpenSessionResult =
  | { status: "opened"; sessionId: string; sdpAnswer: string }
  /** No engine can be used now. */
  | { status: "unavailable"; problem: CallProblem }
  /** The engine refused or could not be reached. */
  | { status: "failed" }
  /** Today's voice sessions already cost the daily budget. */
  | { status: "budget_reached" };

/**
 * T3's threads, as the app lists, reads and drives them. Every method throws a
 * ThreadsError when it cannot do what it is asked.
 */
export interface Threads {
  /** The latest threads, newest first, without archived ones and sub-agents. */
  list(search: string, before: string | null): ThreadList;
  /** Sends what changes in the list, until the returned function is called. */
  watch(watcher: ThreadWatcher<ThreadListEvent>): () => void;
  /** Sends a snapshot of one thread, then what changes in it, until the returned function is called. */
  open(threadId: string, watcher: ThreadWatcher<OpenThreadEvent>): Promise<() => void>;
  olderMessages(threadId: string, before: string): Promise<MessagePage>;
  send(threadId: string, message: NewMessage): Promise<{ messageId: string }>;
  start(thread: NewThread): Promise<{ threadId: string }>;
  stop(threadId: string): Promise<void>;
  /** The user is done with the thread. */
  settle(threadId: string): Promise<void>;
  /** The user's answers to the thread's questions and their pictures, by question id. */
  answer(
    threadId: string,
    requestId: string,
    answers: Record<string, string[]>,
    attachments: Record<string, Attachment[]>,
  ): Promise<void>;
  decide(threadId: string, requestId: string, decision: "accept" | "decline"): Promise<void>;
  models(): Promise<ModelList>;
  /** A picture a message shows: the `source` of its Markdown image. */
  image(threadId: string, source: string): Promise<ImageFile>;
  attachedImage(id: string): Promise<ImageFile>;
  /** Takes a picture for a message, a new thread or an answer to come. */
  attach(name: string, image: ImageFile): Promise<Attachment>;
  /** The user took the picture out of what they write. */
  detach(id: string): Promise<void>;
}

export type ThreadsErrorCode =
  | "t3_unavailable"
  | "not_found"
  | "unknown_model"
  | "unknown_effort"
  | "invalid_answers"
  | "invalid_attachment"
  | "no_longer_waits";

export class ThreadsError extends Error {
  readonly code: ThreadsErrorCode;

  constructor(code: ThreadsErrorCode) {
    super(code);
    this.name = "ThreadsError";
    this.code = code;
  }
}

export interface ThreadWatcher<Event> {
  send(event: Event): void;
  /** Nothing more comes: the app must read again. */
  end(): void;
}

export interface ThreadList {
  threads: ThreadItem[];
  /** Pass it as `before` to list the threads older than these; null when none are left. */
  older: string | null;
}

export interface ThreadItem {
  id: string;
  title: string;
  project: { id: string; title: string } | null;
  /** "idle": no run yet, a stopped one, or a result the user dismissed. */
  state: ActivityState | "idle";
  updatedAt: string;
  model: ModelChoice;
  branch: string | null;
  /** The questions the agent left to the user, in French. */
  decisions: string[];
  /** The first question of the request the thread waits for, once T3 gave it, or null. */
  asks: string | null;
  /** Why the last run failed, or null. */
  error: string | null;
  /** The subagents at work for it, at any depth, the first started first. */
  agents: Subagent[];
  /** A subagent that Claude or Codex runs itself: it takes no message, only its parent does. */
  readOnly: boolean;
}

export interface Subagent {
  /** A thread id: the app opens a subagent like a thread. */
  id: string;
  /** Another subagent of the list, or the thread itself. */
  parentId: string;
  title: string;
  state: ThreadItem["state"];
  model: ModelChoice;
  startedAt: string | null;
  /** See `ThreadItem.readOnly`. */
  readOnly: boolean;
}

/** `effort` is one of the model's levels, or null for its default. */
export interface ModelChoice {
  instanceId: string;
  model: string;
  effort: string | null;
}

export interface ThreadListEvents {
  thread: ThreadItem;
  removed: { id: string };
  focus: { threadId: string; reason: FocusReason };
}

/** What the assistant just did with the thread: it started it, wrote to it, answered it, or talks about it. */
export type FocusReason = "launched" | "message_sent" | "answered" | "announced" | "asked";

export interface OpenThreadEvents {
  snapshot: MessagePage & {
    thread: ThreadItem;
    request: PendingAgentRequest | null;
    doing: string | null;
  };
  message: Message;
  thread: ThreadItem;
  request: { request: PendingAgentRequest | null };
  /** What the agent does now, in a few French words, or null when it does not work. */
  doing: { doing: string | null };
}

type EventOf<Events> = {
  [Name in keyof Events]: { event: Name; data: Events[Name] };
}[keyof Events];
export type ThreadListEvent = EventOf<ThreadListEvents>;
export type OpenThreadEvent = EventOf<OpenThreadEvents>;

/** Some messages, oldest first. */
export interface MessagePage {
  messages: Message[];
  older: string | null;
}

export interface Message {
  id: string;
  role: "user" | "assistant";
  /** Markdown, as the agent wrote it. */
  text: string;
  createdAt: string;
  streaming: boolean;
  attachments: AttachedImage[];
}

/** "answer_in_t3": a secret or a sign-in, which only T3 can take. */
export type PendingAgentRequest = { id: string } & (AgentRequest | { type: "answer_in_t3" });

export interface NewMessage {
  /** Chosen by the app, or null: the same one sent again gives the same answer and sends nothing more. */
  commandId: string | null;
  /** Empty when the pictures say it all. */
  text: string;
  attachments: Attachment[];
  mode: "queue" | "steer";
  /** The thread's model from this message on; null keeps its own. */
  model: ModelChoice | null;
  /** The thread's open decisions that the text answers: when one no longer waits, nothing is sent. */
  decisions: string[];
}

export interface NewThread {
  /** See `NewMessage.commandId`. */
  commandId: string | null;
  projectId: string;
  text: string;
  attachments: Attachment[];
  /** Null for the project's own. */
  model: ModelChoice | null;
}

export interface ModelList {
  agents: Array<{
    instanceId: string;
    driver: string;
    name: string;
    models: Array<{
      model: string;
      name: string;
      /** A newer version of it exists: the app shows it on demand. */
      older: boolean;
      efforts: Array<{ value: string; label: string }>;
      defaultEffort: string | null;
    }>;
  }>;
  /** The most recently used first. */
  projects: Array<{ id: string; title: string; defaultModel: ModelChoice | null }>;
  defaultModel: ModelChoice | null;
}
