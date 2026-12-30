// What the voice model is told of the tasks before the user asks: their state, so it answers
// "qu'est-ce qui tourne ?" at once instead of waiting for a tool, and the news it opens with.

import type { ActivityItem } from "../ports/apiServer.ts";
import type { AgentRequest } from "../ports/t3Backend.ts";
import type { TaskRegistry } from "../ports/taskRegistry.ts";
import {
  allActivity,
  type Decisions,
  finishedSince24Hours,
  openDecisions,
  resultOf,
} from "./activity.ts";
import { decisionsSentence, spokenQuestion, waitingSentence } from "./announcementText.ts";
import { awarenessOf } from "./awareness.ts";
import type { ShellState } from "./shellState.ts";
import { quoted } from "./voiceConversation.ts";

const STATES: Record<ActivityItem["state"], string> = {
  running: "en cours",
  waiting_for_input: "attend une réponse de l'utilisateur",
  waiting_for_approval: "attend une autorisation de l'utilisateur",
  completed: "terminée",
  failed: "a échoué",
};

const ASK_QUESTIONS =
  "Les questions numérotées sont à poser à l'utilisateur, une par une, avec leur contexte. Quand il répond à l'une, pose toi-même la suivante tout de suite, sans déléguer. Délègue une seule fois, après sa dernière réponse ou s'il veut s'arrêter : fais envoyer à la tâche chaque question avec sa réponse. Quand tu fais le point, finis par la première.";

/**
 * `shell` is null while T3 is away: the state told before must not be used any more. `requests`
 * is what the tasks that wait ask, by request id.
 */
export function tasksState(
  shell: ShellState | null,
  registry: Pick<TaskRegistry, "decisionsSince" | "summaryOf">,
  now: Date,
  requests: ReadonlyMap<string, AgentRequest | null>,
): string {
  if (shell === null) {
    return "T3 ne répond plus : l'état des tâches est inconnu. Dis-le si on te le demande.";
  }
  const { running, finished } = allActivity(shell, registry);
  const asked = (item: ActivityItem) => {
    const request = requests.get(shell.threads.get(item.threadId)?.pendingRequest?.id ?? "");
    return request ? questionsIn(request) : decisionsOf(shell, registry, item);
  };
  const tasks = [...running, ...finishedSince24Hours(finished, now)].map(
    (item) =>
      `- ${nameOf(item)} : ${STATES[item.state]}${backgroundWorkOf(shell, item)}${resultIn(shell, registry, item)}${questionsOf(asked(item))}`,
  );
  const asks = running.some((item) => asked(item).length > 0);
  return [
    "État actuel des tâches T3. Il remplace tout état reçu avant.",
    "Quand l'utilisateur demande ce qui tourne, ce qui est terminé ou ce qui l'attend, réponds toi-même tout de suite à partir de cet état, sans déléguer et sans dire que tu regardes. Délègue pour agir, ou pour le détail d'une tâche.",
    "Quand il demande de faire le point, dis le nom de chaque tâche et son bilan, ou qu'elle a échoué et pourquoi, sans rien développer.",
    ...(asks ? [ASK_QUESTIONS] : []),
    tasks.length === 0
      ? "Aucune tâche en cours, ni terminée depuis 24 heures."
      : quoted(tasks.join("\n")),
  ].join("\n");
}

/**
 * The first words of a conversation. `since` is when the last one ended (ISO date), or null.
 * `request` is what the first waiting task asks. It comes last, so the user can answer it.
 */
export function briefing(
  shell: ShellState,
  registry: Decisions,
  since: string | null,
  request: AgentRequest | null,
): string {
  const { running, finished } = allActivity(shell, registry);
  const waiting = running.filter((item) => item.state !== "running");
  // A task that waits for decisions can still have background work.
  const working = shell
    .topLevelThreads()
    .filter((thread) => awarenessOf(thread) === "running").length;
  const news = since === null ? [] : finished.filter((item) => item.updatedAt >= since);
  const sentences = ["Salut !"];
  if (news.length > 0) sentences.push(`Bon, depuis ton dernier appel, ${newsOf(news)}.`);
  sentences.push(workOf(working, news.length === 0 && waiting.length === 0));
  const [first] = waiting;
  if (first === undefined) return sentences.join(" ");
  if (waiting.length > 1) {
    sentences.push(
      `Et ça coince à ${waiting.length} endroits, on t'attend : ${namesOf(waiting)}. On commence.`,
    );
  }
  const decisions = decisionsOf(shell, registry, first);
  sentences.push(
    decisions.length > 0
      ? decisionsSentence(nameOf(first), decisions)
      : waitingSentence(nameOf(first), first.state, request, null),
  );
  return sentences.join(" ");
}

function newsOf(news: ActivityItem[]): string {
  const completed = news.filter((item) => item.state === "completed");
  const failed = news.filter((item) => item.state === "failed");
  return [
    ...(completed.length === 0 ? [] : [`${namesOf(completed)}, c'est plié`]),
    ...(failed.length === 0
      ? []
      : [`${namesOf(failed)} ${failed.length === 1 ? "a" : "ont"} échoué`]),
  ].join(". ");
}

function workOf(working: number, nothingElse: boolean): string {
  if (working === 0) return nothingElse ? "Calme plat : rien ne tourne." : "Rien ne tourne.";
  return working === 1 ? "Une tâche tourne encore." : `${working} tâches tournent encore.`;
}

function namesOf(items: ActivityItem[]): string {
  return new Intl.ListFormat("fr").format(items.map(nameOf));
}

function nameOf(item: ActivityItem): string {
  return item.project === null ? `«${item.title}»` : `«${item.title}» sur ${item.project}`;
}

/** The decisions a waiting item is about: none when it waits for the answer to a T3 request. */
function decisionsOf(shell: ShellState, registry: Decisions, item: ActivityItem): string[] {
  const thread = shell.threads.get(item.threadId);
  if (thread === undefined || item.state !== "waiting_for_input") return [];
  return thread.pendingRequest === null ? openDecisions(registry, thread) : [];
}

function questionsIn(request: AgentRequest): string[] {
  if (request.type === "questions") return request.questions.map(spokenQuestion);
  const { permission, prompt, reason } = request;
  return [`Autoriser ceci, de type ${permission} : ${prompt ?? reason ?? "sans détail"} ?`];
}

function resultIn(
  shell: ShellState,
  registry: Pick<TaskRegistry, "summaryOf">,
  item: ActivityItem,
): string {
  const result = resultOf(shell, registry, item);
  return result === null ? "" : `. Bilan : ${result}`;
}

function questionsOf(decisions: string[]): string {
  if (decisions.length === 0) return "";
  const questions = decisions.map((question, index) => `${index + 1}) ${question}`);
  return `. Ses questions, dans l'ordre : ${questions.join(" ")}`;
}

function backgroundWorkOf(shell: ShellState, item: ActivityItem): string {
  const thread = shell.threads.get(item.threadId);
  // Also for a task that waits for decisions while its background work goes on.
  if (thread === undefined || awarenessOf(thread) !== "running") return "";
  const work = thread.backgroundTasks.flatMap(({ description }) =>
    description === null ? [] : [description],
  );
  return work.length === 0 ? "" : `, en arrière-plan : ${work.join(", ")}`;
}
