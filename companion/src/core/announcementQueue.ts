// The announcement queue: each open voice session keeps the announcements it has not spoken
// yet, in order, and speaks them at the next gap in the conversation. With no session open,
// or when a session ends before it could speak them, what waits for the user or failed is pushed
// instead. The next conversation opens with what completed.

import type { FocusReason } from "../ports/apiServer.ts";
import type { Clock } from "../ports/clock.ts";
import type { PushSender } from "../ports/pushSender.ts";
import type { TaskRegistry } from "../ports/taskRegistry.ts";
import { type Announcement, spokenAnnouncement } from "./announcementText.ts";
import { eventKeyOf } from "./awareness.ts";
import { errorKind } from "./secrets.ts";
import type { ShellState } from "./shellState.ts";

export interface AnnouncementQueueOptions {
  registry: TaskRegistry;
  /** The current T3 state, or null while the companion is not connected to T3. */
  shell(): ShellState | null;
  push: PushSender;
  /** Shows the thread of a spoken announcement on the phone's screen. */
  focus(threadId: string, reason: FocusReason): void;
  clock: Clock;
  /** Operational lines only: never a spoken name, a summary or a title. */
  log(line: string): void;
}

/** What the queue needs from a voice session. */
export interface SpeakingSession {
  /** Says the news of these threads. */
  speak(text: string, threadIds: string[]): void;
  /** IANA time zone of the device, for the times an announcement says. */
  timeZone: string;
}

interface QueuedSession extends SpeakingSession {
  items: Announcement[];
  /** Clock time of the last sign that someone spoke. */
  lastSpeechAt: number;
  /** The user cut the assistant and did not speak yet: they have the floor until this clock time. */
  floorUntil: number;
  /** Tool calls the model still waits for: it speaks their result next. */
  pendingToolCalls: number;
  /** A confirmation question is open: an announcement would blur its answer. */
  questionOpen: boolean;
  /** The phone lost the sound for a moment. */
  paused: boolean;
  /** Off, completed tasks stay in `items` until the end of the session. */
  announcesFinished: boolean;
  cancelFlush: () => void;
}

/**
 * How long nobody must have spoken before an announcement is said. The engine sends no
 * "done speaking" event, so a silence is the absence of transcript for this long.
 */
const QUIET_MS = 2_000;

/** How long a user who cut the assistant has to say something before announcements go on. */
const FLOOR_MS = 15_000;

/** How long what was told can be told again to a phone that lost its call meanwhile. The app gives up after 5 minutes. */
const TOLD_AGAIN_MS = 6 * 60_000;

export class AnnouncementQueue {
  private readonly options: AnnouncementQueueOptions;
  private readonly sessions = new Map<string, QueuedSession>();
  /** Announcements being pushed, as "thread|event key". */
  private readonly pushing = new Set<string>();
  /** What was spoken or pushed in the last TOLD_AGAIN_MS, with its clock time. */
  private lastTold: Array<{ item: Announcement; at: number }> = [];
  /** The user paused the alerts until this clock time. */
  private pausedUntil = Number.NEGATIVE_INFINITY;
  /** What to push once the pause is over, if it is still true. */
  private paused: Announcement[] = [];
  private cancelResume: () => void = () => {};
  /**
   * What the user perhaps did not hear: what a call told since they last reacted, as it can have
   * dropped, and what completed with no call to tell it.
   */
  private readonly unheard = new Set<Announcement>();
  private cancelAlert: () => void = () => {};

  constructor(options: AnnouncementQueueOptions) {
    this.options = options;
  }

  /** Pushes nothing until `time` (clock time). A time that is over ends the pause. */
  pauseAlerts(time: number): void {
    this.pausedUntil = time;
    this.cancelResume();
    this.cancelResume = this.options.clock.schedule(time - this.options.clock.now(), () => {
      const items = this.paused;
      this.paused = [];
      this.pausedUntil = Number.NEGATIVE_INFINITY;
      for (const item of items) {
        if (this.stillTrue(item)) this.pushNow(item);
      }
    });
  }

  /** The companion is stopping: what a pause holds is announced at its next start. */
  stop(): void {
    this.cancelResume();
    this.cancelAlert();
  }

  openSession(id: string, session: SpeakingSession): void {
    this.cancelAlert();
    // The first words of the session tell what waits.
    for (const item of this.paused) {
      this.recordTold(item);
      this.unheard.add(item);
    }
    this.paused = [];
    this.sessions.set(id, {
      ...session,
      items: [],
      lastSpeechAt: Number.NEGATIVE_INFINITY,
      floorUntil: Number.NEGATIVE_INFINITY,
      pendingToolCalls: 0,
      questionOpen: false,
      paused: false,
      announcesFinished: true,
      cancelFlush: () => {},
    });
  }

  /**
   * The session ended: what it could not speak is pushed, unless another session holds it. So is
   * what the user perhaps did not hear, when no other session opens in the next minutes.
   */
  closeSession(id: string): void {
    const session = this.sessions.get(id);
    if (session === undefined) return;
    session.cancelFlush();
    this.sessions.delete(id);
    for (const item of session.items) {
      if (!this.heldBySession(item) && this.stillToTell(item)) this.pushNow(item);
    }
    this.cancelAlert();
    this.cancelAlert = this.options.clock.schedule(TOLD_AGAIN_MS, () => {
      for (const item of this.unheard) {
        if (item.state === "completed") continue;
        this.unheard.delete(item);
        if (this.stillTrue(item)) this.pushNow(item);
      }
    });
  }

  /** The user reacted in a call: they heard what it told before. */
  userHeard(): void {
    this.unheard.clear();
  }

  /** The threads whose news the user perhaps did not hear, and is still true. */
  unheardThreads(): string[] {
    return [...this.unheard].filter((item) => this.stillTrue(item)).map((item) => item.threadId);
  }

  /** Someone spoke in the session: announcements wait for the next gap. */
  heardSpeech(id: string): void {
    const session = this.sessions.get(id);
    if (session === undefined) return;
    session.lastSpeechAt = this.options.clock.now();
    this.flush(session);
  }

  /** The user cut the assistant: it is their turn, and what it was telling is not told again. */
  userCut(id: string): void {
    const session = this.sessions.get(id);
    if (session === undefined) return;
    session.floorUntil = this.options.clock.now() + FLOOR_MS;
    this.lastTold = [];
    this.flush(session);
  }

  userSpoke(id: string): void {
    const session = this.sessions.get(id);
    if (session !== undefined) session.floorUntil = Number.NEGATIVE_INFINITY;
  }

  toolCallStarted(id: string): void {
    const session = this.sessions.get(id);
    if (session !== undefined) session.pendingToolCalls++;
  }

  /** The model got its result and reads it back now: that counts as speech. */
  toolCallEnded(id: string): void {
    const session = this.sessions.get(id);
    if (session === undefined) return;
    session.pendingToolCalls = Math.max(0, session.pendingToolCalls - 1);
    this.heardSpeech(id);
  }

  /** Holds announcements while a confirmation question is open. */
  questionOpen(id: string, open: boolean): void {
    const session = this.sessions.get(id);
    if (session === undefined) return;
    session.questionOpen = open;
    this.flush(session);
  }

  /** Holds announcements while the phone has no sound. After it, an answer that waited comes first. */
  pauseSession(id: string, on: boolean): void {
    const session = this.sessions.get(id);
    if (session === undefined) return;
    session.paused = on;
    this.heardSpeech(id);
  }

  /** Whether the session announces completed tasks. */
  announceFinished(id: string, on: boolean): void {
    const session = this.sessions.get(id);
    if (session === undefined) return;
    session.announcesFinished = on;
    this.flush(session);
  }

  /**
   * Whether the session is at a gap: nobody spoke for 2 s, the user did not just cut the
   * assistant, no tool result is awaited, no confirmation question is open and the phone has the
   * sound.
   */
  isQuiet(id: string): boolean {
    const session = this.sessions.get(id);
    if (session === undefined) return false;
    return (
      session.pendingToolCalls === 0 &&
      !session.questionOpen &&
      !session.paused &&
      this.options.clock.now() >= quietAt(session)
    );
  }

  /** Whether the announcement already waits in a session or for the end of a pause, or is being pushed. */
  isPending(threadId: string, eventKey: string): boolean {
    return (
      this.pushing.has(`${threadId}|${eventKey}`) ||
      this.heldBySession({ threadId, eventKey }) ||
      this.paused.some((item) => item.threadId === threadId && item.eventKey === eventKey)
    );
  }

  announce(announcement: Announcement): void {
    if (this.isPending(announcement.threadId, announcement.eventKey)) return;
    if (!this.stillToTell(announcement)) return;
    if (this.sessions.size === 0) {
      this.pushNow(announcement);
      return;
    }
    for (const session of this.sessions.values()) {
      session.items.push(announcement);
      this.flush(session);
    }
  }

  /** What was told since `time` (clock time) and is still true, as sentences for the session. */
  toldSince(id: string, time: number): string[] {
    const session = this.sessions.get(id);
    if (session === undefined) return [];
    const now = new Date(this.options.clock.now());
    return this.lastTold
      .filter(({ item, at }) => at >= time && isWanted(item, session) && this.stillTrue(item))
      .map(({ item }) => spokenAnnouncement(item, session.timeZone, now));
  }

  /** Speaks every waiting announcement now if the session is quiet, or later when it is. */
  private flush(session: QueuedSession) {
    session.cancelFlush();
    session.cancelFlush = () => {};
    const wanted = session.items.filter((item) => isWanted(item, session));
    if (wanted.length === 0) return;
    if (session.pendingToolCalls > 0 || session.questionOpen || session.paused) return;
    const now = this.options.clock.now();
    const wait = quietAt(session) - now;
    if (wait > 0) {
      session.cancelFlush = this.options.clock.schedule(wait, () => this.flush(session));
      return;
    }
    // Another session may have spoken one meanwhile: each event is told once.
    const items = wanted.filter((item) => this.stillToTell(item));
    session.items = session.items.filter((item) => !wanted.includes(item));
    if (items.length === 0) return;
    const nowDate = new Date(now);
    session.speak(
      items.map((item) => spokenAnnouncement(item, session.timeZone, nowDate)).join(" "),
      items.map((item) => item.threadId),
    );
    session.lastSpeechAt = now;
    for (const item of items) {
      this.recordTold(item);
      this.unheard.add(item);
    }
    // The last one said is the one the user can answer.
    this.options.focus((items.at(-1) as Announcement).threadId, "announced");
  }

  private pushNow(item: Announcement) {
    if (item.state === "completed") {
      this.recordTold(item);
      this.unheard.add(item);
      return;
    }
    if (this.options.clock.now() < this.pausedUntil) {
      this.paused.push(item);
      return;
    }
    const key = `${item.threadId}|${item.eventKey}`;
    this.pushing.add(key);
    this.options.push
      .send({
        threadId: item.threadId,
        spokenName: item.spokenName,
        project: item.project,
        state: item.state,
      })
      .catch((error) => {
        // Not tried again: a channel that keeps failing must not resend on every T3 event.
        this.options.log(
          `t3-voice: could not push the news of thread ${item.threadId} (${errorKind(error)}).`,
        );
      })
      .finally(() => {
        this.recordTold(item);
        this.pushing.delete(key);
      });
  }

  private heldBySession(item: Pick<Announcement, "threadId" | "eventKey">): boolean {
    return [...this.sessions.values()].some((session) =>
      session.items.some(
        (other) => other.threadId === item.threadId && other.eventKey === item.eventKey,
      ),
    );
  }

  /**
   * Still followed, not told yet, and still true: a completion whose run went on, or a
   * question answered in the T3 app meanwhile, is no longer news.
   */
  private stillToTell(item: Announcement): boolean {
    const task = this.options.registry
      .followedTasks()
      .find((each) => each.threadId === item.threadId);
    return task !== undefined && task.lastEventKey !== item.eventKey && this.stillTrue(item);
  }

  private stillTrue(item: Announcement): boolean {
    const shell = this.options.shell();
    // While T3 is away, nothing shows that the news is old, so it is still told.
    if (shell === null) return true;
    const thread = shell.threads.get(item.threadId);
    return thread !== undefined && eventKeyOf(thread) === item.eventKey;
  }

  private recordTold(item: Announcement) {
    const now = this.options.clock.now();
    this.lastTold = this.lastTold.filter(({ at }) => now - at < TOLD_AGAIN_MS);
    this.lastTold.push({ item, at: now });
    this.options.registry.markAnnounced(item.threadId, item.state, item.eventKey);
  }
}

function quietAt({ lastSpeechAt, floorUntil }: QueuedSession): number {
  return Math.max(lastSpeechAt + QUIET_MS, floorUntil);
}

function isWanted({ state }: Announcement, { announcesFinished }: QueuedSession): boolean {
  return announcesFinished || state !== "completed";
}
