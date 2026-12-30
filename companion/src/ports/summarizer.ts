// The summarizer: a cheap text model that tells, in spoken French, what an agent did. It
// never decides a status: the status always comes from T3.

import type { ThreadMessage } from "./t3Backend.ts";

export interface SummaryRequest {
  /** What the user asked the agent for, or null when the thread does not say. */
  request: string | null;
  /** What earlier runs asked and the user did not answer yet. */
  openDecisions: string[];
  /** What the agent answered at the end of its run. It may hold code and file paths. */
  output: string;
  /** T3 says that the agent waits for the user to act, such as opening a sign-in link. */
  waitsForAction: boolean;
}

export interface TaskSummary {
  /** What the run gave, in a few French words, to tell many tasks in a row. */
  result: string;
  /** 1 or 2 spoken French sentences, for the announcement. */
  short: string;
  /**
   * Each question the agent leaves to the user, in spoken French with its context: the
   * `openDecisions` that the run did not settle, word for word, then its own.
   */
  decisions: string[];
}

/** A thread's conversation, for summarize_thread. */
export interface ConversationSummaryRequest {
  /**
   * T3's status of the thread ("running", "waiting_for_input", "queued", "completed", ...):
   * the summary never contradicts it.
   */
  status: string;
  /**
   * The messages, oldest first: all of them, or the first one and the latest ones when the
   * conversation is too long. Tool calls and diffs are not messages. The text may hold code
   * and file paths.
   */
  messages: Array<Pick<ThreadMessage, "role" | "text">>;
  /** How many messages were left out between the first one and the latest ones. */
  omitted: number;
}

export interface Summarizer {
  /** Throws when the model cannot be reached or answers something unusable. */
  summarize(request: SummaryRequest): Promise<TaskSummary>;
  /** Spoken French sentences on the conversation so far. Throws like `summarize`. */
  summarizeConversation(request: ConversationSummaryRequest): Promise<string>;
}
