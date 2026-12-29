// Builders for the companion's own types (ports), for tests of the core and the CLI.

import type { PairedDevice } from "../../src/ports/deviceAuth.ts";
import type {
  BackgroundTask,
  EffortSetting,
  Project,
  Provider,
  ProviderModel,
  Thread,
} from "../../src/ports/t3Backend.ts";
import type { FollowedTask } from "../../src/ports/taskRegistry.ts";

export function project(id: string, title = id, fields: Partial<Project> = {}): Project {
  return {
    id,
    title,
    workspaceRoot: `/home/me/${title}`,
    newThreadWorkspace: "project_folder",
    defaultModel: null,
    ...fields,
  };
}

export function provider(instanceId: string, fields: Partial<Provider> = {}): Provider {
  return {
    instanceId,
    driver: instanceId,
    displayName: instanceId,
    enabled: true,
    status: "ready",
    models: [],
    ...fields,
  };
}

export function providerModel(
  slug: string,
  name: string,
  effort: EffortSetting | null = null,
  legacy = false,
): ProviderModel {
  return { slug, name, effort, legacy };
}

export function thread(id: string, fields: Partial<Thread> = {}): Thread {
  return {
    id,
    projectId: "p1",
    title: `Thread ${id}`,
    status: "idle",
    activeRunStatus: null,
    latestRunId: null,
    runStartedAt: null,
    latestRunSilent: false,
    backgroundTasks: [],
    settled: false,
    providerInstanceId: "claudeAgent",
    model: "claude-opus-5-5",
    modelOptions: [],
    branch: null,
    worktreePath: null,
    pendingRequest: null,
    lastError: null,
    parentThreadId: null,
    readOnly: false,
    archived: false,
    updatedAt: "2026-10-26T10:00:00.000Z",
    lastUserMessageAt: "2026-10-26T09:00:00.000Z",
    ...fields,
  };
}

export function backgroundTask(kind: string, fields: Partial<BackgroundTask> = {}): BackgroundTask {
  return { kind, description: null, awaited: false, needsUserAction: false, ...fields };
}

export function pairedDevice(fields: Partial<PairedDevice> = {}): PairedDevice {
  return {
    id: "d1",
    name: "iPhone",
    tokenSha256: "a".repeat(64),
    nextToken: null,
    tokenIssuedAt: "2026-10-26T10:00:00.000Z",
    pairingCodeSha256: "e".repeat(64),
    pairedAt: "2026-10-26T10:00:00.000Z",
    revokedAt: null,
    ...fields,
  };
}

export function followedTask(threadId: string, fields: Partial<FollowedTask> = {}): FollowedTask {
  return {
    threadId,
    projectId: "p1",
    spokenName: `tâche ${threadId}`,
    origin: "followed",
    lastAnnouncedState: null,
    lastEventKey: null,
    cursor: null,
    followedAt: "2026-10-26T10:00:00.000Z",
    ...fields,
  };
}
