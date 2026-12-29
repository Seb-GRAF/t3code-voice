// What the voice model is told of the tasks before the user asks: their state, so it answers
// "qu'est-ce qui tourne ?" at once instead of waiting for a tool, and the news it opens with.

import type { ActivityItem } from "../ports/apiServer.ts";
import { allActivity, finishedSince24Hours } from "./activity.ts";
import type { ShellState } from "./shellState.ts";

const STATES: Record<ActivityItem["state"], string> = {
  running: "en cours",
  waiting_for_input: "attend une réponse de l'utilisateur",
  waiting_for_approval: "attend une autorisation de l'utilisateur",
  completed: "terminée",
  failed: "a échoué",
};

/** `shell` is null while T3 is away: the state told before must not be used any more. */
export function tasksState(shell: ShellState | null, now: Date): string {
  if (shell === null) {
    return "T3 ne répond plus : l'état des tâches est inconnu. Dis-le si on te le demande.";
  }
  const { running, finished } = allActivity(shell);
  const tasks = [...running, ...finishedSince24Hours(finished, now)].map(
    (item) => `- ${nameOf(item)} : ${STATES[item.state]}${backgroundWorkOf(shell, item)}`,
  );
  return [
    "État actuel des tâches T3. Il remplace tout état reçu avant.",
    "Quand l'utilisateur demande ce qui tourne, ce qui est terminé ou ce qui l'attend, réponds toi-même tout de suite à partir de cet état, sans déléguer et sans dire que tu regardes. Délègue pour agir, ou pour le détail d'une tâche.",
    ...(tasks.length === 0 ? ["Aucune tâche en cours, ni terminée depuis 24 heures."] : tasks),
  ].join("\n");
}

/** The first words of a conversation. `since` is when the last one ended (ISO date), or null. */
export function briefing(shell: ShellState, since: string | null): string {
  const { running, finished } = allActivity(shell);
  const waiting = running.filter((item) => item.state !== "running");
  const working = running.length - waiting.length;
  const news = since === null ? [] : finished.filter((item) => item.updatedAt >= since);
  const sentences = ["Salut !"];
  if (news.length > 0) {
    const told = news.map((item) => `${nameOf(item)} ${STATES[item.state]}`);
    sentences.push(`Depuis ton dernier appel : ${told.join(", ")}.`);
  }
  if (waiting.length > 0) sentences.push(`Attend ta réponse : ${waiting.map(nameOf).join(", ")}.`);
  sentences.push(working === 0 ? "Rien ne tourne." : `En cours : ${working}.`);
  return sentences.join(" ");
}

function nameOf(item: ActivityItem): string {
  return item.project === null ? `«${item.title}»` : `«${item.title}» sur ${item.project}`;
}

function backgroundWorkOf(shell: ShellState, item: ActivityItem): string {
  if (item.state !== "running") return "";
  const work = shell.threads
    .get(item.threadId)
    ?.backgroundTasks.flatMap(({ description }) => (description === null ? [] : [description]));
  return work === undefined || work.length === 0 ? "" : `, en arrière-plan : ${work.join(", ")}`;
}
