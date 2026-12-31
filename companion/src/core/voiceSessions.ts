// Voice sessions: opens one per device with the voice engine and answers the tools the voice
// model calls, from the companion's view of T3. A session stops by itself after a silence or
// once the day's sessions cost the daily budget, and records what it cost.

import type {
  ActivityItem,
  CallPreferences,
  CallProblem,
  ModelChoice,
  OpenSessionRequest,
  OpenSessionResult,
  SessionEvent,
  VoiceSessions,
} from "../ports/apiServer.ts";
import type { Clock } from "../ports/clock.ts";
import type { SessionLimits } from "../ports/configStore.ts";
import { type PlanQuota, PlanQuotaError } from "../ports/planQuota.ts";
import type { TaskRegistry, UsageRecord } from "../ports/taskRegistry.ts";
import type { Said, VoiceEngine, VoiceEvent, VoiceSession } from "../ports/voiceEngine.ts";
import { allActivity, finishedSince24Hours, resultOf } from "./activity.ts";
import type { AnnouncementQueue } from "./announcementQueue.ts";
import { awarenessOf } from "./awareness.ts";
import { withTimeout } from "./clock.ts";
import { Confirmations } from "./confirmations.ts";
import { planQuotaRefusal } from "./engineChoice.ts";
import { errorKind, randomSecret, scrubSecrets } from "./secrets.ts";
import type { ShellState } from "./shellState.ts";
import { briefing, tasksState } from "./tasksState.ts";
import { VOICE_TOOLS, voiceInstructions } from "./voiceConversation.ts";
import {
  ResultWithPhoto,
  type ToolOutcome,
  type ToolResult,
  type Undo,
  type VoiceTasks,
} from "./voiceTasks.ts";

/** A voice engine that draws from a plan's quota instead of the API key (#56). */
export interface PlanVoice {
  engine: VoiceEngine;
  quota: PlanQuota;
  /** Below this share of the quota left (0 to 100), sessions open on the API engine. */
  minPercentLeft: number;
}

export interface VoiceSessionManagerOptions {
  /**
   * The engine billed to the OpenAI API key. Null when no key is set up: sessions then
   * open on the plan engine only, and answer "unavailable" when it cannot be used.
   */
  engine: VoiceEngine | null;
  /** Tried first when a session opens, while enough of its quota is left. */
  plan?: PlanVoice;
  /** The current T3 state, or null while the companion is not connected to T3. */
  shell(): ShellState | null;
  /** The tools that start and steer T3 tasks. */
  tasks: VoiceTasks;
  /** Speaks the news of followed tasks in the open sessions. */
  announcements: AnnouncementQueue;
  /** The followed tasks, which make a silence last longer, and the usage records. */
  registry: TaskRegistry;
  limits: SessionLimits;
  /** IANA time zone whose calendar day the daily budget counts; the server's by default. */
  budgetTimeZone?: string;
  /**
   * Whether the device was revoked (`t3-voice devices revoke` runs in another process).
   * A device that is not paired counts as revoked. A failure counts as revoked too.
   */
  isRevoked(deviceId: string): Promise<boolean>;
  /** When T3 stops accepting the companion's token (ISO date), or null when it did not say. */
  t3AccessEndsAt?(): Promise<string | null>;
  clock: Clock;
  /** Operational lines only: never audio, transcripts, prompts or tool results. */
  log(line: string): void;
}

/** The last start or message of a device, which "non, arrête" can take back. */
interface LastAction {
  undo: Undo;
  result: ToolResult;
  /** Clock time it was done. */
  at: number;
  /** Until when it can be taken back (clock time). */
  until: number;
}

interface ActiveSession {
  id: string;
  deviceId: string;
  engine: VoiceEngine;
  engineSession: VoiceSession;
  /** The state of the tasks the voice model was last given. */
  toldTasks: string;
  /** IANA time zone of the device. */
  timeZone: string;
  /** Clock time when the engine answered. */
  openedAt: number;
  /** The budget's calendar day the session opened on: its whole cost counts on that day. */
  day: string;
  /** Clock time the usage was last saved. */
  usageSavedAt: number;
  /** Clock time of the last activity: user speech, a tool call, an announcement or unmuting. */
  lastActivityAt: number;
  said: Said[];
  resumes: boolean;
  /** Whether the app says its microphone is off: the silence warning then says how to go on. */
  muted: boolean;
  /** Clock time of the user's last words, said or typed. */
  lastWordsAt: number;
  /** Clock time the user's last request reached the tools, or null when the engine never says it. */
  requestedAt: number | null;
  /** Ends the wait of each action held until the user is done: whether they asked for more. */
  held: Set<(askedMore: boolean) => void>;
  /** Clock time of the "je coupe dans 30 secondes" warning, or null since the last activity. */
  idleWarnedAt: number | null;
  /** Whether the session already heard the 80 % warning. */
  budgetWarned: boolean;
  /** Whether the phone heard the voice engine. */
  connected: boolean;
  /** Whether the user spoke, typed, cut the assistant or pressed End: they heard the first words. */
  reacted: boolean;
  /** Set once the session said it stops: it closes after the goodbye. */
  stopping: boolean;
  /** Why it ends, when the user did not end it. */
  problem: CallProblem | null;
  /** Cancels the close that end_session scheduled, if any. */
  cancelEnd?: () => void;
  /** Cancels the close of a session whose phone lost the sound, if any. */
  cancelPause?: () => void;
  /** The question the user must answer "oui" to, before a risky action runs. */
  confirmations: Confirmations;
  /** The user's model for the tasks they start, or null for the project's own. */
  newThreadModel: ModelChoice | null;
}

/** How often open sessions are checked for a revoked device, when no tool is called. */
const REVOCATION_CHECK_MS = 30_000;

/** Tasks per tool answer: a longer list is too long to listen to. */
const SPOKEN_TASKS = 10;

/** Time the model gets to say goodbye after end_session, before the session closes. */
const GOODBYE_MS = 5_000;

/**
 * How long a session waits for a phone that lost the sound, before the news leaves as alerts. The
 * app gives up its call after 20 s, but iOS can suspend it sooner.
 */
const PAUSE_MS = 30_000;

/** How long "non, arrête" can still cancel a start or a message after its read-back. */
const CANCEL_WINDOW_MS = 60_000;

/**
 * With the microphone open, an action waits this long for the user to go on. Real calls
 * (2026-12-30): after a pause of 3 to 4 s in a request, their next words came 1.1 s after the
 * call of the tool at most.
 */
const GO_ON_MS = 1_900;

/** After this silence, the user said all they wanted: a pause of 4 s is heard as 4.8 s. */
const DONE_MS = 5_000;

const UNFINISHED = {
  status: "not_sent",
  why: "The user went on speaking. Call this tool again, once, with everything they asked.",
};

const NOTHING_ASKED = {
  status: "not_sent",
  why: "The user asked nothing since the call is back. Their earlier requests are already done: do nothing, say nothing.",
};

const MINUTE_MS = 60_000;
const DAY_MS = 24 * 60 * MINUTE_MS;

/** How often open sessions are checked for a silence and for the budget. */
const LIMIT_CHECK_MS = 5_000;

/** How often an open session saves its usage, so a crash loses little of it. */
const USAGE_SAVE_MS = 60_000;

/** The warning comes this long before a silence stops the session (decided by Thomas in #24). */
const IDLE_WARNING_MS = 30_000;

/** Share of the daily budget at which the assistant warns once per session. */
const BUDGET_WARNING_SHARE = 0.8;

/** T3 gives a question in a few milliseconds. A slower T3 must not hold the first words. */
const READ_REQUEST_MS = 500;

/** More news than this after a drop would be a long speech: only the last one is told. */
const MISSED_NEWS_MAX = 2;

const SAID_MAX = 30;

/** A request takes less than this, from the user's words to its answer. */
const REQUEST_MS = 60_000;

/** From this many days before the end of the access to T3, the first call of each day says it. */
const ACCESS_WARNING_DAYS = 7;

const IDLE_WARNING = "Je n'entends plus rien : je coupe dans 30 secondes si tu ne dis rien.";
const MUTED_IDLE_WARNING =
  "Ton micro est fermé depuis un moment : je coupe dans 30 secondes. Appuie pour continuer.";
const RECONNECTED = "Me revoilà !";
const RECONNECTED_WITHOUT_MEMORY = "Me revoilà ! J'ai perdu le fil de la discussion.";
const T3_AWAY = "Salut ! T3 ne répond pas pour l'instant : je ne connais pas l'état des tâches.";
const IDLE_STOP = "Je coupe la conversation. Relance-moi quand tu veux.";
const BUDGET_WARNING = "Attention : tu as utilisé 80 % du budget voix du jour.";
const SERVICE_STOP = "T3 Voice s'arrête. Rappelle dans une minute.";
const REQUEST_FAILED = {
  quota: "Je n'ai plus de quota pour finir.",
  codex_login: "Codex est déconnecté, je ne peux pas finir.",
  other: "Codex n'a pas répondu, je n'ai pas pu finir.",
};
const ENGINE_CLOSED: CallProblem = { reason: "engine_closed", backAt: null };
const BUDGET_STOP = "Le budget voix du jour est atteint : je coupe la conversation.";

export class VoiceSessionManager implements VoiceSessions {
  private readonly options: VoiceSessionManagerOptions;
  /** The open session of each device, by device id. */
  private readonly byDevice = new Map<string, ActiveSession>();
  /** Per device, the open or close in progress: they run one at a time. */
  private readonly queues = new Map<string, Promise<unknown>>();
  /** The last session that ended, by device id. */
  private readonly ended = new Map<string, ActiveSession>();
  /** By device id: it outlives a session whose connection dropped. */
  private readonly lastActions = new Map<string, LastAction>();
  /** Set by closeAll: the companion is stopping, so no session opens any more. */
  private stopping = false;
  private cancelRevocationCheck: (() => void) | null = null;
  private cancelLimitCheck: (() => void) | null = null;
  /** Whether a task ran when T3 was last reachable: kept while T3 is away. */
  private taskRanWhenLastSeen = false;
  /** When the last conversation the user heard ended (ISO date), or null before the first one. */
  private lastEndedAt: string | null = null;
  /** The last day the user was told that the access to T3 ends soon. */
  private accessWarnedOn: string | null = null;

  constructor(options: VoiceSessionManagerOptions) {
    this.options = options;
  }

  open(deviceId: string, request: OpenSessionRequest): Promise<OpenSessionResult> {
    return this.inTurn(deviceId, () => this.openNow(deviceId, request));
  }

  close(deviceId: string, sessionId: string): Promise<boolean> {
    const session = this.sessionOf(deviceId, sessionId);
    // The app also closes a call that never connected.
    if (session?.connected) this.userReacted(session);
    return this.closeSession(deviceId, sessionId);
  }

  private closeSession(deviceId: string, sessionId: string): Promise<boolean> {
    return this.inTurn(deviceId, async () => {
      const session = this.byDevice.get(deviceId);
      if (session === undefined || session.id !== sessionId) return false;
      await this.end(session);
      return true;
    });
  }

  handleEvent(deviceId: string, sessionId: string, event: SessionEvent): boolean {
    const session = this.sessionOf(deviceId, sessionId);
    if (session === null) return false;
    if (event === "connected") {
      session.connected = true;
      this.lastActions.delete(deviceId);
      this.options.tasks.callStarted();
      this.sayFirstWords(session);
      return true;
    }
    if (event === "cut") {
      this.userReacted(session);
      session.engineSession.stopSpeaking();
      this.markActivity(session);
      this.options.announcements.userCut(session.id);
      return true;
    }
    if (event === "paused") {
      session.engineSession.pause();
      this.options.announcements.pauseSession(session.id, true);
      session.cancelPause = this.options.clock.schedule(PAUSE_MS, () => {
        this.closeSession(deviceId, sessionId).catch(() => {});
      });
      return true;
    }
    if (event === "resumed") {
      session.cancelPause?.();
      session.engineSession.resume();
      this.options.announcements.pauseSession(session.id, false);
      this.markActivity(session);
      return true;
    }
    session.muted = event === "mute";
    if (session.muted && !goesOn(session)) release(session, false);
    if (event === "unmute") this.markActivity(session);
    return true;
  }

  problemOf(deviceId: string, sessionId: string): CallProblem | null {
    // The phone can see the engine end the session first.
    const open = this.sessionOf(deviceId, sessionId);
    if (open !== null) return problemAtClose(open);
    const ended = this.ended.get(deviceId);
    return ended?.id === sessionId ? ended.problem : null;
  }

  handleReconnected(deviceId: string, sessionId: string, lostSeconds: number): boolean {
    const session = this.sessionOf(deviceId, sessionId);
    if (session === null) return false;
    session.connected = true;
    this.options.log(
      `t3-voice: device ${deviceId} is back in a new session after ${lostSeconds} s without sound.`,
    );
    const back = session.said.length === 0 ? RECONNECTED_WITHOUT_MEMORY : RECONNECTED;
    this.say(session, [back, ...this.newsSince(session, lostSeconds)].join(" "));
    return true;
  }

  handleRecovered(deviceId: string, sessionId: string, lostSeconds: number): boolean {
    const session = this.sessionOf(deviceId, sessionId);
    if (session === null) return false;
    this.options.log(
      `t3-voice: device ${deviceId} is back in the same session after ${lostSeconds} s without sound.`,
    );
    const news = this.newsSince(session, lostSeconds);
    if (news.length > 0) this.say(session, news.join(" "));
    return true;
  }

  private newsSince(session: ActiveSession, lostSeconds: number): string[] {
    const lostAt = this.options.clock.now() - lostSeconds * 1_000;
    const missed = this.options.announcements.toldSince(session.id, lostAt);
    const words: string[] = [];
    // The call can drop before the user hears what was done.
    const last = this.lastActionSince(session.deviceId, lostAt);
    if (last !== null) {
      words.push(`Juste avant, ${doneIn(last)}`);
      last.until = this.options.clock.now() + CANCEL_WINDOW_MS;
    }
    if (missed.length <= MISSED_NEWS_MAX) words.push(...missed);
    else
      words.push(...missed.slice(-1), `Et ${missed.length - 1} autres nouvelles, si tu les veux.`);
    return words;
  }

  /** Typed words count like spoken ones: they can answer a confirmation. */
  handleText(deviceId: string, sessionId: string, text: string): boolean {
    const session = this.sessionOf(deviceId, sessionId);
    if (session === null) return false;
    this.userReacted(session);
    session.lastWordsAt = this.options.clock.now();
    session.engineSession.userTyped(text);
    remember(session, "user", text);
    session.confirmations.heard(text);
    this.markActivity(session);
    this.options.tasks.userSpoke();
    this.options.announcements.userSpoke(session.id);
    this.options.announcements.heardSpeech(session.id);
    return true;
  }

  setPreferences(deviceId: string, sessionId: string, preferences: CallPreferences): boolean {
    const session = this.sessionOf(deviceId, sessionId);
    if (session === null) return false;
    session.newThreadModel = preferences.newThreadModel;
    this.options.announcements.announceFinished(session.id, preferences.announceFinished);
    return true;
  }

  private sessionOf(deviceId: string, sessionId: string): ActiveSession | null {
    const session = this.byDevice.get(deviceId);
    return session?.id === sessionId ? session : null;
  }

  private async sayFirstWords(session: ActiveSession) {
    const { tasks, registry, clock } = this.options;
    const request = await withTimeout(clock, READ_REQUEST_MS, tasks.firstRequest());
    const warning = await this.accessWarning(session.timeZone);
    const shell = this.options.shell();
    const unheard = this.options.announcements.unheardThreads();
    this.say(
      session,
      shell === null
        ? T3_AWAY
        : briefing(shell, registry, this.lastEndedAt, unheard, request, warning),
    );
  }

  private async accessWarning(timeZone: string): Promise<string | null> {
    const endsAt = await this.options.t3AccessEndsAt?.();
    const today = dayIn(timeZone, new Date(this.options.clock.now()));
    if (endsAt == null || this.accessWarnedOn === today) return null;
    const days = (Date.parse(dayIn(timeZone, new Date(endsAt))) - Date.parse(today)) / DAY_MS;
    if (days > ACCESS_WARNING_DAYS) return null;
    this.accessWarnedOn = today;
    const when = new Intl.RelativeTimeFormat("fr", { numeric: "auto" }).format(days, "day");
    return `Je perds l'accès à T3 ${when}. D'ici là, relance t3-voice setup sur ton Mac.`;
  }

  /** Gives the open sessions the state of the tasks when it changed. Call it after each change of T3's state. */
  tasksChanged(): void {
    this.tellTasks();
    this.options.tasks.readNewRequests().then((read) => {
      if (read) this.tellTasks();
    });
  }

  private tellTasks() {
    const tasks = this.tasksState();
    for (const session of this.byDevice.values()) {
      if (session.toldTasks === tasks) continue;
      session.toldTasks = tasks;
      session.engineSession.updateTasks(tasks);
    }
  }

  /** Ends every session, those still opening included: `serve` calls it before it stops. */
  async closeAll(): Promise<void> {
    this.stopping = true;
    this.cancelRevocationCheck?.();
    this.cancelRevocationCheck = null;
    this.cancelLimitCheck?.();
    this.cancelLimitCheck = null;
    await Promise.all([...this.queues.values()]);
    const sessions = [...this.byDevice.values()];
    if (sessions.length === 0) return;
    for (const session of sessions) {
      session.problem = { reason: "stopping", backAt: null };
      this.say(session, SERVICE_STOP);
    }
    await new Promise<void>((resolve) => this.options.clock.schedule(GOODBYE_MS, resolve));
    await Promise.all(
      sessions.map((session) => this.closeSession(session.deviceId, session.id).catch(() => {})),
    );
  }

  private async openNow(deviceId: string, request: OpenSessionRequest): Promise<OpenSessionResult> {
    const { engine: apiEngine, plan } = this.options;
    if ((apiEngine === null && plan === undefined) || this.stopping) {
      return { status: "failed" };
    }
    // One session per device: a new start (after an app crash, say) replaces the old one,
    // which would otherwise keep costing until it ends on its own.
    const previous = this.byDevice.get(deviceId);
    if (previous !== undefined) await this.end(previous);
    const said = request.resumes ? (this.ended.get(deviceId)?.said ?? []) : [];

    const timeZone =
      request.timeZone !== null && isTimeZone(request.timeZone)
        ? request.timeZone
        : serverTimeZone();
    const voiceRequest = {
      sdpOffer: request.sdpOffer,
      instructions: voiceInstructions(this.projectNames()),
      tasks: this.tasksState(),
      said,
      tools: VOICE_TOOLS,
    };
    // Events can only arrive once an engine answered, so `session` is set by then.
    let session: ActiveSession | null = null;
    const onEvent = (event: VoiceEvent) => {
      if (session !== null) this.onEvent(session, event);
    };

    // The engine is picked once, here: an open session stays on its engine.
    let chosen: { engine: VoiceEngine; engineSession: VoiceSession } | null = null;
    const problem = plan === undefined ? null : await this.planProblem(deviceId, plan);
    if (plan !== undefined && problem === null) {
      try {
        chosen = {
          engine: plan.engine,
          engineSession: await plan.engine.openSession(voiceRequest, onEvent),
        };
      } catch (error) {
        this.options.log(
          `t3-voice: the plan engine failed to open a session for device ${deviceId}: ${scrubSecrets(messageOf(error))}`,
        );
      }
    }
    if (chosen === null) {
      if (apiEngine === null) {
        return problem === null ? { status: "failed" } : { status: "unavailable", problem };
      }
      if (this.spentToday() >= this.options.limits.dailyBudgetUsd) {
        this.options.log(
          `t3-voice: the daily voice budget is reached; no session for ${deviceId}.`,
        );
        return { status: "budget_reached" };
      }
      try {
        chosen = {
          engine: apiEngine,
          engineSession: await apiEngine.openSession(voiceRequest, onEvent),
        };
      } catch (error) {
        this.options.log(
          `t3-voice: voice session for device ${deviceId} failed to open: ${scrubSecrets(messageOf(error))}`,
        );
        return { status: "failed" };
      }
    }
    const { engine, engineSession } = chosen;
    const id = randomSecret(16);
    const openedAt = this.options.clock.now();
    const opened: ActiveSession = {
      id,
      deviceId,
      engine,
      engineSession,
      toldTasks: voiceRequest.tasks,
      timeZone,
      openedAt,
      confirmations: new Confirmations(this.options.clock, (open) =>
        this.options.announcements.questionOpen(id, open),
      ),
      day: this.dayOf(openedAt),
      usageSavedAt: openedAt,
      lastActivityAt: openedAt,
      lastWordsAt: Number.NEGATIVE_INFINITY,
      requestedAt: null,
      said: said.map((turn) => ({ ...turn })),
      resumes: said.length > 0,
      held: new Set(),
      // The app starts every session with the microphone closed.
      muted: true,
      idleWarnedAt: null,
      budgetWarned: false,
      connected: false,
      reacted: false,
      stopping: false,
      problem: null,
      newThreadModel: null,
    };
    session = opened;
    this.byDevice.set(deviceId, opened);
    this.options.announcements.openSession(opened.id, {
      // An announcement counts as activity: the silence starts again after it.
      speak: (text, threadIds) => {
        // The decisions it asks came with the summary, not with a change of T3's state.
        this.tasksChanged();
        engineSession.speak(text);
        for (const threadId of threadIds) this.options.tasks.requestTold(threadId);
        this.markActivity(opened);
      },
      timeZone,
    });
    // T3 may have changed while the engine answered.
    this.tasksChanged();
    this.saveUsage(opened);
    this.options.log(`t3-voice: voice session opened for device ${deviceId} on ${engine.model}.`);
    this.watchRevocations();
    this.watchLimits();
    return { status: "opened", sessionId: opened.id, sdpAnswer: engineSession.sdpAnswer };
  }

  private async end(session: ActiveSession) {
    this.forget(session);
    await session.engineSession.close();
  }

  private forget(session: ActiveSession) {
    session.cancelEnd?.();
    session.cancelPause?.();
    // What they asked is done: the next call can tell it, not that it was lost.
    release(session, false);
    this.options.announcements.closeSession(session.id);
    session.confirmations.close();
    // Else the call can have dropped during its first words: the next one tells their news again.
    if (session.reacted) this.lastEndedAt = new Date(this.options.clock.now()).toISOString();
    this.ended.set(session.deviceId, session);
    if (this.byDevice.get(session.deviceId) === session) this.byDevice.delete(session.deviceId);
  }

  /** Why this session cannot open on the plan engine, or null when it can. */
  private async planProblem(deviceId: string, plan: PlanVoice): Promise<CallProblem | null> {
    const refused = (why: string) =>
      this.options.log(`t3-voice: no plan engine for device ${deviceId}: ${why}.`);
    try {
      const refusal = planQuotaRefusal(await plan.quota.read(), plan.minPercentLeft);
      if (refusal === null) return null;
      refused(refusal.why);
      return { reason: "quota", backAt: refusal.backAt };
    } catch (error) {
      refused(`the quota is unreadable: ${scrubSecrets(messageOf(error))}`);
      const reason = error instanceof PlanQuotaError ? error.problem : "codex_silent";
      return { reason, backAt: null };
    }
  }

  /** While a session is open, checks every 30 s that no open session's device was revoked. */
  private watchRevocations() {
    if (this.cancelRevocationCheck !== null || this.stopping || this.byDevice.size === 0) return;
    this.cancelRevocationCheck = this.options.clock.schedule(REVOCATION_CHECK_MS, () => {
      this.cancelRevocationCheck = null;
      this.closeRevoked().finally(() => this.watchRevocations());
    });
  }

  private async closeRevoked() {
    for (const session of [...this.byDevice.values()]) {
      if (await this.revoked(session.deviceId)) await this.closeAsRevoked(session);
    }
  }

  private async revoked(deviceId: string): Promise<boolean> {
    try {
      return await this.options.isRevoked(deviceId);
    } catch {
      // Fail closed: a device list we cannot read must not let a device through.
      return true;
    }
  }

  private async closeAsRevoked(session: ActiveSession) {
    this.options.log(`t3-voice: device ${session.deviceId} is revoked; closing its voice session.`);
    await this.closeSession(session.deviceId, session.id).catch(() => {});
  }

  /** While a session is open, checks every 5 s for a silence and for the daily budget. */
  private watchLimits() {
    if (this.cancelLimitCheck !== null || this.stopping || this.byDevice.size === 0) return;
    this.cancelLimitCheck = this.options.clock.schedule(LIMIT_CHECK_MS, () => {
      this.cancelLimitCheck = null;
      this.checkLimits();
      this.watchLimits();
    });
  }

  private checkLimits() {
    const now = this.options.clock.now();
    const sessions = [...this.byDevice.values()].filter((session) => !session.stopping);
    for (const session of sessions) {
      if (now - session.usageSavedAt >= USAGE_SAVE_MS) this.saveUsage(session);
    }
    const budget = this.options.limits.dailyBudgetUsd;
    const today = this.dayOf(now);
    const silenceLimitMs = this.silenceLimitMs();
    for (const session of sessions) {
      // A session on a plan spends no money: only the silence stops it.
      if (session.engine.billing !== "usd") {
        this.checkSilence(session, silenceLimitMs);
        continue;
      }
      // A session still open after midnight also counts against the day it started on.
      const spent = Math.max(this.spentOn(today), this.spentOn(session.day));
      if (spent >= budget) {
        this.stop(session, BUDGET_STOP, "the daily budget is reached");
        continue;
      }
      if (
        spent >= budget * BUDGET_WARNING_SHARE &&
        !session.budgetWarned &&
        this.options.announcements.isQuiet(session.id)
      ) {
        session.budgetWarned = true;
        this.say(session, BUDGET_WARNING);
      }
      this.checkSilence(session, silenceLimitMs);
    }
  }

  /** Warns 30 s before the limit, and stops only 30 s after the warning. */
  private checkSilence(session: ActiveSession, limitMs: number) {
    const now = this.options.clock.now();
    const silentFor = now - session.lastActivityAt;
    if (silentFor < limitMs - IDLE_WARNING_MS) {
      session.idleWarnedAt = null;
      return;
    }
    if (session.idleWarnedAt === null) {
      session.idleWarnedAt = now;
      this.say(session, session.muted ? MUTED_IDLE_WARNING : IDLE_WARNING);
      return;
    }
    if (silentFor >= limitMs && now - session.idleWarnedAt >= IDLE_WARNING_MS) {
      this.stop(session, IDLE_STOP, "silence");
    }
  }

  /**
   * The longer limit while a task runs. While T3 is away, the last known answer
   * holds (decided by Thomas in #24): a short restart of T3 does not cut a wait.
   */
  private silenceLimitMs(): number {
    const { idleMinutes, idleMinutesWhileTasksRun } = this.options.limits;
    const shell = this.options.shell();
    if (shell !== null) {
      this.taskRanWhenLastSeen = shell
        .topLevelThreads()
        .some((thread) => awarenessOf(thread) === "running");
    }
    return (this.taskRanWhenLastSeen ? idleMinutesWhileTasksRun : idleMinutes) * MINUTE_MS;
  }

  /** Says why the session stops, then closes it after a short goodbye. */
  private stop(session: ActiveSession, text: string, reason: string) {
    session.stopping = true;
    this.say(session, text);
    this.options.log(`t3-voice: voice session of device ${session.deviceId} stops: ${reason}.`);
    this.closeAfterGoodbye(session);
  }

  private closeAfterGoodbye(session: ActiveSession) {
    session.cancelEnd?.();
    session.cancelEnd = this.options.clock.schedule(GOODBYE_MS, () => {
      this.closeSession(session.deviceId, session.id).catch(() => {});
    });
  }

  private say(session: ActiveSession, text: string) {
    session.engineSession.speak(text);
    this.options.announcements.heardSpeech(session.id);
  }

  /** The user is there: they heard what was told before. */
  private userReacted(session: ActiveSession) {
    session.reacted = true;
    this.options.announcements.userHeard();
  }

  /** The user is there, or just heard news: the silence starts again. */
  private markActivity(session: ActiveSession) {
    session.lastActivityAt = this.options.clock.now();
    session.idleWarnedAt = null;
  }

  private saveUsage(session: ActiveSession) {
    const now = this.options.clock.now();
    session.usageSavedAt = now;
    this.options.registry.saveUsage(usageOf(session, now));
  }

  private spentToday(): number {
    return this.spentOn(this.dayOf(this.options.clock.now()));
  }

  /** What the sessions of a day cost: the saved ones, and the open ones until now. */
  private spentOn(day: string): number {
    const now = this.options.clock.now();
    const open = [...this.byDevice.values()];
    const openIds = new Set(open.map((session) => session.id));
    let spent = 0;
    for (const record of this.options.registry.usageOn(day)) {
      if (!openIds.has(record.sessionId)) spent += record.estimatedCostUsd;
    }
    for (const session of open) {
      if (session.day === day) spent += usageOf(session, now).estimatedCostUsd;
    }
    return roundUsd(spent);
  }

  private dayOf(time: number): string {
    return dayIn(this.options.budgetTimeZone ?? serverTimeZone(), new Date(time));
  }

  private inTurn<T>(deviceId: string, step: () => Promise<T>): Promise<T> {
    const run = (this.queues.get(deviceId) ?? Promise.resolve()).then(step);
    const settled = run.catch(() => {});
    this.queues.set(deviceId, settled);
    // Forget the queue once it is empty, so it does not grow with every device ever seen.
    settled.then(() => {
      if (this.queues.get(deviceId) === settled) this.queues.delete(deviceId);
    });
    return run;
  }

  private onEvent(session: ActiveSession, event: VoiceEvent) {
    if (event.type === "closed") {
      // Still there, so the companion did not end it.
      if (this.byDevice.get(session.deviceId) === session)
        session.problem = problemAtClose(session);
      this.forget(session);
      this.saveUsage(session);
      const { minutes, estimatedCostUsd } = usageOf(session, this.options.clock.now());
      const budget = this.options.limits.dailyBudgetUsd;
      const cost =
        session.engine.billing === "usd"
          ? ` (~$${estimatedCostUsd.toFixed(2)}; today ~$${this.spentToday().toFixed(2)} of the $${budget.toFixed(2)} budget)`
          : " on the plan's quota";
      this.options.log(
        `t3-voice: voice session of device ${session.deviceId} ${event.reason === "failed" ? "failed" : "ended"} after ${minutes.toFixed(1)} min${cost}.`,
      );
      return;
    }
    if (event.type === "speech") {
      remember(session, event.speaker, event.text);
      // The assistant speaking alone, its own warnings included, does not show the user is
      // there. A muted phone sends no audio, so a user transcript means the user speaks.
      if (event.speaker === "user") {
        session.confirmations.heard(event.text);
        this.markActivity(session);
        // The engine writes a noise as a space.
        if (event.text.trim() !== "") {
          session.lastWordsAt = this.options.clock.now();
          this.userReacted(session);
          this.options.tasks.userSpoke();
          this.options.announcements.userSpoke(session.id);
        }
      } else {
        session.confirmations.assistantSpoke();
      }
      this.options.announcements.heardSpeech(session.id);
      return;
    }
    if (event.type === "request") {
      // The voice model hands the same request over again when the answer is late.
      const askedMore = goesOn(session);
      session.requestedAt = this.options.clock.now();
      if (askedMore) release(session, true);
      return;
    }
    if (event.type === "request_failed") {
      this.requestFailed(session, event.cause);
      return;
    }
    if (event.type === "tool_call") {
      this.markActivity(session);
      const { announcements } = this.options;
      // The model speaks the result next: announcements wait until it is done.
      announcements.toolCallStarted(session.id);
      this.answerToolCall(session, event.callId, event.name, event.arguments)
        .catch(() => {})
        .finally(() => announcements.toolCallEnded(session.id));
    }
  }

  /** Without a word, the user would wait for what they asked. */
  private requestFailed(session: ActiveSession, cause: "quota" | "codex_login" | "other") {
    if (session.stopping) return;
    // A thread can have started before the engine gave up: asked again, it would start twice.
    const last = this.lastActionSince(session.deviceId, this.options.clock.now() - REQUEST_MS);
    const failed = REQUEST_FAILED[cause];
    const text = last === null ? failed : `Bon, ${doneIn(last)} ${failed}`;
    if (cause === "other") {
      this.say(session, text);
      return;
    }
    // Every other request would fail too.
    session.problem = { reason: cause, backAt: null };
    this.stop(session, `${text} Je coupe.`, `a request failed (${cause})`);
  }

  /** The last start or message of the device, when it was done since `time` (clock time). */
  private lastActionSince(deviceId: string, time: number): LastAction | null {
    const last = this.lastActions.get(deviceId);
    // An action that failed names no task.
    return last !== undefined && last.at >= time && last.result.task !== undefined ? last : null;
  }

  private async answerToolCall(
    session: ActiveSession,
    callId: string,
    name: string,
    args: unknown,
  ) {
    if (session.resumes && session.lastWordsAt === Number.NEGATIVE_INFINITY) {
      session.engineSession.resolveToolCall(callId, NOTHING_ASKED);
      return;
    }
    if (canBeCut(name, args) && (await this.askedMore(session))) {
      // "Non, arrête" is about what was not sent, never about the action before.
      this.lastActions.delete(session.deviceId);
      session.engineSession.resolveToolCall(callId, UNFINISHED);
      return;
    }
    // Checked on every call: a revoked phone must not hear one more thing about T3.
    if (await this.revoked(session.deviceId)) {
      session.engineSession.resolveToolCall(callId, { error: "device_revoked" });
      await this.closeAsRevoked(session);
      return;
    }
    let result: unknown;
    try {
      result = await this.runTool(session, name, args);
    } catch (error) {
      // The model must get an answer, or it waits for one.
      this.options.log(`t3-voice: tool ${name} failed (${errorKind(error)}).`);
      result = { error: "internal_error" };
    }
    if (result instanceof ResultWithPhoto) {
      session.engineSession.resolveToolCall(callId, result.result, result.photo);
    } else {
      session.engineSession.resolveToolCall(callId, result);
    }
  }

  /**
   * Holds an action until the user is done, and says whether they asked for more. The voice model
   * hands a request over at the first pause: the rest would leave as a second message.
   */
  private askedMore(session: ActiveSession): Promise<boolean> {
    const { clock } = this.options;
    const calledAt = clock.now();
    return new Promise((resolve) => {
      let cancel = () => {};
      const settle = (askedMore: boolean) => {
        cancel();
        session.held.delete(settle);
        resolve(askedMore);
      };
      const wait = () => {
        const doneAt = session.lastWordsAt + DONE_MS;
        const until = goesOn(session) ? doneAt : Math.min(doneAt, calledAt + GO_ON_MS);
        const left = until - clock.now();
        if (session.requestedAt === null || (session.muted && !goesOn(session)) || left <= 0) {
          settle(false);
        } else cancel = clock.schedule(left, wait);
      };
      session.held.add(settle);
      wait();
    });
  }

  private async runTool(session: ActiveSession, name: string, args: unknown): Promise<unknown> {
    const shell = this.options.shell();
    const { tasks } = this.options;
    switch (name) {
      case "start_task":
        return this.act(session, name, args, () => tasks.startTask(args, session.newThreadModel));
      case "interrupt_task":
        return this.act(session, name, args, async () => tasks.interruptTask(args));
      case "send_message":
        return this.answer(session, name, await tasks.sendMessage(args));
      case "follow_thread":
        return tasks.followThread(args);
      case "unfollow_thread":
        return tasks.unfollowThread(args);
      case "summarize_thread":
        return tasks.summarizeThread(args);
      case "get_recent_messages":
        return tasks.recentMessages(args);
      case "read_request":
        return tasks.readRequest(args);
      case "answer_request":
        return tasks.answerRequest(args);
      case "decide_permission":
        return this.act(session, name, args, () => tasks.decidePermission(args));
      case "cancel_last_action": {
        const last = this.lastActions.get(session.deviceId);
        if (last === undefined || this.options.clock.now() > last.until) {
          return { error: "nothing_to_cancel" };
        }
        this.lastActions.delete(session.deviceId);
        const result = await last.undo();
        // A failed undo can be asked again: each step is safe to send twice.
        if ("error" in result && !this.lastActions.has(session.deviceId)) {
          this.lastActions.set(session.deviceId, last);
        }
        return result;
      }
      case "list_projects":
      case "get_activity":
        // T3's last known state could be stale: the model must not present it as current.
        if (shell === null) return { error: "t3_unavailable" };
        if (name === "list_projects") return { projects: projectNamesOf(shell) };
        return this.activity(session, shell, args);
      case "end_session":
        this.closeAfterGoodbye(session);
        return { status: "ending" };
      default:
        return { error: "unknown_tool" };
    }
  }

  /**
   * Runs a tool whose action may need the user's "oui". Without a confirmation, the tool
   * acts or asks its question. With one, the action the question read back runs, and only
   * if the user answered it with a clear yes.
   */
  private async act(
    session: ActiveSession,
    tool: string,
    args: unknown,
    call: () => Promise<ToolOutcome>,
  ): Promise<unknown> {
    const code = (args as { confirmation?: unknown } | null)?.confirmation;
    // The model may send the code as a number.
    if (typeof code !== "string" && typeof code !== "number") {
      return this.answer(session, tool, await call());
    }
    // A code before any question is made up: the model filled the optional field. The call
    // then runs as a first call, so a risky action still asks its question.
    if (!session.confirmations.hasAsked()) {
      this.options.log(
        `t3-voice: ${tool} confirmation ignored (no question was asked in this session).`,
      );
      return this.answer(session, tool, await call());
    }
    const taken = await session.confirmations.take(tool, code);
    if (taken.kind === "refused") {
      this.options.log(`t3-voice: ${tool} confirmation refused (${taken.why}).`);
      return taken.result;
    }
    return this.answer(session, tool, await taken.run());
  }

  /**
   * Keeps the undo of a start or a message, or asks the outcome's question. Every action or
   * question replaces the undo before, also one that did nothing: "non, arrête" never
   * reaches past it.
   */
  private answer(session: ActiveSession, tool: string, outcome: ToolOutcome): unknown {
    this.lastActions.delete(session.deviceId);
    if ("confirm" in outcome) return session.confirmations.ask({ tool, ...outcome.confirm });
    if (outcome.undo !== undefined) {
      const { undo, result } = outcome;
      const at = this.options.clock.now();
      this.lastActions.set(session.deviceId, { undo, result, at, until: at + CANCEL_WINDOW_MS });
    }
    return outcome.result;
  }

  private activity(session: ActiveSession, shell: ShellState, args: unknown): unknown {
    const now = new Date(this.options.clock.now());
    const { registry } = this.options;
    const { running, finished } = allActivity(shell, registry);
    const scope = (args as { scope?: unknown } | null)?.scope;
    switch (scope) {
      case "running":
        return spokenList(shell, registry, running);
      case "finished":
        return spokenList(shell, registry, finishedSince24Hours(finished, now));
      case "today": {
        // The device's calendar day, which can last 23 or 25 hours.
        const today = dayIn(session.timeZone, now);
        return spokenList(
          shell,
          registry,
          finished.filter((item) => dayIn(session.timeZone, new Date(item.updatedAt)) === today),
        );
      }
      default:
        return { error: "invalid_arguments" };
    }
  }

  private tasksState(): string {
    const { shell, registry, clock, tasks } = this.options;
    return tasksState(shell(), registry, new Date(clock.now()), tasks.requests);
  }

  private projectNames(): string[] {
    const shell = this.options.shell();
    return shell === null ? [] : projectNamesOf(shell);
  }
}

/** Whether a pause can cut the request an action comes from. An answer or a "oui" is short. */
function canBeCut(tool: string, args: unknown): boolean {
  const { confirmation, answers_decisions } = (args ?? {}) as Record<string, unknown>;
  return (
    (tool === "start_task" && confirmation === undefined) ||
    (tool === "send_message" && answers_decisions !== true)
  );
}

/** Whether the user spoke after what the tools know of. */
function goesOn(session: ActiveSession): boolean {
  return session.requestedAt !== null && session.lastWordsAt > session.requestedAt;
}

function release(session: ActiveSession, askedMore: boolean) {
  for (const settle of session.held) settle(askedMore);
}

function messageOf(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

function usageOf(session: ActiveSession, now: number): UsageRecord {
  const minutes = (now - session.openedAt) / MINUTE_MS;
  return {
    sessionId: session.id,
    engine: session.engine.model,
    billing: session.engine.billing,
    day: session.day,
    startedAt: new Date(session.openedAt).toISOString(),
    minutes,
    estimatedCostUsd: roundUsd(minutes * session.engine.usdPerMinute),
  };
}

/** To a millionth of a dollar: sums of floating-point prices must reach the budget exactly. */
function roundUsd(amount: number): number {
  return Math.round(amount * 1_000_000) / 1_000_000;
}

function projectNamesOf(shell: ShellState): string[] {
  return [...shell.projects.values()].map((project) => project.title).sort();
}

/**
 * The latest tasks, and how many there are in all: the model can then say there are more
 * instead of presenting a short list as the whole.
 */
function spokenList(shell: ShellState, registry: TaskRegistry, items: ActivityItem[]) {
  return {
    tasks: items
      .slice(0, SPOKEN_TASKS)
      .map((item) => spokenTask(item, resultOf(shell, registry, item))),
    total: items.length,
  };
}

/** A task as the voice model gets it: no ids, it only speaks about tasks. */
function spokenTask(item: ActivityItem, result: string | null) {
  return {
    title: item.title,
    project: item.project,
    status: item.state,
    result,
    updatedAt: item.updatedAt,
  };
}

function serverTimeZone(): string {
  return Intl.DateTimeFormat().resolvedOptions().timeZone;
}

/** Why the engine closed a session that is still open here. After the goodbye, nothing went wrong. */
function problemAtClose(session: ActiveSession): CallProblem | null {
  return session.problem ?? (session.cancelEnd === undefined ? ENGINE_CLOSED : null);
}

function doneIn({ result }: LastAction): string {
  return `j'ai ${result.status === "started" ? "lancé" : "écrit à"} «${result.task}».`;
}

/** The calendar day ("2026-10-26") of `date` in `timeZone`. */
function dayIn(timeZone: string, date: Date): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone }).format(date);
}

function isTimeZone(name: string): boolean {
  try {
    new Intl.DateTimeFormat("en-CA", { timeZone: name });
    return true;
  } catch {
    return false;
  }
}

function remember({ said }: ActiveSession, speaker: Said["speaker"], text: string) {
  const last = said.at(-1);
  if (last?.speaker === speaker) last.text += text;
  else said.push({ speaker, text });
  if (said.length > SAID_MAX) said.shift();
}
