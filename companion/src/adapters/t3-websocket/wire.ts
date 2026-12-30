// Translation from T3's wire shapes (orchestration protocol 2) to the companion's own types.
//
// T3 adds fields often and marks many as optional ("absent from older servers"), so every
// reader below tolerates missing fields and ignores unknown ones.

import { EFFORT_OPTIONS } from "../../core/appThreads.ts";
import { LIVE_RUN_STATUSES } from "../../core/awareness.ts";
import type {
  AgentRequest,
  BackgroundTask,
  EffortSetting,
  LaunchThreadRequest,
  ModelSettings,
  Project,
  RepositoryInfo,
  RequestResponse,
  SendMessageRequest,
  ShellEvent,
  T3Config,
  Thread,
  ThreadEvent,
  ThreadMessage,
  ThreadStep,
} from "../../ports/t3Backend.ts";

/** T3's `defaultThreadEnvMode` values, in the companion's words. */
const THREAD_ENV_MODES: Record<string, Project["newThreadWorkspace"]> = {
  local: "project_folder",
  worktree: "new_worktree",
};

/** What T3 records as the origin of the threads and messages the companion sends. */
const CREATION_SOURCE = "mobile";

/** Untyped JSON as received from T3. Readers check each field they use. */
// biome-ignore lint/suspicious/noExplicitAny: wire JSON is checked field by field.
export type WireJson = any;

export function toProject(wire: WireJson): Project {
  return {
    id: String(wire.id),
    title: String(wire.title ?? ""),
    workspaceRoot: String(wire.workspaceRoot ?? ""),
    newThreadWorkspace: THREAD_ENV_MODES[wire.defaultThreadEnvMode] ?? null,
    defaultModel: toModelSettings(wire.defaultModelSelection),
  };
}

function toModelSettings(wire: WireJson): ModelSettings | null {
  // Older servers name the instance `provider`.
  const instanceId = wire?.instanceId ?? wire?.provider;
  if (typeof instanceId !== "string" || typeof wire?.model !== "string") return null;
  return { providerInstanceId: instanceId, model: wire.model, options: wire.options ?? [] };
}

export function toThread(wire: WireJson, location: "active" | "archive" = "active"): Thread {
  const pending = wire.pendingRuntimeRequest;
  const recovery = wire.limitRecovery;
  const backgroundTasks: WireJson[] = Array.isArray(wire.pendingBackgroundTasks)
    ? wire.pendingBackgroundTasks
    : [];
  return {
    id: String(wire.id),
    projectId: String(wire.projectId),
    title: String(wire.title ?? ""),
    status: String(wire.status ?? "idle"),
    activeRunStatus: wire.activityRunStatus ?? null,
    latestRunId: typeof wire.latestRunId === "string" ? wire.latestRunId : null,
    runStartedAt: wire.activityRunStartedAt ?? wire.latestRunStartedAt ?? null,
    latestRunSilent: wire.latestRunStopRequested === true || wire.latestRunQuiet === true,
    backgroundTasks: backgroundTasks.map((task) =>
      toBackgroundTask(task, wire.latestRunBackgroundWake === true),
    ),
    settled: wire.settledOverride === "settled",
    providerInstanceId: String(wire.providerInstanceId ?? wire.modelSelection?.instanceId ?? ""),
    model: String(wire.modelSelection?.model ?? ""),
    modelOptions: wire.modelSelection?.options ?? [],
    branch: wire.branch ?? null,
    worktreePath: wire.worktreePath ?? null,
    pendingRequest: pending
      ? { id: String(pending.id), kind: String(pending.kind), userOnly: pending.userOnly === true }
      : null,
    lastError: wire.lastError
      ? {
          message: String(wire.lastError),
          failureClass: wire.lastErrorClass ?? null,
          // T3 writes the limit recovery after the usage limit, so its time is the newer one.
          resumesAt: recovery?.resetAt ?? wire.usageLimitResetAt ?? null,
          autoResume: recovery?.autoResume === true,
        }
      : null,
    parentThreadId:
      wire.lineage?.relationshipToParent === "subagent"
        ? String(wire.lineage.parentThreadId)
        : null,
    readOnly:
      wire.lineage?.relationshipToParent === "subagent" && wire.creationSource === "provider",
    archived: location === "archive" || wire.archivedAt != null,
    updatedAt: String(wire.updatedAt ?? ""),
    // Older servers only have the date that the agent's wake-ups move too.
    lastUserMessageAt: wire.latestUserAuthoredMessageAt ?? wire.latestUserMessageAt ?? null,
  };
}

/**
 * `wake`: a monitor's line started the last run. T3 then holds the thread for its monitors
 * as if they were awaited, except its own pull request watches.
 */
function toBackgroundTask(wire: WireJson, wake: boolean): BackgroundTask {
  const ownWatch = String(wire.taskId).startsWith("pull-request-watch:");
  return {
    kind: String(wire.kind),
    description: wire.description ?? null,
    awaited: wire.awaited === true || (wake && wire.kind === "monitor" && !ownWatch),
    needsUserAction: wire.needsUserAction === true,
  };
}

export function toConfig(wire: WireJson): T3Config {
  const settings = wire.settings ?? {};
  const providers = Array.isArray(wire.providers) ? wire.providers : [];
  return {
    providers: providers.map((provider: WireJson) => ({
      instanceId: String(provider.instanceId),
      driver: String(provider.driver ?? ""),
      displayName: String(provider.displayName ?? provider.instanceId),
      enabled: provider.enabled !== false,
      status: String(provider.status ?? "unknown"),
      models: (Array.isArray(provider.models) ? provider.models : []).map((model: WireJson) => ({
        slug: String(model.slug),
        name: String(model.name ?? model.slug),
        effort: toEffortSetting(model.capabilities?.optionDescriptors ?? []),
        legacy: model.isLegacy === true,
      })),
    })),
    defaultRuntimeMode: String(settings.defaultRuntimeMode ?? "full-access"),
    defaultModel: toModelSettings(settings.defaultModelSelection),
  };
}

function toEffortSetting(options: WireJson[]): EffortSetting | null {
  const effort = options.find(
    (option) => EFFORT_OPTIONS.has(option.id) || option.role === "reasoning",
  );
  if (effort === undefined) return null;
  // T3 clients write these levels ("ultrathink") in the prompt: a launch does not take them.
  const levels: WireJson[] = effort.options.filter(
    (level: WireJson) => !effort.promptInjectedValues?.includes(level.id),
  );
  return {
    id: effort.id,
    levels: levels.map((level) => ({ value: level.id, label: level.label })),
    defaultLevel: effort.currentValue ?? levels.find((level) => level.isDefault)?.id ?? null,
  };
}

/** Returns null for items the companion does not use ("synchronized", unknown kinds). */
export function toShellEvent(item: WireJson): ShellEvent | null {
  switch (item?.kind) {
    case "snapshot": {
      // A snapshot naming `resolvedRepositoryIdentityRoots` is not a full snapshot: it only
      // refreshes repository metadata for a few projects and lists no threads. The companion
      // does not use that metadata, so it skips it.
      if (item.resolvedRepositoryIdentityRoots !== undefined) return null;
      const snapshot = item.snapshot ?? {};
      return {
        type: "snapshot",
        sequence: Number(snapshot.snapshotSequence ?? 0),
        projects: (snapshot.projects ?? []).map(toProject),
        threads: [
          ...(snapshot.threads ?? []).map((thread: WireJson) => toThread(thread, "active")),
          ...(snapshot.archivedThreads ?? []).map((thread: WireJson) =>
            toThread(thread, "archive"),
          ),
        ],
      };
    }
    case "project.updated":
      return { type: "project.updated", sequence: item.sequence, project: toProject(item.project) };
    case "project.removed":
      return {
        type: "project.removed",
        sequence: item.sequence,
        projectId: String(item.projectId),
      };
    case "thread.updated":
      return {
        type: "thread.updated",
        sequence: item.sequence,
        thread: toThread(item.thread, item.location === "archive" ? "archive" : "active"),
      };
    case "thread.removed":
      return {
        type: "thread.removed",
        sequence: item.sequence,
        threadId: String(item.threadId),
        fromArchive: item.location === "archive",
      };
    default:
      return null;
  }
}

/**
 * Reads `vcs.listRefs`. The default branch is the one origin/HEAD names (T3 marks it
 * `isDefault`), else main or master, else the current branch.
 */
export function toRepositoryInfo(wire: WireJson): RepositoryInfo {
  if (wire?.isRepo !== true) return { isGitRepository: false, defaultBranch: null };
  const refs: WireJson[] = Array.isArray(wire.refs) ? wire.refs : [];
  const local = refs.filter((ref) => ref?.isRemote !== true && typeof ref?.name === "string");
  const remoteDefault = refs.find((ref) => ref?.isRemote === true && ref.isDefault === true);
  const fromRemote =
    typeof remoteDefault?.name === "string"
      ? remoteDefault.name.slice(String(remoteDefault.remoteName ?? "origin").length + 1)
      : undefined;
  const branch =
    local.find((ref) => ref.isDefault === true)?.name ??
    (fromRemote || undefined) ??
    local.find((ref) => ref.name === "main" || ref.name === "master")?.name ??
    local.find((ref) => ref.current === true)?.name ??
    null;
  return { isGitRepository: true, defaultBranch: branch };
}

export function toLaunchThreadInput(request: LaunchThreadRequest): WireJson {
  const { workspace } = request;
  return {
    commandId: request.commandId,
    creationSource: CREATION_SOURCE,
    threadId: request.commandId,
    projectId: request.projectId,
    title: request.title,
    // The title is a seed: T3 writes the real one from the prompt.
    generateTitle: true,
    modelSelection: {
      instanceId: request.model.providerInstanceId,
      model: request.model.model,
      ...(request.effort === null ? {} : { options: [request.effort] }),
    },
    runtimeMode: request.runtimeMode,
    interactionMode: "default",
    workspaceStrategy:
      workspace.type === "new_worktree"
        ? // From origin's copy of the branch, fetched first; the local one when there is no remote.
          { type: "worktree", baseRef: workspace.baseBranch, startFromOrigin: true }
        : { type: "root" },
    initialMessage: {
      messageId: request.commandId,
      text: request.prompt,
      attachments: request.attachments,
    },
  };
}

export function toMessageDispatch(request: SendMessageRequest): WireJson {
  return {
    type: "message.dispatch",
    commandId: request.commandId,
    threadId: request.threadId,
    messageId: request.messageId,
    text: request.text,
    attachments: request.attachments,
    // T3 overwrites createdBy with "user" for every client.
    createdBy: "user",
    creationSource: CREATION_SOURCE,
    // T3 starts the message now on an idle thread, and queues it after an active run.
    // "steer" asks it to deliver the message into the active run instead.
    dispatchMode: { type: "start_immediately" },
    ...(request.mode === "steer" ? { deliveryIntent: "steer" } : {}),
    ...(request.model === null
      ? {}
      : {
          modelSelection: {
            instanceId: request.model.providerInstanceId,
            model: request.model.model,
            options: request.model.options,
          },
        }),
  };
}

/** What a request asks, from the turn item a thread projection keeps for it, or null. */
export function toAgentRequest(projection: WireJson, requestId: string): AgentRequest | null {
  const items: WireJson[] = projection.turnItems;
  const item = items.find((each) => each.requestId === requestId);
  switch (item?.type) {
    case "user_input_request":
      return {
        type: "questions",
        questions: item.questions.map((question: WireJson) => ({
          id: question.id,
          text: question.question,
          options: question.options.map((option: WireJson) => ({
            label: option.label,
            value: option.value ?? option.label,
          })),
          multiSelect: question.multiSelect === true,
          allowsFreeAnswer: question.allowCustomAnswer !== false,
        })),
      };
    case "approval_request":
      return {
        type: "permission",
        permission: item.requestKind,
        prompt: item.prompt ?? null,
        reason: item.reason ?? null,
      };
    default:
      return null;
  }
}

export function toRequestResponse(
  commandId: string,
  threadId: string,
  requestId: string,
  response: RequestResponse,
): WireJson {
  return {
    type: "runtime-request.respond",
    commandId,
    threadId,
    requestId,
    ...("answers" in response
      ? { answers: response.answers, attachmentsByQuestionId: response.attachments }
      : response),
    creationSource: CREATION_SOURCE,
  };
}

/**
 * The runs to stop on a thread, from a thread projection: the one an agent works on now,
 * and those still waiting in the queue, which would start after it.
 */
export function runsToStop(projection: WireJson): { active: string | null; queued: string[] } {
  const runs: WireJson[] = Array.isArray(projection?.runs) ? projection.runs : [];
  const ids = (keep: (run: WireJson) => boolean) =>
    runs.filter((run) => keep(run) && typeof run.id === "string").map((run) => String(run.id));
  return {
    active: ids((run) => LIVE_RUN_STATUSES.has(run?.status))[0] ?? null,
    queued: ids((run) => run?.status === "queued"),
  };
}

/** The run that delivers the message, from a thread projection, or null. */
export function runOfMessage(
  projection: WireJson,
  messageId: string,
): { id: string; status: string } | null {
  const runs: WireJson[] = Array.isArray(projection?.runs) ? projection.runs : [];
  const run = runs.find((each) => each?.userMessageId === messageId);
  return typeof run?.id === "string" ? { id: run.id, status: String(run.status) } : null;
}

const MESSAGE_ROLES = new Set(["user", "assistant", "system"]);

/**
 * T3's own test for a workflow script with no `workflowScript` field: a user message that
 * starts with `export const meta`, maybe after comments.
 */
const WORKFLOW_SCRIPT = /^\s*(?:(?:\/\/[^\n]*|\/\*[\s\S]*?\*\/)\s*)*export\s+const\s+meta\b/;

/**
 * The messages of a thread projection, oldest first. Malformed ones are left out, and so are
 * workflow scripts: T3 shows them as code, not as conversation.
 */
export function toThreadMessages(projection: WireJson): ThreadMessage[] {
  const messages: WireJson[] = Array.isArray(projection?.messages) ? projection.messages : [];
  return messages
    .filter(
      (message) =>
        MESSAGE_ROLES.has(message?.role) &&
        typeof message.text === "string" &&
        typeof message.id === "string" &&
        !isWorkflowScript(message),
    )
    .map((message) => ({
      id: message.id,
      // T3 writes what wakes the agent, like the result of a subagent, as a user message.
      role: message.role === "user" && message.createdBy === "agent" ? "system" : message.role,
      text: message.text,
      runId: typeof message.runId === "string" ? message.runId : null,
      createdAt: String(message.createdAt ?? ""),
      streaming: message.streaming === true,
      images: (message.attachments ?? [])
        .filter((attachment: WireJson) => attachment.type === "image")
        .map((image: WireJson) => ({ id: image.id, name: image.name })),
    }))
    .sort((a, b) => a.createdAt.localeCompare(b.createdAt));
}

/** Returns null for what the companion does not use: runs, checkpoints, unknown kinds... */
export function toThreadEvent(item: WireJson): ThreadEvent | null {
  if (item?.kind === "snapshot") {
    const steps: WireJson[] = item.projection.turnItems;
    return {
      type: "snapshot",
      messages: toThreadMessages(item.projection),
      steps: steps.map(toThreadStep),
    };
  }
  switch (item?.event?.type) {
    case "message.updated": {
      const [message] = toThreadMessages({ messages: [item.event.payload] });
      return message === undefined ? null : { type: "message", message };
    }
    case "turn-item.updated":
      return { type: "step", step: toThreadStep(item.event.payload) };
    default:
      return null;
  }
}

function toThreadStep(wire: WireJson): ThreadStep {
  return { id: wire.id, kind: wire.type, running: wire.status === "running" };
}

function isWorkflowScript(message: WireJson): boolean {
  if (typeof message.workflowScript === "boolean") return message.workflowScript;
  return message.role === "user" && WORKFLOW_SCRIPT.test(message.text);
}
