// Starts T3 threads, for the voice tools and for the app: where a new thread works, and the
// project folder it holds until T3 shows it.

import type { Clock } from "../ports/clock.ts";
import type {
  LaunchThreadRequest,
  LaunchWorkspace,
  Project,
  T3Backend,
} from "../ports/t3Backend.ts";
import { type FolderClaim, FolderClaims } from "./folderClaims.ts";
import { isRunning, type ShellState } from "./shellState.ts";

export interface ThreadLauncherOptions {
  backend: T3Backend;
  clock: Clock;
  /** A new unique id, for T3 command ids. */
  newId(): string;
}

export type WorkspaceChoice =
  | { kind: "ok"; workspace: LaunchWorkspace; claim: FolderClaim | null }
  /** The thread can only share the folder another agent works in. */
  | { kind: "busy"; reason: "folder_busy" | "folder_busy_not_git" }
  /** A worktree was asked for, in a project that has no branch to start it from. */
  | { kind: "no_worktree" };

export type ThreadLaunch = Omit<LaunchThreadRequest, "commandId" | "title" | "workspace">;

/** Longest first title sent to T3, which writes the real one from the prompt. */
const TITLE_LENGTH = 80;

export class ThreadLauncher {
  private readonly options: ThreadLauncherOptions;
  private readonly folderClaims: FolderClaims;

  constructor(options: ThreadLauncherOptions) {
    this.options = options;
    this.folderClaims = new FolderClaims(options.clock);
  }

  /**
   * Where the new thread works: the project folder, or a new worktree when it must or was
   * asked.
   */
  async chooseWorkspace(
    shell: ShellState,
    project: Project,
    asked: "new_worktree" | "shared" | null,
  ): Promise<WorkspaceChoice> {
    const worktreeAsked = asked === "new_worktree";
    // Checked again after each wait for T3: another start may claim the folder meanwhile.
    const folderBusy = () =>
      this.folderClaims.isClaimed(project.id, shell) ||
      shell
        .topLevelThreads()
        .some(
          (thread) =>
            thread.projectId === project.id && thread.worktreePath === null && isRunning(thread),
        );
    const projectFolder = (): WorkspaceChoice => ({ kind: "ok", ...this.shareFolder(project) });
    if (asked === "shared") {
      return folderBusy() ? { kind: "busy", reason: "folder_busy" } : projectFolder();
    }
    if (!(worktreeAsked || project.newThreadWorkspace === "new_worktree" || folderBusy())) {
      return projectFolder();
    }
    const repository = await this.options.backend.inspectRepository(project.workspaceRoot);
    if (repository.isGitRepository && repository.defaultBranch !== null) {
      const workspace = { type: "new_worktree", baseBranch: repository.defaultBranch } as const;
      return { kind: "ok", workspace, claim: null };
    }
    if (worktreeAsked) return { kind: "no_worktree" };
    // No worktree without git: the task can only share the busy folder.
    if (folderBusy()) return { kind: "busy", reason: "folder_busy_not_git" };
    return projectFolder();
  }

  /** The project folder, held from now on, whether another agent works in it or not. */
  shareFolder(project: Project): { workspace: LaunchWorkspace; claim: FolderClaim } {
    return {
      workspace: { type: "project_folder" },
      claim: this.folderClaims.claim(project.id),
    };
  }

  /** `claim` holds the project folder while T3 starts the thread in it. */
  async launch(
    launch: ThreadLaunch,
    { workspace, claim }: { workspace: LaunchWorkspace; claim: FolderClaim | null },
    commandId = this.options.newId(),
  ): Promise<{ threadId: string }> {
    let threadId: string;
    try {
      ({ threadId } = await this.options.backend.launchThread({
        ...launch,
        commandId,
        title: launch.prompt.trim().slice(0, TITLE_LENGTH) || "Photo",
        workspace,
      }));
    } catch (error) {
      if (claim !== null) this.folderClaims.release(claim);
      throw error;
    }
    if (claim !== null) this.folderClaims.launched(claim, threadId);
    return { threadId };
  }
}
