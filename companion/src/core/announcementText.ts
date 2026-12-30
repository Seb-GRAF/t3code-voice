// What an announcement says, in French, for the voice model to tell the user.

import type { ActivityItem } from "../ports/apiServer.ts";
import type { PushNotification } from "../ports/pushSender.ts";
import type { AgentRequest, RequestQuestion, ThreadError } from "../ports/t3Backend.ts";

/** An event of a followed task, ready to be spoken or pushed. */
export interface Announcement {
  threadId: string;
  /** Which event it is (see eventKeyOf): each one is told once. */
  eventKey: string;
  state: PushNotification["state"];
  spokenName: string;
  project: string | null;
  /** The short summary of a run that ended or waits for the user to act, or null. */
  summary: string | null;
  /** What a completed run newly left to the user: `state` is then waiting_for_input. */
  decisions: string[];
  /** Why a failed run failed, as T3 reports it. */
  error: ThreadError | null;
  /** What the agent asks, or null when nothing waits or T3 only shows it on screen. */
  request: AgentRequest | null;
}

/** Plain French for T3's failure classes. */
const FAILURE_CAUSES: Record<string, string> = {
  usage_limit: "limite d'utilisation atteinte",
  provider_error: "erreur du fournisseur de l'agent",
  transport_error: "connexion perdue avec le fournisseur de l'agent",
  permission_error: "autorisation refusée",
  validation_error: "requête refusée par le fournisseur de l'agent",
};

/** The sentence spoken for `announcement`; times are given in the device's time zone. */
export function spokenAnnouncement(
  announcement: Announcement,
  timeZone: string,
  now: Date,
): string {
  const { spokenName, project } = announcement;
  const task = project === null ? `«${spokenName}»` : `«${spokenName}» sur ${project}`;
  switch (announcement.state) {
    case "completed":
      return announcement.summary === null
        ? `${task}, c'est plié.`
        : `${task}, c'est plié : ${announcement.summary}`;
    case "failed":
      return `${task} a échoué : ${failureOf(announcement.error, timeZone, now)}`;
    default:
      return announcement.decisions.length > 0
        ? decisionsSentence(task, announcement.decisions)
        : waitingSentence(task, announcement.state, announcement.request, announcement.summary);
  }
}

/**
 * The first thing `task` asks the user, so that they can answer at once. The voice model has
 * them all in the state of the tasks, and asks the next ones in turn.
 */
export function decisionsSentence(task: string, decisions: string[]): string {
  const [first] = decisions;
  return decisions.length > 1
    ? `${task}. ${decisions.length} questions pour toi. La première : ${first}`
    : `${task}. À toi : ${first}`;
}

/** What `task` asks the user. `summary` says what it waits for when T3 has no request to show. */
export function waitingSentence(
  task: string,
  state: ActivityItem["state"],
  request: AgentRequest | null,
  summary: string | null,
): string {
  if (request?.type === "permission") {
    const { permission, prompt, reason } = request;
    return `${task} demande une autorisation de type ${permission} : ${prompt ?? reason ?? "sans détail"}.`;
  }
  if (request !== null) {
    return `${task} te demande : ${request.questions.map(spokenQuestion).join(" ")}`;
  }
  if (state === "waiting_for_approval") return `${task} demande une autorisation, à voir dans T3.`;
  return `${task} attend quelque chose de toi${summary === null ? ", à voir dans T3." : ` : ${summary}`}`;
}

/** The question, with its options. */
export function spokenQuestion({ text, options }: RequestQuestion): string {
  const oneOf = new Intl.ListFormat("fr", { type: "disjunction" });
  const choices = oneOf.format(options.map((option) => option.label));
  return choices === "" ? text : `${text} Au choix : ${choices}.`;
}

/** Why a run failed, in a few words. */
export function causeOf(error: ThreadError | null): string {
  const failureClass = error?.failureClass ?? "";
  return Object.hasOwn(FAILURE_CAUSES, failureClass)
    ? (FAILURE_CAUSES[failureClass] as string)
    : "erreur inconnue";
}

function failureOf(error: ThreadError | null, timeZone: string, now: Date): string {
  const cause = causeOf(error);
  if (error === null || error.resumesAt === null) return `${cause}.`;
  const when = spokenTime(new Date(error.resumesAt), timeZone, now);
  return error.autoResume
    ? `${cause}. Elle reprendra toute seule ${when}.`
    : `${cause}. Elle pourra reprendre ${when}.`;
}

/** "à 16 h 00" today, "le 27 octobre à 09 h 30" another day, in `timeZone`. */
function spokenTime(date: Date, timeZone: string, now: Date): string {
  const hour = new Intl.DateTimeFormat("fr-FR", {
    timeZone,
    hour: "2-digit",
    minute: "2-digit",
  })
    .format(date)
    .replace(":", " h ");
  const day = new Intl.DateTimeFormat("fr-FR", { timeZone, day: "numeric", month: "long" });
  return day.format(date) === day.format(now) ? `à ${hour}` : `le ${day.format(date)} à ${hour}`;
}
