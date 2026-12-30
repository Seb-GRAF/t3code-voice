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
  "Les questions numérotées sont à poser à l'utilisateur, une par une, avec leur contexte. Quand il répond à l'une, pose toi-même la suivante de la même tâche, sans déléguer. Quand il en passe une, pose la suivante, même d'une autre tâche. Avant de parler d'une autre tâche, ou s'il veut s'arrêter, délègue les réponses reçues : fais envoyer à la tâche chaque question avec sa réponse. Quand tu fais le point, finis par la première.";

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
    "Quand l'utilisateur demande ce qui tourne, ce qui est terminé ou ce qui l'attend, réponds toi-même à partir de cet état, lentement et en articulant, sans déléguer. Délègue pour agir, pour raccrocher quand il te dit au revoir, et pour tout ce que cet état ne dit pas, comme un détail ou un chiffre. En déléguant, dis au plus « Un instant. » : la réponse vient après.",
    "Quand il demande de faire le point, dis en 25 mots au plus, sans rien développer : le nom de ce qui a échoué, la dernière tâche terminée et son bilan, puis en chiffres les autres terminées et celles qui tournent, et enfin ce qui l'attend.",
    ...(asks ? [ASK_QUESTIONS] : []),
    tasks.length === 0
      ? "Aucune tâche en cours, ni terminée depuis 24 heures."
      : quoted(tasks.join("\n")),
  ].join("\n");
}

/**
 * The first words of a conversation. `since` is when the last one ended (ISO date), or null, and
 * `unheard` the threads whose news the user perhaps did not hear.
 * `request` is what the first waiting task asks. It comes last, so the user can answer it.
 * `warning` is what the user must do on their Mac, or null.
 */
export function briefing(
  shell: ShellState,
  registry: Pick<TaskRegistry, "decisionsSince" | "summaryOf">,
  since: string | null,
  unheard: string[],
  request: AgentRequest | null,
  warning: string | null,
): string {
  const { running, finished } = allActivity(shell, registry);
  const waiting = running.filter((item) => item.state !== "running");
  // A task that waits for decisions can still have background work.
  const working = shell
    .topLevelThreads()
    .filter((thread) => awarenessOf(thread) === "running").length;
  const isRecent = (item: ActivityItem) => since !== null && item.updatedAt >= since;
  const news = finished.filter((item) => isRecent(item) || unheard.includes(item.threadId));
  const sentences = warning === null ? ["Salut !"] : ["Salut !", warning];
  if (!news.every(isRecent)) {
    // The user perhaps heard some of them already.
    const count = news.length === 1 ? "" : `${news.length} nouvelles. La dernière : `;
    sentences.push(`Bon, ${count}${newsOf(shell, registry, news.slice(0, 1))}.`);
  } else if (news.length > 0) {
    sentences.push(`Bon, depuis ton dernier appel, ${newsOf(shell, registry, news)}.`);
  }
  const [first] = waiting;
  if (first === undefined) {
    if (working > 0) sentences.push(workOf(working));
    else if (news.length === 0) sentences.push("Calme plat : rien ne tourne.");
    return sentences.join(" ");
  }
  if (waiting.length > 1) sentences.push(`${waiting.length} tâches t'attendent. On commence.`);
  const task = `«${first.title}»`;
  const decisions = decisionsOf(shell, registry, first);
  sentences.push(
    decisions.length > 0
      ? decisionsSentence(task, decisions)
      : waitingSentence(task, first.state, request, null),
  );
  return sentences.join(" ");
}

function newsOf(
  shell: ShellState,
  registry: Pick<TaskRegistry, "summaryOf">,
  news: ActivityItem[],
): string {
  const finished = news.filter((item) => item.state === "completed");
  // Without a summary, the agent may have asked something: its task is not told as done.
  const completed = finished.filter((item) => resultOf(shell, registry, item) !== null);
  const unread = finished.filter((item) => !completed.includes(item));
  const failed = news.filter((item) => item.state === "failed");
  return [
    ...(completed.length === 0 ? [] : [completedOf(completed)]),
    ...(unread.length === 0 ? [] : [unreadOf(unread)]),
    ...(failed.length === 0
      ? []
      : [`${namesOf(failed)} ${failed.length === 1 ? "a" : "ont"} échoué`]),
  ].join(". ");
}

/** More than three names in a row are only noise to the ear. */
function completedOf(completed: ActivityItem[]): string {
  return completed.length > 3
    ? `${completed.length} tâches sont pliées`
    : `${namesOf(completed)}, c'est plié`;
}

function unreadOf(unread: ActivityItem[]): string {
  return unread.length === 1
    ? `${namesOf(unread)} a fini, mais je n'ai pas pu lire sa réponse`
    : `${unread.length} tâches ont fini, mais je n'ai pas pu lire leurs réponses`;
}

function workOf(working: number): string {
  return working === 1 ? "Une tâche tourne encore." : `${working} tâches tournent encore.`;
}

function namesOf(items: ActivityItem[]): string {
  return new Intl.ListFormat("fr").format(items.map(({ title }) => `«${title}»`));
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
