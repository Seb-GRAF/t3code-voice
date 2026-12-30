// Starting and steering T3 tasks by voice: the tools start_task, send_message,
// interrupt_task, follow_thread, unfollow_thread, the undo behind cancel_last_action, and
// the reading tools get_recent_messages and summarize_thread, and the answers to the agents'
// questions and permission requests.
//
// Every tool checks its arguments, finds the project or task the user named, and acts on
// T3 only when exactly one fits. Several fits return the choices; nothing is guessed. A
// risky action answers a question instead of acting: it runs after the user's "oui".

import type { FocusReason, ModelChoice } from "../ports/apiServer.ts";
import type { Clock } from "../ports/clock.ts";
import type {
  AgentRequest,
  ImageFile,
  LaunchThreadRequest,
  LaunchWorkspace,
  ModelSelection,
  Project,
  Provider,
  ProviderModel,
  RequestAnswers,
  RequestQuestion,
  RequestResponse,
  T3Backend,
  T3Config,
  Thread,
  ThreadPage,
} from "../ports/t3Backend.ts";
import type { FollowedTask, TaskRegistry } from "../ports/taskRegistry.ts";
import { allActivity, openDecisions } from "./activity.ts";
import { awarenessOf, eventKeyOf, readingStatusOf } from "./awareness.ts";
import type { DecisionAnswers } from "./decisionAnswers.ts";
import type { FolderClaim } from "./folderClaims.ts";
import { errorKind } from "./secrets.ts";
import { hasQueuedOrLiveRun, type ShellState } from "./shellState.ts";
import { spokenExcerpt } from "./spokenExcerpts.ts";
import { chooseSpokenName, findByName, keyOf, type NameMatch } from "./spokenNames.ts";
import type { ConversationSummary, TaskSummaries } from "./taskSummaries.ts";
import type { ThreadLauncher, WorkspaceChoice } from "./threadLauncher.ts";

export interface VoiceTasksOptions {
  backend: T3Backend;
  registry: TaskRegistry;
  /** The current T3 state, or null while the companion is not connected to T3. */
  shell(): ShellState | null;
  /** The summaries summarize_thread reads. */
  summaries: TaskSummaries;
  launcher: ThreadLauncher;
  decisionAnswers: DecisionAnswers;
  /** Shows the thread the assistant acts on or talks about on the phone's screen. */
  focus(threadId: string, reason: FocusReason): void;
  /** Called once `requests` has what the thread asks. */
  onRequestRead(threadId: string): void;
  clock: Clock;
  /** A new unique id, for T3 command and message ids. */
  newId(): string;
  /** Operational lines only: never prompts, messages or titles. */
  log(line: string): void;
}

/** What a tool answers the voice model. It must be JSON-serializable. */
export type ToolResult = Record<string, unknown>;

/** A tool's answer with a picture for the voice model to look at. */
export class ResultWithPhoto {
  readonly result: ToolResult;
  readonly photo: ImageFile;

  constructor(result: ToolResult, photo: ImageFile) {
    this.result = result;
    this.photo = photo;
  }
}

/** How to take back the action a tool just did, while "non, arrête" can still undo it. */
export type Undo = () => Promise<ToolResult>;

export type ToolOutcome =
  | {
      result: ToolResult;
      /** Set when the action can be cancelled right after its read-back. */
      undo?: Undo;
    }
  /** Nothing was done: the action needs the user's "oui" first (see confirmations.ts). */
  | { confirm: { readBack: ToolResult; run: () => Promise<ToolOutcome> } };

/** What the agent of a task asks, or the tool's answer when there is no request to read. */
type WaitingRequest =
  | { kind: "found"; name: string; threadId: string; requestId: string; request: AgentRequest }
  | { kind: "other"; result: ToolResult };

const RUNTIME_MODES = ["approval-required", "auto-accept-edits", "auto", "full-access"];

/** T3 driver kinds and the name the user says for them. */
const DRIVER_NAMES: Record<string, string> = { claudeAgent: "claude", codex: "codex" };

/** How many messages get_recent_messages reads when the model does not say, and at most. */
const DEFAULT_MESSAGE_COUNT = 3;
const MAX_MESSAGE_COUNT = 10;

/** Titles listed when no task has the name the user said: it may be another name for one of them. */
const LISTED_THREADS = 30;

/** Who wrote a message, in the words the voice model gets. */
const SPEAKERS = { user: "user", assistant: "agent", system: "t3" } as const;

export class VoiceTasks {
  private readonly options: VoiceTasksOptions;
  /** What the tasks that wait ask, by request id: null until T3 gives it. */
  readonly requests = new Map<string, AgentRequest | null>();
  /** By thread id, the id of the last request the user was told. */
  private readonly told = new Map<string, string>();
  /** The same when the user last spoke: the request their words can answer. */
  private readonly heard = new Map<string, string>();

  constructor(options: VoiceTasksOptions) {
    this.options = options;
  }

  /** `usual` is the model the user set for their new threads, or null. */
  async startTask(args: unknown, usual: ModelChoice | null): Promise<ToolOutcome> {
    const input = args as Record<string, unknown> | null;
    const projectName = nonEmptyText(input?.project);
    const prompt = nonEmptyText(input?.prompt);
    const runtimeMode = input?.runtime_mode;
    const workspace = input?.workspace;
    if (
      projectName === null ||
      prompt === null ||
      !optionalText(input?.agent) ||
      !optionalText(input?.model) ||
      !optionalText(input?.effort) ||
      !optionalText(input?.folder) ||
      !optionalText(input?.spoken_name) ||
      !(runtimeMode === undefined || RUNTIME_MODES.includes(runtimeMode as string)) ||
      !(workspace === undefined || workspace === "new_worktree" || workspace === "shared")
    ) {
      return { result: { error: "invalid_arguments" } };
    }
    const shell = this.options.shell();
    if (shell === null) return { result: { error: "t3_unavailable" } };

    const projectMatch = findProject(shell, projectName, nonEmptyText(input?.folder));
    if (projectMatch.kind !== "found") return { result: projectMatch.result };
    const project = projectMatch.project;

    let config: T3Config;
    try {
      config = await this.options.backend.getConfig();
    } catch (error) {
      return { result: this.failed("start_task", error) };
    }
    const selection = chooseModel(
      config,
      project,
      offeredSelection(config, usual),
      nonEmptyText(input?.agent),
      nonEmptyText(input?.model),
    );
    if (selection.kind !== "found") return { result: selection.result };
    const { providerInstanceId, model } = selection.model;
    const isUsual = usual?.instanceId === providerInstanceId && usual.model === model;
    const effort = chooseEffort(
      selection.provider,
      model,
      nonEmptyText(input?.effort),
      isUsual ? usual.effort : null,
    );
    if (effort.kind !== "found") return { result: effort.result };

    const launch: Launch = {
      shell,
      project,
      prompt,
      provider: selection.provider,
      model: selection.model,
      effort: effort.effort,
      effortLabel: effort.label,
      runtimeMode: (runtimeMode as string | undefined) ?? config.defaultRuntimeMode,
      proposedName: nonEmptyText(input?.spoken_name),
    };
    const { launcher } = this.options;
    let place: WorkspaceChoice;
    try {
      place = await launcher.chooseWorkspace(
        shell,
        project,
        workspace === "new_worktree" || workspace === "shared" ? workspace : null,
      );
    } catch (error) {
      return { result: this.failed("start_task", error) };
    }
    if (place.kind === "no_worktree") return { result: { error: "worktree_unavailable" } };
    // A folder another agent works in needs the user's "oui".
    if (place.kind === "busy") {
      // The read-back is what runs after the "oui", whatever the next call says.
      return {
        confirm: {
          readBack: {
            action: "start_task",
            reason: place.reason,
            agent: selection.provider.displayName,
            model: modelName(selection.provider, selection.model.model),
            effort: effort.label,
            project: spokenProject(shell, project),
            workspace: "shared_folder",
            request: prompt,
          },
          run: () => this.launch(launch, launcher.shareFolder(project)),
        },
      };
    }
    return this.launch(launch, place);
  }

  /** Starts the thread, follows it, and reads back what started. */
  private async launch(
    launch: Launch,
    place: { workspace: LaunchWorkspace; claim: FolderClaim | null },
  ): Promise<ToolOutcome> {
    const { shell, project, prompt, provider } = launch;
    let threadId: string;
    try {
      ({ threadId } = await this.options.launcher.launch(
        {
          projectId: project.id,
          model: launch.model,
          effort: launch.effort,
          runtimeMode: launch.runtimeMode,
          prompt,
          attachments: [],
        },
        place,
      ));
    } catch (error) {
      return { result: this.failed("start_task", error) };
    }
    // Chosen right before it is stored, with no await between, so two starts never take the same name.
    const spokenName = chooseSpokenName({
      proposed: launch.proposedName,
      source: prompt,
      project: project.title,
      taken: this.takenNames(),
    });
    try {
      this.follow({ threadId, projectId: project.id, spokenName, origin: "voice" });
    } catch (error) {
      // An agent nobody follows and nobody can cancel must not keep running.
      this.options.log(`t3-voice: could not follow a voice task (${errorKind(error)}).`);
      const undo = () => this.cancelStart(threadId, spokenName);
      const cancelled = await undo();
      // If the agent could not be stopped either, "annule" can still try again.
      return { result: { error: "internal_error" }, ...("error" in cancelled ? { undo } : {}) };
    }
    this.options.log(`t3-voice: started a voice task in project ${project.id}.`);
    this.options.focus(threadId, "launched");

    return {
      result: {
        status: "started",
        task: spokenName,
        agent: provider.displayName,
        model: modelName(provider, launch.model.model),
        effort: launch.effortLabel,
        project: spokenProject(shell, project),
        workspace: place.workspace.type,
        request: prompt,
      },
      undo: () => this.cancelStart(threadId, spokenName),
    };
  }

  async sendMessage(args: unknown): Promise<ToolOutcome> {
    const input = args as Record<string, unknown> | null;
    const reference = nonEmptyText(input?.task);
    const message = nonEmptyText(input?.message);
    const mode = input?.mode ?? "queue";
    if (reference === null || message === null || !(mode === "queue" || mode === "steer")) {
      return { result: { error: "invalid_arguments" } };
    }
    const shell = this.options.shell();
    if (shell === null) return { result: { error: "t3_unavailable" } };
    const match = this.findTask(shell, reference);
    if (match.kind !== "found") return { result: match.result };
    const { thread, name } = match;

    const { registry, decisionAnswers } = this.options;
    const answersDecisions = openDecisions(registry, thread).length > 0;
    const isAnswer = input?.answers_decisions === true;
    if (isAnswer && !decisionAnswers.take("voice", thread)) {
      return { result: { error: "no_longer_waits", task: name } };
    }
    // On a thread with no run, the message starts a new run at once instead of waiting.
    const wasRunning = hasQueuedOrLiveRun(thread);
    const commandId = this.options.newId();
    const messageId = this.options.newId();
    try {
      await this.options.backend.sendMessage({
        commandId,
        threadId: thread.id,
        messageId,
        text: message,
        attachments: [],
        mode,
        model: null,
      });
    } catch (error) {
      if (isAnswer) decisionAnswers.release(thread.id);
      return { result: this.failed("send_message", error) };
    }
    this.options.focus(thread.id, "message_sent");
    const sent = { status: "sent", task: name, mode, message };
    return {
      result: answersDecisions ? await this.withNext(sent, thread.id) : sent,
      undo: () => this.cancelMessage(thread.id, name, messageId, mode, wasRunning),
    };
  }

  /**
   * interrupt_task: stops the agent of the task the user named, after their "oui". A
   * followed task by its spoken name, else any thread by its title (decided by Thomas in #21).
   * The task stays followed; T3 announces nothing for an interrupted run.
   */
  interruptTask(args: unknown): ToolOutcome {
    const reference = nonEmptyText((args as Record<string, unknown> | null)?.task);
    if (reference === null) return { result: { error: "invalid_arguments" } };
    const shell = this.options.shell();
    if (shell === null) return { result: { error: "t3_unavailable" } };
    const match = this.findTask(shell, reference);
    if (match.kind !== "found") return { result: match.result };
    const { thread, name } = match;
    if (!hasQueuedOrLiveRun(thread)) return { result: { status: "not_running", task: name } };
    return {
      confirm: {
        readBack: {
          action: "interrupt_task",
          task: name,
          project: shell.projects.get(thread.projectId)?.title ?? null,
        },
        run: async () => {
          try {
            await this.options.backend.stopThread(this.options.newId(), thread.id);
          } catch (error) {
            return { result: this.failed("interrupt_task", error) };
          }
          return { result: { status: "interrupted", task: name } };
        },
      },
    };
  }

  followThread(args: unknown): ToolResult {
    const input = args as Record<string, unknown> | null;
    const reference = nonEmptyText(input?.task);
    if (reference === null || !optionalText(input?.spoken_name)) {
      return { error: "invalid_arguments" };
    }
    const shell = this.options.shell();
    if (shell === null) return { error: "t3_unavailable" };

    const followed = this.findFollowed(reference);
    if (followed.kind === "found") {
      return { status: "already_followed", task: followed.task.spokenName };
    }
    const match = findThread(shell, reference, shell.topLevelThreads());
    if (match.kind === "none") return { error: "unknown_task" };
    if (match.kind === "ambiguous") return match.result;
    const thread: Thread = match.thread;
    const already = this.options.registry
      .followedTasks()
      .find((task) => task.threadId === thread.id);
    if (already !== undefined) return { status: "already_followed", task: already.spokenName };

    const projectTitle = shell.projects.get(thread.projectId)?.title ?? "";
    const spokenName = chooseSpokenName({
      proposed: nonEmptyText(input?.spoken_name),
      source: thread.title,
      project: projectTitle,
      taken: this.takenNames(),
    });
    // What already happened is not news: only the thread's next events are announced.
    const state = awarenessOf(thread);
    this.follow({
      threadId: thread.id,
      projectId: thread.projectId,
      spokenName,
      origin: "followed",
      lastAnnouncedState: eventKeyOf(thread) === null ? null : state,
      lastEventKey: eventKeyOf(thread),
    });
    return { status: "followed", task: spokenName, project: projectTitle, state: state ?? "idle" };
  }

  /**
   * summarize_thread: the task's status from T3, and a summary of its conversation so far,
   * also while a run goes on. A followed task by its spoken name, else any thread by its
   * title (decided by Thomas in #22).
   */
  async summarizeThread(args: unknown): Promise<ToolResult> {
    const reference = nonEmptyText((args as Record<string, unknown> | null)?.task);
    if (reference === null) return { error: "invalid_arguments" };
    const shell = this.options.shell();
    if (shell === null) return { error: "t3_unavailable" };
    const match = this.findTask(shell, reference, { archived: true });
    if (match.kind !== "found") return match.result;
    const { thread, name } = match;
    this.options.focus(thread.id, "asked");

    const status = readingStatusOf(thread);
    let conversation: ConversationSummary;
    try {
      conversation = await this.options.summaries.conversationSummaryOf(thread, status);
    } catch (error) {
      return this.failed("summarize_thread", error);
    }
    // The run may have changed meanwhile: T3's new status goes without the summary, which
    // was made for the old one and could contradict it.
    const latest = this.options.shell();
    if (latest === null) return { error: "t3_unavailable" };
    const current = latest.threads.get(thread.id) ?? thread;
    const moved = readingStatusOf(current) !== status;
    const details: ToolResult = {
      task: name,
      project: latest.projects.get(current.projectId)?.title ?? null,
      status: readingStatusOf(current),
      summary: moved ? null : conversation.summary,
      too_long: moved ? false : conversation.tooLong,
    };
    if (details.status === "failed") {
      details.failure = current.lastError?.failureClass ?? "unknown";
      details.resumes_at = current.lastError?.resumesAt ?? null;
    }
    return details;
  }

  /**
   * get_recent_messages: the task's last messages, oldest first, as short spoken excerpts,
   * and a cursor to read older ones. With `look_at_photo`, the last picture of these messages
   * comes too. Read-only: any thread, followed or not.
   */
  async recentMessages(args: unknown): Promise<ToolResult | ResultWithPhoto> {
    const input = args as Record<string, unknown> | null;
    const reference = nonEmptyText(input?.task);
    const count = input?.count ?? DEFAULT_MESSAGE_COUNT;
    const before = input?.before;
    if (
      reference === null ||
      !(Number.isInteger(count) && (count as number) >= 1) ||
      !optionalText(before)
    ) {
      return { error: "invalid_arguments" };
    }
    const shell = this.options.shell();
    if (shell === null) return { error: "t3_unavailable" };
    const match = this.findTask(shell, reference, { archived: true });
    if (match.kind !== "found") return match.result;
    const { thread, name } = match;
    this.options.focus(thread.id, "asked");

    const { backend } = this.options;
    let page: ThreadPage;
    let photo: ImageFile | null = null;
    try {
      page = await backend.readThread(thread.id, {
        limit: Math.min(count as number, MAX_MESSAGE_COUNT),
        before: nonEmptyText(before),
      });
      const last = page.messages.flatMap(({ images }) => images).at(-1);
      if (input?.look_at_photo === true && last !== undefined) {
        photo = await backend.readAttachedImage(last.id);
      }
    } catch (error) {
      return this.failed("get_recent_messages", error);
    }
    // Read after the messages: a run that ended meanwhile is not told as running.
    const latest = this.options.shell();
    if (latest === null) return { error: "t3_unavailable" };
    const result = {
      task: name,
      project: latest.projects.get(thread.projectId)?.title ?? null,
      status: readingStatusOf(latest.threads.get(thread.id) ?? thread),
      messages: page.messages.map((message) => {
        const { excerpt, cut } = spokenExcerpt(message.text);
        const photos = message.images.length;
        return { from: SPEAKERS[message.role], time: message.createdAt, excerpt, cut, photos };
      }),
      older: page.olderCursor,
    };
    return photo === null ? result : new ResultWithPhoto(result, photo);
  }

  unfollowThread(args: unknown): ToolResult {
    const reference = nonEmptyText((args as Record<string, unknown> | null)?.task);
    if (reference === null) return { error: "invalid_arguments" };
    const shell = this.options.shell();
    if (shell === null) return { error: "t3_unavailable" };
    const match = this.findTask(shell, reference);
    if (match.kind !== "found") return match.result;
    this.options.registry.silence(match.thread.id);
    return { status: "unfollowed", task: match.name };
  }

  /** read_request: what the agent of a task asks the user. */
  async readRequest(args: unknown): Promise<ToolResult> {
    return askedBy(await this.waitingRequest("read_request", args));
  }

  /** Reads what the tasks that just started to wait ask. True when there is something new. */
  async readNewRequests(): Promise<boolean> {
    const pending = (this.options.shell()?.topLevelThreads() ?? []).flatMap((thread) =>
      thread.pendingRequest === null || thread.pendingRequest.userOnly
        ? []
        : [{ threadId: thread.id, id: thread.pendingRequest.id }],
    );
    for (const id of this.requests.keys()) {
      if (!pending.some((request) => request.id === id)) this.requests.delete(id);
    }
    const added = pending.filter(({ id }) => !this.requests.has(id));
    for (const { threadId, id } of added) {
      this.requests.set(id, null);
      // The voice model knows it from the state of the tasks. The next one of the thread counts
      // as told only once it is read aloud: until then, the user answers this one.
      if (!this.told.has(threadId)) this.told.set(threadId, id);
    }
    await Promise.all(
      added.map(async ({ threadId, id }) => {
        const request = await this.options.backend.readRequest(threadId, id).catch(() => null);
        this.requests.set(id, request);
        this.options.onRequestRead(threadId);
      }),
    );
    return added.length > 0;
  }

  /** A new conversation: what waits now is all the user can answer. */
  callStarted(): void {
    this.heard.clear();
    this.told.clear();
    for (const thread of this.options.shell()?.topLevelThreads() ?? []) this.requestTold(thread.id);
  }

  /** The user was told what the thread asks now, if it asks something. */
  requestTold(threadId: string): void {
    const request = this.options.shell()?.threads.get(threadId)?.pendingRequest;
    if (request) this.told.set(threadId, request.id);
  }

  userSpoke(): void {
    for (const [threadId, id] of this.told) this.heard.set(threadId, id);
  }

  /**
   * What the first task that waits asks, for the first words. Null when T3 only shows it on
   * screen, or when the task waits for decisions.
   */
  async firstRequest(): Promise<AgentRequest | null> {
    const waiting = await this.firstWaiting(null);
    return waiting?.kind === "found" ? waiting.request : null;
  }

  /** The first task that waits, other than the one just answered, or null. */
  private async firstWaiting(answeredId: string | null): Promise<WaitingRequest | null> {
    const shell = this.options.shell();
    if (shell === null) return null;
    const { running } = allActivity(shell, this.options.registry);
    const first = running.find((item) => item.state !== "running" && item.threadId !== answeredId);
    const thread = first && shell.threads.get(first.threadId);
    if (thread === undefined) return null;
    this.options.focus(thread.id, "asked");
    return this.requestOf("read_request", thread, thread.title);
  }

  /** `done`, and what the next task that waits asks: the model goes on with it. */
  private async withNext(done: ToolResult, answeredId: string): Promise<ToolResult> {
    const next = await this.firstWaiting(answeredId);
    return next === null ? done : { ...done, next: askedBy(next) };
  }

  /**
   * answer_request: sends the user's answer to every question of the request. Each answer is
   * one of the options, or the user's own words when the question takes them.
   */
  async answerRequest(args: unknown): Promise<ToolResult> {
    const waiting = await this.waitingRequest("answer_request", args);
    if (waiting.kind !== "found") return waiting.result;
    const { request, name } = waiting;
    if (request.type !== "questions") return { error: "use_decide_permission" };
    const heard = this.heard.get(waiting.threadId);
    if (heard !== undefined && heard !== waiting.requestId) {
      return { error: "question_changed", task: name, ...spokenRequest(request) };
    }
    const said = (args as { answers?: unknown }).answers;
    if (!isListOfTexts(said) || said.length !== request.questions.length) {
      return { error: "one_answer_per_question", ...spokenRequest(request) };
    }
    const answers: RequestAnswers = {};
    for (const [index, question] of request.questions.entries()) {
      const answer = answerTo(question, said[index] as string[]);
      if (answer === null) {
        return { error: "unknown_option", ...spokenRequest({ ...request, questions: [question] }) };
      }
      answers[question.id] = answer;
    }
    return this.respond(
      "answer_request",
      waiting,
      { answers, attachments: {} },
      { status: "answered", task: name, answers: said },
    );
  }

  /** decide_permission: refuses at once, or allows this one request after the user's "oui". */
  async decidePermission(args: unknown): Promise<ToolOutcome> {
    const decision = (args as Record<string, unknown> | null)?.decision;
    if (decision !== "accept" && decision !== "decline") {
      return { result: { error: "invalid_arguments" } };
    }
    const waiting = await this.waitingRequest("decide_permission", args);
    if (waiting.kind !== "found") return { result: waiting.result };
    const { request, name } = waiting;
    if (request.type !== "permission") return { result: { error: "use_answer_request" } };
    const decide = async (status: string) => ({
      result: await this.respond(
        "decide_permission",
        waiting,
        { decision },
        { status, task: name },
      ),
    });
    if (decision === "decline") return decide("declined");
    return {
      confirm: {
        readBack: { action: "accept_permission", task: name, ...spokenRequest(request) },
        run: () => decide("accepted_once"),
      },
    };
  }

  private async respond(
    tool: string,
    { threadId, requestId }: { threadId: string; requestId: string },
    response: RequestResponse,
    done: ToolResult,
  ): Promise<ToolResult> {
    const { backend, newId } = this.options;
    try {
      await backend.respondToRequest(newId(), threadId, requestId, response);
    } catch (error) {
      return this.failed(tool, error);
    }
    this.options.focus(threadId, "answered");
    return this.withNext(done, threadId);
  }

  /** The request of the task the user named, or of the only task that waits when they named none. */
  private async waitingRequest(tool: string, args: unknown): Promise<WaitingRequest> {
    const { registry } = this.options;
    const shell = this.options.shell();
    if (shell === null) return { kind: "other", result: { error: "t3_unavailable" } };
    const reference = nonEmptyText((args as Record<string, unknown> | null)?.task);
    const match =
      reference === null ? onlyWaiting(shell, registry) : this.findTask(shell, reference);
    if (match.kind !== "found") return match;
    this.options.focus(match.thread.id, "asked");
    return this.requestOf(tool, match.thread, match.name);
  }

  private async requestOf(tool: string, thread: Thread, name: string): Promise<WaitingRequest> {
    const pending = thread.pendingRequest;
    if (pending === null) {
      const decisions = openDecisions(this.options.registry, thread);
      const result =
        decisions.length === 0
          ? { status: "nothing_waits", task: name }
          : { status: "decisions_wait", task: name, decisions };
      return { kind: "other", result };
    }
    let request: AgentRequest | null;
    try {
      request = await this.options.backend.readRequest(thread.id, pending.id);
    } catch (error) {
      return { kind: "other", result: this.failed(tool, error) };
    }
    if (request === null || pending.userOnly) {
      return { kind: "other", result: { error: "answer_in_t3", task: name } };
    }
    this.told.set(thread.id, pending.id);
    return { kind: "found", name, threadId: thread.id, requestId: pending.id, request };
  }

  /** "non, arrête" after a start: stop the agent, archive the thread, stop following it. */
  private async cancelStart(threadId: string, spokenName: string): Promise<ToolResult> {
    try {
      await this.options.backend.stopThread(this.options.newId(), threadId);
      await this.options.backend.archiveThread(this.options.newId(), threadId);
    } catch (error) {
      return this.failed("cancel_last_action", error);
    }
    this.options.registry.unfollow(threadId);
    return { status: "cancelled", action: "start_task", task: spokenName };
  }

  /**
   * "non, arrête" after a message. A queued message is taken back if it still waits. A
   * message that started an idle thread stops its agent. A steered one was already read.
   */
  private async cancelMessage(
    threadId: string,
    name: string,
    messageId: string,
    mode: "queue" | "steer",
    wasRunning: boolean,
  ): Promise<ToolResult> {
    const tooLate = { status: "too_late", task: name };
    if (mode === "steer") return tooLate;
    const { backend } = this.options;
    try {
      if (wasRunning) {
        const cancelled = await backend.cancelQueuedMessage(
          this.options.newId(),
          threadId,
          messageId,
        );
        if (!cancelled) return tooLate;
      } else {
        await backend.stopThread(this.options.newId(), threadId);
      }
    } catch (error) {
      return this.failed("cancel_last_action", error);
    }
    return { status: "cancelled", action: "send_message", task: name };
  }

  /**
   * A followed task by its spoken name, else any thread by its title. With `archived`, an
   * archived thread is found too, when no active one fits.
   */
  private findTask(
    shell: ShellState,
    reference: string,
    { archived = false } = {},
  ): { kind: "found"; thread: Thread; name: string } | { kind: "other"; result: ToolResult } {
    const followed = this.findFollowed(reference);
    if (followed.kind === "found") {
      const thread = shell.threads.get(followed.task.threadId);
      if (thread === undefined) return { kind: "other", result: { error: "unknown_task" } };
      return { kind: "found", thread, name: followed.task.spokenName };
    }
    // Several followed tasks fit: the user picks among them before any other thread.
    if (followed.result.status === "ambiguous_task") return followed;
    let match = findThread(shell, reference, shell.topLevelThreads());
    // A bare project name finds its project's only archived thread, never a list of them.
    if (match.kind === "none" && archived) {
      const inArchive = findThread(shell, reference, shell.archivedThreads());
      if (!(inArchive.kind === "ambiguous" && namesAProject(shell, reference))) match = inArchive;
    }
    if (match.kind === "none") {
      const latest = shell.topLevelThreads().slice(0, LISTED_THREADS);
      const threads = latest.map((thread) => thread.title);
      return { kind: "other", result: { ...followed.result, threads } };
    }
    if (match.kind === "ambiguous") return { kind: "other", result: match.result };
    return { kind: "found", thread: match.thread, name: match.thread.title };
  }

  /** By spoken name; when no name fits, by spoken name and project title together. */
  private findFollowed(
    reference: string,
  ): { kind: "found"; task: FollowedTask } | { kind: "other"; result: ToolResult } {
    const tasks = this.options.registry.followedTasks();
    const projects = this.options.shell()?.projects;
    const byName = findByName(reference, tasks, (task) => task.spokenName);
    const match =
      byName.kind === "none"
        ? findByName(
            reference,
            tasks,
            (task) => `${task.spokenName} ${projects?.get(task.projectId)?.title ?? ""}`,
          )
        : byName;
    if (match.kind === "found") return { kind: "found", task: match.item };
    if (match.kind === "ambiguous") {
      return {
        kind: "other",
        result: { status: "ambiguous_task", choices: match.items.map((task) => task.spokenName) },
      };
    }
    return {
      kind: "other",
      result: { error: "unknown_task", followed: tasks.map((task) => task.spokenName) },
    };
  }

  private takenNames(): string[] {
    return this.options.registry.followedTasks().map((task) => task.spokenName);
  }

  private follow(
    task: Pick<FollowedTask, "threadId" | "projectId" | "spokenName" | "origin"> &
      Partial<Pick<FollowedTask, "lastAnnouncedState" | "lastEventKey">>,
  ) {
    this.options.registry.follow({
      lastAnnouncedState: null,
      lastEventKey: null,
      ...task,
      cursor: null,
      followedAt: new Date(this.options.clock.now()).toISOString(),
    });
  }

  private failed(tool: string, error: unknown): ToolResult {
    this.options.log(`t3-voice: T3 refused ${tool} (${errorKind(error)}).`);
    return { error: "t3_failed" };
  }
}

function onlyWaiting(
  shell: ShellState,
  registry: TaskRegistry,
): { kind: "found"; thread: Thread; name: string } | { kind: "other"; result: ToolResult } {
  const waiting = shell
    .topLevelThreads()
    .filter(
      (thread) => thread.pendingRequest !== null || openDecisions(registry, thread).length > 0,
    );
  const [only] = waiting;
  if (only === undefined) return { kind: "other", result: { status: "nothing_waits" } };
  if (waiting.length === 1) return { kind: "found", thread: only, name: only.title };
  const choices = waiting.map((thread) => thread.title);
  return { kind: "other", result: { status: "ambiguous_task", choices } };
}

function askedBy(waiting: WaitingRequest): ToolResult {
  return waiting.kind === "found"
    ? { task: waiting.name, ...spokenRequest(waiting.request) }
    : waiting.result;
}

/** A request as the voice model gets it: no ids. */
function spokenRequest(request: AgentRequest): ToolResult {
  if (request.type === "permission") {
    const { permission, prompt, reason } = request;
    return { permission, prompt, reason };
  }
  return {
    questions: request.questions.map((question) => ({
      question: question.text,
      options: question.options.map((option) => option.label),
      several_options: question.multiSelect,
      free_answer: question.allowsFreeAnswer,
    })),
  };
}

/** What T3 expects for what the user said, or null when it is no clear answer to the question. */
function answerTo(question: RequestQuestion, said: string[]): string | string[] | null {
  const matches = said.map((text) => findByName(text, question.options, (option) => option.label));
  const values = matches.flatMap((match) => (match.kind === "found" ? [match.item.value] : []));
  const [first] = said;
  if (said.length === 1 && matches[0]?.kind === "none" && question.allowsFreeAnswer) {
    return first ?? null;
  }
  if (values.length === 0 || values.length !== said.length) return null;
  if (question.multiSelect) return values;
  return values.length === 1 ? (values[0] ?? null) : null;
}

function isListOfTexts(value: unknown): value is string[][] {
  return (
    Array.isArray(value) &&
    value.every((each) => Array.isArray(each) && each.every((text) => nonEmptyText(text) !== null))
  );
}

type ThreadMatch =
  | { kind: "found"; thread: Thread }
  | { kind: "ambiguous"; result: ToolResult }
  | { kind: "none" };

/**
 * One of `threads` by its title; when no title fits, by its title and project together. Two
 * threads with one title are then offered as "Fix tests sur Joombo", which finds one when
 * repeated.
 */
function findThread(shell: ShellState, reference: string, threads: Thread[]): ThreadMatch {
  const projectOf = (thread: Thread) => shell.projects.get(thread.projectId)?.title ?? "";
  const byTitle = findByName(reference, threads, (thread) => thread.title);
  const match =
    byTitle.kind === "none"
      ? findByName(reference, threads, (thread) => `${thread.title} ${projectOf(thread)}`)
      : byTitle;
  if (match.kind === "none") return { kind: "none" };
  if (match.kind === "found") return { kind: "found", thread: match.item };
  const choices = match.items.map((thread) => {
    const shared = match.items.some(
      (other) => other !== thread && keyOf(other.title) === keyOf(thread.title),
    );
    return shared ? `${thread.title} sur ${projectOf(thread)}` : thread.title;
  });
  return { kind: "ambiguous", result: { status: "ambiguous_task", choices } };
}

/** True when every word of `reference` is in a project's title: "Joombo", "sur Joombo". */
function namesAProject(shell: ShellState, reference: string): boolean {
  return (
    findByName(reference, [...shell.projects.values()], (project) => project.title).kind !== "none"
  );
}

/** What start_task chose before it launches: the same after a "oui". */
interface Launch {
  shell: ShellState;
  project: Project;
  prompt: string;
  provider: Provider;
  model: ModelSelection;
  effort: LaunchThreadRequest["effort"];
  effortLabel: string | null;
  runtimeMode: string;
  proposedName: string | null;
}

type ProjectMatch = { kind: "found"; project: Project } | { kind: "other"; result: ToolResult };

/**
 * The project the user named, by its title or its folder's name. Several projects can share
 * a title (three "joombo"): the user then picks one by its folder name.
 */
function findProject(shell: ShellState, name: string, folder: string | null): ProjectMatch {
  const projects = [...shell.projects.values()];
  if (folder !== null) {
    const inFolder = projects.filter((project) => keyOf(folderOf(project)) === keyOf(folder));
    const [only] = inFolder;
    if (inFolder.length === 1 && only !== undefined) return { kind: "found", project: only };
  }
  const byTitle = findByName(name, projects, (project) => project.title);
  const match = byTitle.kind === "none" ? findByName(name, projects, folderOf) : byTitle;
  if (match.kind === "found") return { kind: "found", project: match.item };
  if (match.kind === "ambiguous") {
    return {
      kind: "other",
      result: { status: "ambiguous_project", choices: match.items.map(folderOf) },
    };
  }
  const titles = [...new Set(projects.map((project) => project.title))].sort();
  return { kind: "other", result: { error: "unknown_project", projects: titles } };
}

type ModelMatch =
  | { kind: "found"; provider: Provider; model: ModelSelection }
  | { kind: "other"; result: ToolResult };

/** Null when T3 does not offer the model, or no longer. */
function offeredSelection(config: T3Config, choice: ModelChoice | null): ModelSelection | null {
  if (choice === null) return null;
  const provider = config.providers.find(
    (each) => each.enabled && each.instanceId === choice.instanceId,
  );
  if (!provider?.models.some((model) => model.slug === choice.model)) return null;
  return { providerInstanceId: choice.instanceId, model: choice.model };
}

/**
 * The agent and model the user named. What they did not name comes from their usual model,
 * then the project's default, then T3's default, then the agent's first model.
 */
function chooseModel(
  config: T3Config,
  project: Project,
  usual: ModelSelection | null,
  agentName: string | null,
  modelName: string | null,
): ModelMatch {
  const providers = config.providers.filter((provider) => provider.enabled);
  const defaults = [usual, project.defaultModel, config.defaultModel].filter(
    (selection) => selection !== null,
  );
  const usedByDefaults = (candidate: Provider) =>
    defaults.some((selection) => selection.providerInstanceId === candidate.instanceId);
  let provider: Provider | undefined;
  if (agentName === null && modelName !== null) {
    // A model named alone tells the agent: "Sonnet" is a Claude model.
    const offers = providers.flatMap((each) =>
      each.models.map((model) => ({ provider: each, model })),
    );
    const match = findModel(modelName, offers, (offer) => offer.model);
    if (
      match.kind === "ambiguous" &&
      new Set(match.items.map(({ model }) => model.slug)).size > 1
    ) {
      // Several models fit ("claude" with Opus and Sonnet): the user must pick one. The
      // agent goes with each choice, since two agents can give a model the same name.
      return { kind: "other", result: ambiguousModel(match.items) };
    }
    // The same model offered by two instances of an agent: the one the defaults use.
    const offer =
      match.kind === "found"
        ? match.item
        : match.kind === "ambiguous"
          ? preferred(match.items, (each) => usedByDefaults(each.provider))
          : undefined;
    if (offer === undefined) return { kind: "other", result: unknownModel(providers) };
    return {
      kind: "found",
      provider: offer.provider,
      model: { providerInstanceId: offer.provider.instanceId, model: offer.model.slug },
    };
  }
  if (agentName === null) {
    provider = defaults
      .map((selection) =>
        providers.find((each) => each.instanceId === selection.providerInstanceId),
      )
      .find((each) => each !== undefined);
  } else {
    const match = findByName(
      agentName,
      providers,
      (candidate) =>
        `${candidate.displayName} ${DRIVER_NAMES[candidate.driver] ?? candidate.driver}`,
    );
    // Two instances of one agent: the one the defaults use, or else the first.
    provider =
      match.kind === "found"
        ? match.item
        : match.kind === "ambiguous"
          ? preferred(match.items, usedByDefaults)
          : undefined;
  }
  if (provider === undefined) {
    return {
      kind: "other",
      result: { error: "unknown_agent", agents: providers.map((each) => each.displayName) },
    };
  }

  const models = provider.models;
  let slug: string | undefined;
  if (modelName === null) {
    const instanceId = provider.instanceId;
    slug =
      defaults.find((selection) => selection.providerInstanceId === instanceId)?.model ??
      models[0]?.slug;
  } else {
    const match = findModel(modelName, models, (model) => model);
    if (match.kind === "ambiguous") {
      const named = provider;
      return {
        kind: "other",
        result: ambiguousModel(match.items.map((model) => ({ provider: named, model }))),
      };
    }
    slug = match.kind === "found" ? match.item.slug : undefined;
  }
  if (slug === undefined) return { kind: "other", result: unknownModel(providers) };
  return {
    kind: "found",
    provider,
    model: { providerInstanceId: provider.instanceId, model: slug },
  };
}

function unknownModel(providers: Provider[]): ToolResult {
  const agents = providers.map((provider) => ({
    agent: provider.displayName,
    models: provider.models.map((model) => model.name),
  }));
  return { error: "unknown_model", agents };
}

type EffortMatch =
  | { kind: "found"; effort: LaunchThreadRequest["effort"]; label: string | null }
  | { kind: "other"; result: ToolResult };

/** `usual` is the level the user set for the model, or null. */
function chooseEffort(
  provider: Provider,
  slug: string,
  effortName: string | null,
  usual: string | null,
): EffortMatch {
  const setting = provider.models.find((model) => model.slug === slug)?.effort ?? null;
  const levels = setting?.levels ?? [];
  const usualLevel = levels.find(({ value }) => value === usual);
  if (effortName === null && setting !== null && usualLevel !== undefined) {
    const { value, label } = usualLevel;
    return { kind: "found", effort: { id: setting.id, value }, label };
  }
  if (effortName === null) {
    const level = levels.find(({ value }) => value === setting?.defaultLevel);
    return { kind: "found", effort: null, label: level?.label ?? null };
  }
  const match = findByName(effortName, levels, ({ label, value }) => `${label} ${value}`);
  if (setting === null || match.kind !== "found") {
    const efforts = levels.map(({ label }) => label);
    return {
      kind: "other",
      result: { error: "unknown_effort", model: modelName(provider, slug), efforts },
    };
  }
  const { value, label } = match.item;
  return { kind: "found", effort: { id: setting.id, value }, label };
}

/** The answer when several models fit: the user must pick one, by its agent and model. */
function ambiguousModel(offers: Array<{ provider: Provider; model: ProviderModel }>): ToolResult {
  const choices = offers.map((each) => ({
    agent: each.provider.displayName,
    model: each.model.name,
  }));
  return { status: "ambiguous_model", choices };
}

/**
 * The items whose model the user named, by its name or slug, short versions kept whole. A
 * name without a version ("Sonnet") means the newest one, which T3 lists first.
 */
function findModel<T>(
  modelName: string,
  items: T[],
  modelOf: (item: T) => ProviderModel,
): NameMatch<T> {
  const match = findByName(joinShortVersions(modelName), items, (item) => {
    const model = modelOf(item);
    return joinShortVersions(`${model.name} ${model.slug}`);
  });
  if (match.kind !== "ambiguous") return match;
  const withoutVersion = match.items.map((item) => modelOf(item).name.replace(/[\d.]+/g, ""));
  const [newest] = match.items;
  if (newest === undefined || new Set(withoutVersion).size > 1) return match;
  const offers = match.items.filter((item) => modelOf(item).slug === modelOf(newest).slug);
  return offers.length === 1
    ? { kind: "found", item: newest }
    : { kind: "ambiguous", items: offers };
}

/**
 * Makes a short version number one word: "5.5" and "5-5" give "55", so "Opus 5.5" is not
 * "Opus 5". A longer number, like the date in "sonnet-4-20250514", stays a word of its own.
 */
function joinShortVersions(text: string): string {
  return text.replace(/(?<!\d)(\d)[.,-](\d)(?!\d)/g, "$1$2");
}

/** The first item `prefer` accepts, else the first item. */
function preferred<T>(items: T[], prefer: (item: T) => boolean): T | undefined {
  return items.find(prefer) ?? items[0];
}

function modelName(provider: Provider, slug: string): string {
  return provider.models.find((model) => model.slug === slug)?.name ?? slug;
}

/** The project's title, or its folder's name when another project has the same title. */
function spokenProject(shell: ShellState, project: Project): string {
  const shared = [...shell.projects.values()].some(
    (other) => other.id !== project.id && keyOf(other.title) === keyOf(project.title),
  );
  return shared ? folderOf(project) : project.title;
}

/** The last part of the project's folder ("joombo-ux-dev"): what tells same-titled projects apart. */
function folderOf(project: Project): string {
  return project.workspaceRoot.split("/").filter(Boolean).at(-1) ?? project.title;
}

/** A non-empty string, trimmed, or null. */
function nonEmptyText(value: unknown): string | null {
  return typeof value === "string" && value.trim() !== "" ? value.trim() : null;
}

function optionalText(value: unknown): boolean {
  return value === undefined || value === null || typeof value === "string";
}
