// T3's threads on the app's screens: the list, one open thread, and what the user does there
// by hand. A tap acts at once: only what is said needs a "oui" (see confirmations.ts).

import {
  type FocusReason,
  type Message,
  type MessagePage,
  type ModelChoice,
  type ModelList,
  type NewMessage,
  type NewThread,
  type OpenThreadEvent,
  type PendingAgentRequest,
  type Subagent,
  type ThreadItem,
  type ThreadList,
  type ThreadListEvent,
  type Threads,
  ThreadsError,
  type ThreadWatcher,
} from "../ports/apiServer.ts";
import type { ImageFiles } from "../ports/imageFiles.ts";
import {
  type AgentRequest,
  type Attachment,
  type ImageFile,
  InvalidAttachmentError,
  type LaunchThreadRequest,
  type ModelOption,
  type ModelSelection,
  type ModelSettings,
  type RequestAnswers,
  type T3Backend,
  type T3Config,
  type Thread,
  type ThreadEvent,
  type ThreadMessage,
} from "../ports/t3Backend.ts";
import { activityStateOf, type Decisions, openDecisions } from "./activity.ts";
import { readingStatusOf } from "./awareness.ts";
import type { DecisionAnswers } from "./decisionAnswers.ts";
import type { ShellState } from "./shellState.ts";
import { keyOf } from "./spokenNames.ts";
import type { ThreadLauncher } from "./threadLauncher.ts";

export interface AppThreadsOptions {
  backend: T3Backend;
  registry: Decisions;
  /** The current T3 state, or null while the companion is not connected to T3. */
  shell(): ShellState | null;
  launcher: ThreadLauncher;
  decisionAnswers: DecisionAnswers;
  imageFiles: ImageFiles;
  /** What the threads that wait ask, by request id: null until T3 gives it. */
  requests(): ReadonlyMap<string, AgentRequest | null>;
  /** A new unique id, for T3 command and message ids. */
  newId(): string;
}

interface WatchedList {
  watcher: ThreadWatcher<ThreadListEvent>;
  /** What was last sent of each thread; null for one that is not in the list. */
  told: Map<string, string | null>;
}

interface OpenThread {
  threadId: string;
  watcher: ThreadWatcher<OpenThreadEvent>;
  /** The kinds of the steps under way, by id, the last started last. */
  steps: Map<string, string>;
  request: PendingAgentRequest | null;
  /** The last thread and "doing" sent, or null before the snapshot. */
  told: { thread: string; doing: string | null } | null;
}

const THREADS_PER_PAGE = 60;
const MESSAGES_PER_PAGE = 40;

/** The options that hold a model's reasoning effort, for one agent or the other. */
export const EFFORT_OPTIONS = new Set(["reasoningEffort", "effort"]);

const AT_WORK = new Set<ThreadItem["state"]>([
  "running",
  "waiting_for_input",
  "waiting_for_approval",
]);

/** What an agent does, by the kind of its current step. */
const DOING: Record<string, string> = {
  reasoning: "Réfléchit",
  assistant_message: "Écrit",
  command_execution: "Lance une commande",
  file_change: "Modifie un fichier",
  file_search: "Cherche dans les fichiers",
  web_search: "Cherche sur le web",
  dynamic_tool: "Utilise un outil",
  subagent: "Fait travailler un sous-agent",
  proposed_plan: "Prépare un plan",
  todo_list: "Met à jour son plan",
  compaction: "Résume la conversation",
};

/** A Markdown image. Agents also write paths with spaces, which strict Markdown refuses. */
const MARKDOWN_IMAGE = /!\[[^\]]*\]\(\s*<?([^)>\n]+?)>?(?:\s+"[^"\n]*")?\s*\)/g;

export class AppThreads implements Threads {
  private readonly options: AppThreadsOptions;
  private readonly lists = new Set<WatchedList>();
  private readonly opened = new Set<OpenThread>();
  /** The images of the messages the app received, by thread id: it can load no other file. */
  private readonly images = new Map<string, Set<string>>();

  constructor(options: AppThreadsOptions) {
    this.options = options;
  }

  list(search: string, before: string | null): ThreadList {
    const shell = this.shell();
    const wanted = keyOf(search);
    const threads = shell
      .topLevelThreads()
      .map((thread) => ({ thread, cursor: `${thread.updatedAt} ${thread.id}` }))
      .sort((a, b) => b.cursor.localeCompare(a.cursor))
      .filter(
        ({ thread, cursor }) =>
          (before === null || cursor.localeCompare(before) < 0) &&
          keyOf(`${thread.title} ${shell.projects.get(thread.projectId)?.title ?? ""}`).includes(
            wanted,
          ),
      );
    const page = threads.slice(0, THREADS_PER_PAGE);
    return {
      threads: page.map(({ thread }) => this.itemOf(shell, thread)),
      older: threads.length > page.length ? (page.at(-1)?.cursor ?? null) : null,
    };
  }

  watch(watcher: ThreadWatcher<ThreadListEvent>): () => void {
    const list = { watcher, told: new Map() };
    this.lists.add(list);
    return () => this.lists.delete(list);
  }

  /** Shows a thread on the phone's screen. */
  focus(threadId: string, reason: FocusReason): void {
    for (const { watcher } of this.lists) {
      watcher.send({ event: "focus", data: { threadId, reason } });
    }
  }

  /** Call it after each change of the thread, or of what it asks the user. */
  threadChanged(threadId: string): void {
    const shell = this.options.shell();
    if (shell === null) return;
    for (const open of this.opened) if (open.threadId === threadId) this.refresh(open);
    const thread = shell.threads.get(threadId);
    if (thread !== undefined && thread.parentThreadId !== null) {
      // It shows in the thread it works for.
      this.threadChanged(thread.parentThreadId);
      return;
    }
    const item = thread === undefined || thread.archived ? null : this.itemOf(shell, thread);
    const text = item === null ? null : withoutDate(item);
    for (const { watcher, told } of this.lists) {
      if (told.get(threadId) === text) continue;
      told.set(threadId, text);
      watcher.send(
        item === null
          ? { event: "removed", data: { id: threadId } }
          : { event: "thread", data: item },
      );
    }
  }

  /** T3 started its state over: what changed meanwhile is unknown. */
  stateReplaced(): void {
    for (const { watcher } of this.lists) watcher.end();
    this.lists.clear();
  }

  async open(threadId: string, watcher: ThreadWatcher<OpenThreadEvent>): Promise<() => void> {
    const request = await this.requestOf(this.thread(threadId));
    const open: OpenThread = { threadId, watcher, steps: new Map(), request, told: null };
    this.opened.add(open);
    const stop = await this.options.backend.followThread(threadId, {
      onEvent: (event) => this.receive(open, event),
      onEnd: () => {
        this.opened.delete(open);
        watcher.end();
      },
    });
    return () => {
      this.opened.delete(open);
      stop();
    };
  }

  private receive(open: OpenThread, event: ThreadEvent) {
    const { threadId, watcher, steps } = open;
    switch (event.type) {
      case "snapshot": {
        const shell = this.options.shell();
        const current = shell?.threads.get(threadId);
        // T3 just went away: this stream ends too.
        if (shell === null || current === undefined) return;
        const thread = this.itemOf(shell, current);
        const messages = this.shown(threadId, event.messages);
        const page = messages.slice(-MESSAGES_PER_PAGE);
        for (const { id, kind, running } of event.steps) if (running) steps.set(id, kind);
        const doing = doingOf(current, steps);
        open.told = { thread: withoutDate(thread), doing };
        const older = messages.length > page.length ? (page[0]?.id ?? null) : null;
        const { request } = open;
        watcher.send({
          event: "snapshot",
          data: { thread, messages: page, older, request, doing },
        });
        // The request may have changed since it was read.
        this.refresh(open);
        return;
      }
      case "message":
        for (const data of this.shown(threadId, [event.message])) {
          watcher.send({ event: "message", data });
        }
        return;
      case "step":
        if (event.step.running) steps.set(event.step.id, event.step.kind);
        else steps.delete(event.step.id);
        this.refresh(open);
    }
  }

  /** Sends what changed of the thread itself. */
  private refresh(open: OpenThread) {
    const shell = this.options.shell();
    const thread = shell?.threads.get(open.threadId);
    if (shell === null || thread === undefined || open.told === null) return;
    const { watcher, told } = open;
    const item = this.itemOf(shell, thread);
    if (told.thread !== withoutDate(item)) {
      told.thread = withoutDate(item);
      watcher.send({ event: "thread", data: item });
    }
    const doing = doingOf(thread, open.steps);
    if (told.doing !== doing) {
      told.doing = doing;
      watcher.send({ event: "doing", data: { doing } });
    }
    const pendingId = thread.pendingRequest?.id;
    if (pendingId === open.request?.id) return;
    // Held until it is read, so that the changes meanwhile do not read it again.
    open.request = pendingId === undefined ? null : { id: pendingId, type: "answer_in_t3" };
    this.requestOf(thread).then((request) => {
      if (open.request?.id !== pendingId || !this.opened.has(open)) return;
      open.request = request;
      watcher.send({ event: "request", data: { request } });
    });
  }

  private async requestOf(thread: Thread): Promise<PendingAgentRequest | null> {
    const pending = thread.pendingRequest;
    if (pending === null) return null;
    const request = pending.userOnly
      ? null
      : await this.options.backend.readRequest(thread.id, pending.id).catch(() => null);
    return { id: pending.id, ...(request ?? { type: "answer_in_t3" }) };
  }

  async olderMessages(threadId: string, before: string): Promise<MessagePage> {
    this.thread(threadId);
    const page = await this.options.backend.readThread(threadId, {
      limit: MESSAGES_PER_PAGE,
      before,
    });
    return { messages: this.shown(threadId, page.messages), older: page.olderCursor };
  }

  async send(threadId: string, message: NewMessage): Promise<{ messageId: string }> {
    const { backend, decisionAnswers, newId } = this.options;
    const thread = this.thread(threadId);
    const { text, attachments, mode, model, decisions } = message;
    const settings = model === null ? null : settingsFor(await backend.getConfig(), model, thread);
    const messageId = message.commandId ?? newId();
    const answers = decisions.length > 0;
    if (answers && !decisionAnswers.take(messageId, this.thread(threadId), decisions)) {
      throw new ThreadsError("no_longer_waits");
    }
    try {
      await backend.sendMessage({
        commandId: messageId,
        threadId,
        messageId,
        text,
        attachments,
        mode,
        model: settings,
      });
    } catch (error) {
      if (answers) decisionAnswers.release(threadId);
      orInvalidAttachment(error);
    }
    return { messageId };
  }

  async start(thread: NewThread): Promise<{ threadId: string }> {
    const { backend, launcher, newId } = this.options;
    const { projectId, text, attachments, model } = thread;
    const shell = this.shell();
    const project = shell.projects.get(projectId);
    if (project === undefined) throw new ThreadsError("not_found");
    const config = await backend.getConfig();
    const choice = model ?? choiceOf(project.defaultModel ?? config.defaultModel);
    if (choice === null) throw new ThreadsError("unknown_model");
    const launch = {
      projectId,
      ...pickModel(config, choice),
      runtimeMode: config.defaultRuntimeMode,
      prompt: text,
      attachments,
    };
    const place = await launcher.chooseWorkspace(shell, project, null);
    return launcher
      .launch(
        launch,
        place.kind === "ok" ? place : launcher.shareFolder(project),
        thread.commandId ?? newId(),
      )
      .catch(orInvalidAttachment);
  }

  async stop(threadId: string): Promise<void> {
    await this.options.backend.stopThread(this.options.newId(), this.thread(threadId).id);
  }

  async settle(threadId: string): Promise<void> {
    await this.options.backend.settleThread(this.options.newId(), this.thread(threadId).id);
  }

  async answer(
    threadId: string,
    requestId: string,
    answers: Record<string, string[]>,
    attachments: Record<string, Attachment[]>,
  ): Promise<void> {
    const thread = this.waitingThread(threadId, requestId);
    const request = await this.options.backend.readRequest(thread.id, requestId);
    if (request?.type !== "questions") throw new ThreadsError("invalid_answers");
    const byQuestion: RequestAnswers = {};
    for (const { id, multiSelect } of request.questions) {
      const said = answers[id] ?? [];
      const [first] = said;
      if (first !== undefined) byQuestion[id] = multiSelect ? said : first;
      else if (!attachments[id]?.length) throw new ThreadsError("invalid_answers");
    }
    const { backend, newId } = this.options;
    await backend
      .respondToRequest(newId(), threadId, requestId, { answers: byQuestion, attachments })
      .catch(orInvalidAttachment);
  }

  async decide(threadId: string, requestId: string, decision: "accept" | "decline"): Promise<void> {
    this.waitingThread(threadId, requestId);
    await this.options.backend.respondToRequest(this.options.newId(), threadId, requestId, {
      decision,
    });
  }

  async models(): Promise<ModelList> {
    const shell = this.shell();
    const config = await this.options.backend.getConfig();
    const projects = new Set([
      ...shell.topLevelThreads().map((thread) => thread.projectId),
      ...shell.projects.keys(),
    ]);
    return {
      agents: config.providers
        .filter((provider) => provider.enabled)
        .map(({ instanceId, driver, displayName, models }) => ({
          instanceId,
          driver,
          name: displayName,
          models: models.map(({ slug, name, effort, legacy }, index) => ({
            model: slug,
            name,
            older:
              legacy ||
              models.slice(0, index).some((newer) => familyOf(newer.name) === familyOf(name)),
            efforts: effort?.levels ?? [],
            defaultEffort: effort?.defaultLevel ?? null,
          })),
        })),
      projects: [...projects].flatMap((id) => {
        const project = shell.projects.get(id);
        if (project === undefined) return [];
        return [{ id, title: project.title, defaultModel: choiceOf(project.defaultModel) }];
      }),
      defaultModel: choiceOf(config.defaultModel),
    };
  }

  async image(threadId: string, source: string): Promise<ImageFile> {
    const { projectId, worktreePath } = this.thread(threadId);
    if (!this.images.get(threadId)?.has(source)) throw new ThreadsError("not_found");
    const folder = worktreePath ?? this.shell().projects.get(projectId)?.workspaceRoot ?? "/";
    return found(await this.options.imageFiles.read(source, folder));
  }

  async attachedImage(id: string): Promise<ImageFile> {
    this.shell();
    return found(await this.options.backend.readAttachedImage(id));
  }

  async attach(name: string, image: ImageFile): Promise<Attachment> {
    this.shell();
    return this.options.backend.uploadImage(name, image);
  }

  async detach(id: string): Promise<void> {
    this.shell();
    await this.options.backend.deleteUpload(id);
  }

  private shell(): ShellState {
    const shell = this.options.shell();
    if (shell === null) throw new ThreadsError("t3_unavailable");
    return shell;
  }

  private thread(id: string): Thread {
    return found(this.shell().threads.get(id) ?? null);
  }

  private waitingThread(threadId: string, requestId: string): Thread {
    const thread = this.thread(threadId);
    if (thread.pendingRequest?.id !== requestId) throw new ThreadsError("no_longer_waits");
    return thread;
  }

  private itemOf(shell: ShellState, thread: Thread): ThreadItem {
    const { registry } = this.options;
    const project = shell.projects.get(thread.projectId);
    const state = stateOf(registry, thread);
    const request = this.options.requests().get(thread.pendingRequest?.id ?? "");
    return {
      id: thread.id,
      title: thread.title,
      project: project === undefined ? null : { id: project.id, title: project.title },
      state,
      updatedAt: thread.updatedAt,
      model: modelOf(thread),
      branch: thread.branch,
      decisions: openDecisions(registry, thread),
      asks: request?.type === "questions" ? (request.questions[0]?.text ?? null) : null,
      error: state === "failed" ? (thread.lastError?.message ?? null) : null,
      agents: this.subagentsAtWork(shell, thread.id),
      readOnly: thread.readOnly,
    };
  }

  private subagentsAtWork(shell: ShellState, threadId: string): Subagent[] {
    const atWork = shell
      .subagentsOf(threadId)
      .map((thread) => ({ thread, state: stateOf(this.options.registry, thread) }))
      .filter(({ state }) => AT_WORK.has(state))
      .sort((a, b) => (a.thread.runStartedAt ?? "").localeCompare(b.thread.runStartedAt ?? ""));
    const ids = new Set(atWork.map(({ thread }) => thread.id));
    return atWork.map(({ thread, state }) => {
      const parentId = thread.parentThreadId as string;
      return {
        id: thread.id,
        // The subagent that started it may have finished before it.
        parentId: ids.has(parentId) ? parentId : threadId,
        title: thread.title,
        state,
        model: modelOf(thread),
        startedAt: thread.runStartedAt,
        readOnly: thread.readOnly,
      };
    });
  }

  /** The messages as the app shows them, without T3's own. */
  private shown(threadId: string, messages: ThreadMessage[]): Message[] {
    const images = this.images.get(threadId) ?? new Set();
    this.images.set(threadId, images);
    return messages.flatMap(({ id, role, text, createdAt, streaming, images: attachments }) => {
      if (role === "system") return [];
      for (const [, source] of text.matchAll(MARKDOWN_IMAGE)) images.add(source as string);
      return [{ id, role, text, createdAt, streaming, attachments }];
    });
  }
}

function found<T>(value: T | null): T {
  if (value === null) throw new ThreadsError("not_found");
  return value;
}

function orInvalidAttachment(error: unknown): never {
  throw error instanceof InvalidAttachmentError ? new ThreadsError("invalid_attachment") : error;
}

/** A running thread's date moves all the time: alone, it is not worth an event. */
function withoutDate(item: ThreadItem): string {
  return JSON.stringify({ ...item, updatedAt: null });
}

function choiceOf(settings: ModelSettings | null): ModelChoice | null {
  if (settings === null) return null;
  const { providerInstanceId, model, options } = settings;
  return { instanceId: providerInstanceId, model, effort: effortOf(options) };
}

function effortOf(options: ModelOption[]): string | null {
  const effort = options.find((option) => EFFORT_OPTIONS.has(option.id));
  return effort === undefined ? null : String(effort.value);
}

function modelOf({ providerInstanceId, model, modelOptions }: Thread): ModelChoice {
  return { instanceId: providerInstanceId, model, effort: effortOf(modelOptions) };
}

/** Subagents are not in the task list, so their state is only what T3 says of their run. */
function stateOf(registry: Decisions, thread: Thread): ThreadItem["state"] {
  if (thread.parentThreadId === null) return activityStateOf(registry, thread) ?? "idle";
  const status = readingStatusOf(thread);
  return status === "queued" ? "idle" : status;
}

/** `steps`: the kinds of the steps under way, the last started last. */
function doingOf(thread: Thread, steps: Map<string, string>): string | null {
  if (readingStatusOf(thread) !== "running") return null;
  return DOING[[...steps.values()].at(-1) ?? ""] ?? "Travaille";
}

/** "Claude Opus 5.6" and "Claude Opus 5.5" are one family. T3 lists the newest one first. */
function familyOf(modelName: string): string {
  return modelName.replace(/[\d.]+/g, "");
}

/** The model the user picked, in T3's words. */
function pickModel(
  config: T3Config,
  { instanceId, model: slug, effort }: ModelChoice,
): { model: ModelSelection; effort: LaunchThreadRequest["effort"] } {
  const provider = config.providers.find((each) => each.enabled && each.instanceId === instanceId);
  const offered = provider?.models.find((each) => each.slug === slug);
  if (offered === undefined) throw new ThreadsError("unknown_model");
  const model = { providerInstanceId: instanceId, model: slug };
  if (effort === null) return { model, effort: null };
  const setting = offered.effort;
  if (setting === null || !setting.levels.some(({ value }) => value === effort)) {
    throw new ThreadsError("unknown_effort");
  }
  return { model, effort: { id: setting.id, value: effort } };
}

/** The user picks a model and an effort: the other options of a model the thread keeps stay. */
function settingsFor(config: T3Config, choice: ModelChoice, thread: Thread): ModelSettings {
  const { model, effort } = pickModel(config, choice);
  const same = thread.providerInstanceId === choice.instanceId && thread.model === choice.model;
  const others = same ? thread.modelOptions.filter((option) => !EFFORT_OPTIONS.has(option.id)) : [];
  return { ...model, options: effort === null ? others : [...others, effort] };
}
