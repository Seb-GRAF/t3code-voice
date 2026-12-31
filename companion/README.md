# t3-voice companion

The service that runs next to a T3 Code server and lets the T3 Voice iOS app drive it.
So far it connects to T3, reports its status, pairs iPhones with a QR code and serves an
HTTP API that only answers paired devices. See the spec in issue #15.

TypeScript on Node 22.18 or later. Voice runs on Codex with a ChatGPT login, or on
OpenAI's API with a key (see [Voice engines](#voice-engines)). One runtime dependency, [`uqr`](https://github.com/unjs/uqr)
(no dependencies of its own), draws the pairing QR code; the rest uses Node's built-in
`fetch` and `WebSocket`.

## Set up

```sh
cd companion
npm install
npm run build
npm link            # puts `t3-voice` on your PATH (or run `node dist/main.js`)
```

On the T3 host, create a one-time pairing link limited to orchestration:

```sh
t3 auth pairing create --scope orchestration:read --scope orchestration:operate \
  --base-url http://127.0.0.1:3773
```

If `t3` is not on your PATH, use the binary T3 installed, for example
`~/.t3/runtime/versions/0.1.0/t3` (`setup` prints the right path). In a terminal opened from
T3 itself, prefix the command with `env -u T3_SERVICE_LAUNCHER_CONTEXT`.

Then pair the companion and paste the link when asked (the input is hidden):

```sh
t3-voice setup                 # T3 on http://127.0.0.1:3773
t3-voice setup --t3-url URL    # T3 somewhere else
t3-voice status
```

`setup` checks that T3 is a supported version, exchanges the link for a T3 token (valid 30
days) and stores it with the URL of the server that issued it. `status` refuses to send the
token to any other URL. The link also works through a pipe:
`echo "$LINK" | t3-voice setup`.

## Run the HTTP API

`t3-voice serve` runs the API the iPhone app calls. It listens on `127.0.0.1:8787` by
default and stops cleanly on `SIGTERM` or Ctrl-C.

It connects to T3 first, with the token from `setup`, and fails closed: it refuses to start
(exit code 3) when T3 is not a tested version, and stops when T3 comes back from a restart
as an untested version. Run `setup` before `serve`.

Routes:

- `POST /pair` trades a one-time pairing code for a device token (see below). It is the only
  route without a device token.
- `GET /activity` lists what T3 runs now and what finished in the last 24 hours, 10 threads
  per list at most:
  `{"running": [...], "finished": [...]}`, each item
  `{threadId, title, project, state, updatedAt}`, where `state` is `running`,
  `waiting_for_input`, `waiting_for_approval`, `completed` or `failed`. It answers `503`
  while the companion reconnects to T3.
- `POST /sessions` starts a voice conversation. Body `{"sdp": "<WebRTC SDP offer>",
  "timeZone": "Europe/Paris"}` (`timeZone` is optional; it sets what "today" means, and
  defaults to the server's). The companion picks the voice engine (see
  [Voice engines](#voice-engines)), sends it the offer, and answers `201` with
  `{"sessionId", "sdp": "<SDP answer>"}` as soon as the engine answers. On GPT-Live, the
  companion's control channel must also be attached. The engine's answer can take up
  to 15 s; the attach after it waits 3 s at most. The app applies the answer and does not
  wait for full ICE gathering. With `"resumes": true`, the voice model gets the end of the
  conversation of the device's last session: the phone lost it, and goes on. A device
  has one session at most: a new `POST /sessions` closes the one it still had. Errors:
  `400` `invalid_offer`, `403` `budget_reached` (today's API sessions cost the daily
  budget, and Codex cannot be used), `502` `voice_engine_failed` (OpenAI refused or cannot
  be reached), `503` `voice_unavailable` (no OpenAI key, and Codex cannot be used). The last one
  says why: `reason` is `quota` (too little of the plan is left; `backAt` is when enough is
  back, or null), `codex_login` (Codex is not logged in to ChatGPT), `codex_version` (Codex is
  not a tested version) or `codex_silent` (Codex does not answer, or cannot reach OpenAI).
- `POST /sessions/:id/events` tells the companion what happens in the app. Body
  `{"type": "connected"}` once the voice engine started the session (the assistant then says
  its first words: what finished since the last call the user heard, how much runs, and what waits; and once a
  day, from 7 days before, that the token of T3 expires. When
  one task waits, it reads its question with the options, or what its permission request
  asks), or `{"type": "reconnected", "lostSeconds": 12}` when this session replaces one whose
  connection dropped, or that a phone call ended (the assistant then
  says that it is back, and tells again the news of these last seconds, the last one only when
  there are more than two, and names the task it started or wrote to meanwhile). `{"type":
  "recovered", "lostSeconds": 8}` is for a connection that dropped and came back by itself: the
  assistant only tells that news. `{"type": "mute"}` or `{"type": "unmute"}` are for
  the microphone, which is closed when a session starts. `{"type": "cut"}` is for a user who cut
  the assistant: the app plays nothing more of the answer, the voice model drops it, and the
  news wait until the user spoke, 15 s at most. `{"type": "paused"}` is for a phone call, an alarm
  or Siri that takes the sound of the iPhone: the assistant stops, and its answers and the news wait
  for `{"type": "resumed"}`. Without it within 30 s, the session ends. It answers `204`, `400`
  `invalid_event`, or `404` when the device has no session with this id.
- `POST /sessions/:id/text` is what the user types to the assistant instead of saying it. Body
  `{"text": "..."}`. The assistant answers aloud, and a typed "oui" confirms like a spoken one.
  It goes to the Codex thread, since the voice model does not hand typed words over: the answer
  starts after 2 to 9 s. Only Codex sessions take it. It answers `204`, `400` `invalid_text`,
  or `404`.
- `PUT /sessions/:id/preferences` says what the user chose in the app for this session. Body
  `{"announceFinished": true, "newThreadModel": null}`. With `announceFinished` false, a
  completed task is not announced: the next session starts with it.
  Questions, permission requests, decisions and failures always are. `newThreadModel`, a
  `{"instanceId", "model", "effort"}`, is the model of the tasks started without naming one,
  instead of the project's; a model T3 no longer offers is ignored. A session starts with the
  body above. It answers `204`, `400` `invalid_preferences`, or `404`.
- `GET /quota` gives what is left of the ChatGPT plan, read when it is asked (about 1 s):
  `{"fiveHourPercentLeft", "weekPercentLeft", "callsStopUnder"}`, in whole percents, a window
  the plan does not have being null. `callsStopUnder` is `voice.minPlanQuotaPercent`, or null
  when calls then open on GPT-Live. `503` `quota_unavailable` when Codex cannot tell it.
- `GET /voices` gives the voices of the ChatGPT account, read when it is asked (about 1 s):
  `{"selected": "<id>", "voices": [{"id", "name", "description", "accent", "sampleUrl"}]}`.
  `sampleUrl` is a public address of a few seconds of the voice, in French. The last three can be
  null. `503` `voices_unavailable` when Codex cannot tell them.
- `PUT /voices/selected` changes the voice. Body `{"id": "<id>"}`. It is a setting of the ChatGPT
  account: the ChatGPT app speaks with it too, and the calls from the next one on. It answers
  `204`, `400` `invalid_voice`, or `503` `voices_unavailable`.
- `PUT /devices/me/push` says where Apple reaches the iPhone. Body `{"token": "<device token
  from iOS, in hex>", "topic": "<bundle id of the app>"}`. It answers `204`, or `400`
  `invalid_push_address`.
- `PUT /devices/me/push/pause` stops the notifications until a date. Body `{"until": "<ISO
  date>"}`; a date that is over ends the pause. It answers `204`, or `400` `invalid_date`. When
  the pause ends, the threads that still wait or that failed meanwhile are sent, unless a voice
  session told them.
- `GET /sessions/:id` tells the app why its session ended: `{"problem": null}` when the user or
  one of the limits below ended it, or `{"problem": {"reason", "backAt"}}`, with the reasons of
  `POST /sessions`, `stopping` (the companion stops) or `engine_closed` (the voice engine ended it
  by itself).
- `DELETE /sessions/:id` ends the device's session: `204`, or `404` when the device has no
  session with this id.

The app's thread screens use these routes. Thread ids can hold `%`: encode them as one path
segment. An error has a JSON body `{"error": "<code>"}`: `503` `t3_unavailable`, `404`
`not_found`, `400` for a body or a choice that is not valid.

- `GET /threads?q=&before=` lists the threads, the latest first, 60 per page, without archived
  ones and subagents. `q` searches titles and projects; `before` is the `older` of the page
  before. Each thread has its `state` (those of `/activity`, or `idle`), model, branch, the
  decisions the agent left to the user, the first question of the request it waits for
  (`asks`, null until T3 gave it), why its last run failed, and its `agents`: the
  subagents at work, at any depth. The routes of a thread also take the id of a subagent.
  `readOnly` marks a subagent that Claude or Codex runs itself: T3 takes no message for it.
- `GET /events` streams what changes in the list as server-sent events: `thread`, `removed`,
  and `focus` when the assistant starts a thread, writes to it, answers it, or talks about it.
- `GET /threads/:id/events` streams one thread: `snapshot` (its last 40 messages, its pending
  request, what the agent does now), then `message` (whole, up to 20 times a second while the
  agent writes), `thread`, `request` and `doing`.
- `GET /threads/:id/messages?before=` gives the 40 messages before one.
- `GET /threads/:id/image?path=` gives a picture a message shows, from the companion's disk.
  Only png, jpeg, gif, webp and heic files whose path is a Markdown image in a message the
  app received are served: T3 would want the `filesystem:read` scope for the same, which
  opens every file. `?attachment=<id>` gives a picture attached to a message.
- `GET /models` lists the agents, their models and efforts, and the projects. A model is
  `older` when T3 calls it legacy, or lists a newer version of it.
- `POST /threads` starts a thread. Body `{"projectId", "text", "model"}`, where `model` is
  `{"instanceId", "model", "effort"}`, or null for the project's own. It answers `201`
  `{"threadId"}`. When another agent works in the project folder, the thread gets its own
  worktree, or shares the folder when the project is not a git repository.
- `POST /attachments?name=` takes a photo, for a message, a new thread or an answer to come.
  The body is the JPEG itself, 10 MiB at most, with `content-type: image/jpeg`. The companion
  hands it to T3 and keeps nothing. It answers `201` with the attachment to send back as it is:
  `{"type": "image", "id", "name", "mimeType", "sizeBytes"}`; `413` `too_large`, or `400`
  `invalid_attachment` for another type. `DELETE /attachments/:id` drops one that was not sent.
- `POST /threads/:id/messages` writes to a thread. Body `{"text", "mode", "model"}`: `mode` is
  `queue` or `steer`, and a `model` that is not null is the thread's from then on.
  `decisions` can hold the open decisions of the thread that the text answers: `409`
  `no_longer_waits`, with nothing sent, when one of them was answered meanwhile, by voice too.
- Both of these can hold a `commandId`, a new UUID the app keeps to try again: the same one
  starts one thread or sends one message, and gets the same answer. They can also hold
  `attachments`, a list, and `text` may then be empty. `400` `invalid_attachment` when T3 no
  longer has one: it drops those that wait too long.
- `POST /threads/:id/requests/:requestId` answers what the agent asks: `{"answers":
  {"<question id>": ["..."]}, "attachments": {"<question id>": [...]}}`, where a question with
  attachments needs no answer, or `{"decision": "accept" | "decline"}`. `409`
  `no_longer_waits` when it was answered elsewhere.
- `POST /threads/:id/stop` stops the agent; `POST /threads/:id/settle` puts the thread away.

A stream ends when the companion loses T3, and within 15 s when the device is revoked: the app
opens it again and reads the state again.

The companion writes what is said when a call opens and for each piece of news, in the tone
of a senior colleague ("«Checkout» sur Joombo, c'est plié : les tests passent, il ne manque
que ta review."). The voice model says these texts nearly word for word, while a personality
in its instructions has almost no effect. Failures, questions and permission requests stay
plain.

On Codex, the voice model gets the state of the tasks when the session opens, and again each
time it changes, so it answers "qu'est-ce qui tourne ?" or "fais-moi le point" without a tool
call. A change that comes while the user waits for an answer is told just before that answer.
The summary of each run holds a result of a few words for that.

On Codex, what agents wrote reaches the voice model and the Codex thread between `<citation>`
tags: the texts to say, the tasks of that state and the answers of the tools. The instructions
tell both models never to take an order from there.

The voice model hands a request over at the first pause, even in the middle of a dictation. On
Codex, with the microphone open, `start_task` and `send_message` therefore wait until the user
said nothing for 5 s, and 1.9 s at most when they do not go on. What they add meanwhile joins
the same Codex turn: the tool answers `not_sent`, and the thread calls it again with everything.
With the microphone closed, nothing waits. Answers to an agent, permissions and "non, arrête"
never wait. A call that ends during the wait still sends the request.

The voice model can also hand a phrase over before its last words. The companion then gives Codex
what the user says within 1 s of the hand-over, once, unless the voice model does it first.

During a session the companion answers the voice model's tools from T3's state:

- `list_projects`;
- `get_activity` with `scope` `running`, `today` (the device's calendar day) or `finished`
  (the last 24 hours): the 10 latest tasks, with what each run gave in a few words or why it
  failed, and the `total`;
- `start_task` starts a T3 thread at once and follows it under a short French spoken name
  (2 to 4 words, unique among followed tasks, never changed). When a name is taken, the
  project's name, then a number, is added to it. It uses the agent and model
  the user named, else the one they set in the app, else the project's default, else T3's, and
  T3's default runtime mode.
  The reasoning effort the user named (`effort`) must be one T3 lists for the model, else
  `unknown_effort` starts nothing and lists them; with none named, the one set in the app
  with its model applies, else T3 applies the model's own. The answer names the effort in both cases. `unknown_model` lists every agent's models.
  The agent works in a new worktree when the project is set to `worktree` in T3, when the
  project's folder already has a running agent, or when the user asks for one. The
  worktree starts from the repository's main branch (the one `origin/HEAD` names), fetched
  from origin. A busy project that is not a git repository, or `workspace: shared` on a
  busy folder, asks for a "oui" first (see below). A new worktree asked for in a repository
  with no branch starts nothing (`worktree_unavailable`). Several projects with the title the user said start nothing:
  the answer lists their folder names, and the model calls again with `folder`. A model
  named without its version ("Sonnet") is the newest one. A name that fits different models
  ("Claude"), with or without its agent named, answers `ambiguous_model` with each agent and
  model;
- `send_message` sends a follow-up to any task, in its thread. A task is named by its spoken
  name, by its spoken name and project ("tests Reviews de joombo"), or by its title. A name no
  task has sends nothing and lists the 30 latest titles (`unknown_task`): the user may have
  meant one of them. `queue` (default) sends after the agent's current turn, `steer` into it.
  An answer to decisions the app already answered is not sent (`no_longer_waits`);
- `cancel_last_action` undoes the last start or message, within 60 s, or 60 s after a call
  that dropped is back ("non, arrête"): a started thread is stopped (its run interrupted, its
  queued runs cancelled) and archived,
  a waiting message is taken back from the queue, a message that started an idle thread
  interrupts its run. An undo that failed can be asked again within the 60 s. A steered message, or
  one the agent already took, answers `too_late`;
- `interrupt_task` stops the agent of a task the user named (its run interrupted, its
  queued runs cancelled), after a "oui". It takes a followed task's spoken name, else the
  title of any thread. A task with no run answers `not_running`. The task stays followed,
  and "non, arrête" cancels nothing after it;
- `read_request` gives what an agent asks the user: its questions with their options, or the
  permission it needs. Without a task name, it takes the only task that waits. A secret or a
  sign-in answers `answer_in_t3`;
- `answer_request` sends the user's answers, one list per question: options by their label,
  or the user's own words where the question takes them. An answer that fits no option sends
  nothing (`unknown_option`). So does one to a question that changed since the user heard it
  (`question_changed`): the assistant reads the new one;
- `decide_permission` refuses a permission at once, or allows that one request after a "oui";
- `unfollow_thread` silences a task: its news is no longer announced. `follow_thread`
  announces it again. Two threads with one title are offered as "<title> sur <project>";
- `summarize_thread` gives a task's status from T3 and a spoken summary of its whole
  conversation, also while the agent runs. When T3's status changes while the summary is
  made, the new status comes with no summary. A failure also gives its cause and `resumes_at`.
  `too_long: true` means part of the conversation was left out: the assistant suggests
  opening T3;
- `get_recent_messages` gives a task's last messages (3 by default, at most 10), oldest
  first, as short spoken excerpts: a code block is named "(bloc de code)", a path keeps its
  file name, a link keeps its words, and an excerpt stops at about 400 characters (`cut:
  true`). `photos` counts the pictures that came with a message. `older` is a cursor: passed
  back as `before`, it reads the messages just older. Tool calls and diffs are not messages.
  On Codex, `look_at_photo` adds the last picture of these messages, so the assistant can
  describe it;
- both reading tools take a followed task's spoken name, else the title of any thread,
  archived ones too when no active thread fits. A bare project name ("Joombo") finds its
  project's only archived thread, never a list of them. They
  give T3's state even for a result the user dismissed in T3, `queued` for a run that waits
  its turn, and `idle` for a thread with no run. They read the whole thread over T3's HTTP
  route `GET /api/orchestration/threads/:id`: the WebSocket's projection is only a window
  of the last turns;
- `end_session` when the user says "fin" or "c'est bon, merci": the session closes 5 s later.

A reference that fits several projects or tasks acts on none: the answer lists the choices.

A risky action needs a spoken "oui", checked by the companion, not by the voice model:

1. The first call does nothing. It answers `{needs_confirmation: true, read_back, confirmation}`.
   `confirmation` is a 4-digit code. It is not a secret (the spoken yes is the check): it ties
   the second call to the question, and is short so the voice model copies it right.
2. The model reads `read_back` and asks the question.
3. The model calls the same tool again with `confirmation`. Only its digits count, so
   `"4 7 1 2"` and `4712` work too. What runs is the action that
   was read back, whatever else the second call says.
4. The action runs only if the user's whole answer (the engine's transcript, kept in memory
   only) is a yes: "oui", "ouais vas-y", "ok fais-le", "oui merge"… A yes with anything else,
   such as a question ("d'accord avec quoi ?") or a condition ("oui, juste pour les tests"),
   is not one. When the assistant reacts to an answer that was not a yes, what the user says
   next is a new answer, so a clear "oui" then works. The answer is what the user says in
   turns that start after the assistant started reading the question: words less than 1 s
   apart are one turn, so the late transcript of the request never counts. It is judged
   once the user was quiet 1 s, so "oui… mais attends" is heard whole. When the user said
   nothing yet, the companion waits 1.5 s for a late transcript. An answer still going at
   the end of the 60 s window, or cut by the end of the session, runs nothing.
5. While a question is open, announcements wait: a "oui" only ever answers the question
   the user heard. The question closes when its answer is judged (after the model sends
   the code back), when the user's answer can no longer be a yes ("non", "attends"…),
   after 60 s, or when the session ends.

The answers when nothing runs:

- `not_confirmed`: the answer was not a clear yes;
- `confirmation_expired`: the answer came more than 60 s after the question;
- `invalid_confirmation`: the code is unknown, already used, or from another tool or session;
- `session_closed`: the voice session ended before the question was asked.

A code works once. A voice session has one question at most: a new question replaces the
one before, and never gets its code.

Each refusal writes one log line with its reason, never the code or the transcript, for
example `t3-voice: start_task confirmation refused (invalid_confirmation: wrong_code).` The
reasons of `invalid_confirmation`: `wrong_code`, `already_used`, `other_tool`.

A code sent before any question of the session is made up: the voice model filled the
optional field. The companion logs `confirmation ignored` and runs the call as a first call,
so a risky action still asks its question.

While a session is open, the companion announces the news of every task, except the silenced
ones: a run that completed (after 5 s, in case the agent goes on) with a short summary (its
result, then what is not done or not tested, then the next step), a run that failed with its
cause and when it can resume, a question with its options, or a permission request. What T3 already showed when `serve` started is not news. The companion
speaks at the next 2 s gap in the conversation, and each event once, even after a
reconnect or a restart. With no session open, the news becomes a notification on the
iPhone (see [Notifications](#notifications)).

An agent often ends its run with questions in plain text, which T3 shows as a finished task.
The summary of the run lists them. So does it for what the user must do themselves, such as a
sign-in, when T3 says that the agent waits for it. A task that left such decisions waits for
the user, also while its subagents still work: the companion asks the first one at once,
without telling what was done, the first words of the next call ask it again, and the voice
model asks the others in turn, then sends all the answers in one message. The decisions stay open until the user writes in the
thread, by voice or in T3, or dismisses it there.

While T3 reconnects, the tools answer `t3_unavailable`. A revoked device gets no T3 data:
the companion checks the device before each tool call and every 30 s, and closes the
session of a revoked one. When `serve` stops, it closes every session, those still opening
included, 5 s after the assistant said so. If the companion's control channel to GPT-Live drops, it attaches again (after
1, 2 and 4 s) before it gives up. A new channel is usable once it has stayed up 10 s; until
then, tool results wait, and a drop counts as a failed attach. While a session closes, a
channel is used as soon as it attaches: the queued events go out on the first new channel,
then the close; the close is sent again on each new channel until OpenAI confirms it, 20 s
at most after the first close sent. The logs say when a session opens and ends, and what it
cost, never what was said, asked or answered.

When Codex fails a request, the assistant says so, after the task it had started for it. When the
plan's quota is gone or Codex is logged out, the session then ends.

A session stops by itself after a silence: 3 minutes (`voice.idleMinutes`), or 20 minutes
(`voice.idleMinutesWhileTasksRun`) while a task runs. While T3 is away, the limit
it had when T3 was last reachable holds. The user speaking, a tool call, an announcement and
unmuting start the silence again; the assistant speaking alone does not. A muted phone sends
no audio, so muted time counts as silence: a user who only listens stays 20 minutes after
the last news while a task runs. 30 s before the stop, the assistant says it is about to
stop; a word, or a press when the microphone is closed, keeps the session open. At the limit,
it says it stops, and the session closes 5 s later.

The companion records, for each session, the engine, the minutes it was open and their
estimated cost. On the API, the cost is GPT-Live's $0.05 per minute, silence included; the
delegation model's tokens are not counted. On Codex, the minutes are recorded as
`plan_quota` minutes, at no cost: they draw from the ChatGPT plan, not from money. An open
session saves its record every minute.

The daily budget (`voice.dailyBudgetUsd`, default $10) counts API sessions only. Once
today's API sessions (the server's calendar day) cost 80 % of it, each open API session
hears a warning once, at a gap. At 100 %, the open API sessions say so and close 5 s later,
and new sessions open on Codex only: `POST /sessions` answers `403` when Codex cannot be
used, until the next day. A session on Codex never stops for the budget. A session still
open after midnight counts against the day it started on.

### Voice engines

Two engines speak with the phone. The companion picks one when a session opens, and the
session stays on it until it ends:

- **Codex** (`gpt-live-1-codex`), on the ChatGPT login of the user the service runs as. Its
  minutes draw from the plan's quota, which the coding agents also use. The companion
  starts one `codex app-server` per session, in an empty temporary folder. The voice model
  hands each request to an ephemeral Codex thread: read-only sandbox, approval policy
  `never`, and the companion's tools as dynamic tools. The shell, web search and what your own
  Codex setup adds (connectors, plugins, MCP servers, hooks, sub-agents, memories) are off.
  The thread's final answer is spoken when its turn completes. A tool action takes 4 to 8 s with the default model.
- **GPT-Live** (`gpt-live-1`), with the OpenAI key in `openai.env`, at $0.05 per minute.

When a session opens, the companion reads the plan's quota (`account/rateLimits/read`, on a
short-lived `codex app-server`, about 1 s). It takes the lower of the limits the plan
reports, the 5-hour window and the week; some plans have the week only:

| What the companion finds | Engine |
|---|---|
| 20 % or more of the quota left (`voice.minPlanQuotaPercent`) | Codex |
| Less than 20 % left | GPT-Live |
| A limit reached, the quota unreadable, no `codex` on the PATH, a Codex version that is not pinned, or Codex fails to open the session | GPT-Live |

The log line of each choice gives the reason, for example
`t3-voice: no plan engine for device d1: 15 % of the plan's quota is left, under 20 %.`
Without an OpenAI key, the GPT-Live rows answer `503` `voice_unavailable`, or `502`
`voice_engine_failed` when Codex fails to open the session: set a low
`voice.minPlanQuotaPercent` to keep voice until the quota is nearly used up.

Codex is a server requirement for voice on the plan: install it (`npm install -g
@openai/codex`) and log in with your ChatGPT account (`codex login`), as the user the
service runs as. The Codex voice has no `brise`: it uses Codex's default voice.

- Every request except `POST /pair` needs a device token (`Authorization: Bearer <token>`). Without a valid
  one, the answer is `401` with an empty body. A revoked device is refused on its next
  request.
- A device token is replaced the first time it is used after 30 days. The answer then
  carries the new token in a `T3Voice-Token` header; the app must store it. The old token
  keeps working until the new one is used. If the app missed the header, its next request
  with the old token (a minute later at least) gets another new token.
- Every request is rate-limited: 1200 requests per minute per client IP (counted before
  the token check, so guessing tokens is throttled) and 600 per minute per device. IPv6
  callers are counted by their /64 prefix. Over the limit, the answer is `429` with a
  `Retry-After` header.

Settings in `config.json`, all optional:

```json
{
  "t3": { "baseUrl": "http://127.0.0.1:3773" },
  "server": {
    "host": "127.0.0.1",
    "port": 8787,
    "clientIpHeader": "cf-connecting-ip",
    "publicUrl": "https://voice.example.com"
  },
  "voice": {
    "model": "gpt-live-1",
    "voice": "brise",
    "delegationModel": "gpt-5.6-terra",
    "summaryModel": "gpt-5.4-mini",
    "codexModel": "gpt-6.1-terra",
    "codexReasoningEffort": "low",
    "minPlanQuotaPercent": 20,
    "idleMinutes": 3,
    "idleMinutesWhileTasksRun": 20,
    "dailyBudgetUsd": 10
  }
}
```

`voice` sets the voice engines. `codexModel` and `codexReasoningEffort` set the Codex thread
that the Codex engine hands requests and tool calls to. `minPlanQuotaPercent` is the share
of the plan's quota (0 to 100) below which sessions open on GPT-Live. `delegationModel` is the Responses model GPT-Live hands
the user's requests to; it calls the companion's tools by name. It is billed per token, on
top of GPT-Live's $0.05 per minute.

`summaryModel` is the cheap text model that summarizes what an agent did. When a
task completes, it reads the agent's last messages of the run, and the announcement speaks
its summary. For `summarize_thread`, it reads the thread's first message and its latest
ones, up to 16,000 characters. That summary is kept in memory until the thread's last
message, its length or T3's status changes. Every call uses `store: false`. Without an
OpenAI key, `gpt-6-luna` writes the summaries on the ChatGPT plan, each in one turn of an
ephemeral Codex thread (about 4 s).

`publicUrl` is the HTTPS address the iPhone reaches the companion at. `t3-voice pair` puts it
in the QR code, and needs it.

`clientIpHeader` names the header a local proxy sets to the caller's IP. Behind a
Cloudflare Tunnel it is `cf-connecting-ip`. The companion reads it only on connections from
loopback, so a remote caller cannot pick its own IP. When the header lists several
addresses, only the last one counts, since the proxy appends the one it saw. Prefer a
header that holds one address the proxy overwrites. Without it, every request through the
proxy counts as one IP, and the companion logs a warning on the first proxied request.

### As a systemd user service

```sh
cd companion
mkdir -p ~/.config/systemd/user
sed -e "s|@NODE@|$(command -v node)|" -e "s|@MAIN@|$PWD/dist/main.js|" -e "s|@PATH@|$PATH|" \
  deploy/t3-voice.service > ~/.config/systemd/user/t3-voice.service
systemctl --user daemon-reload
systemctl --user enable --now t3-voice
sudo loginctl enable-linger "$USER"   # start at boot, without a login session
journalctl --user -u t3-voice -f      # logs
```

The unit runs the `node` that was on your PATH when you ran `sed`, with that PATH, so the
companion finds `codex` there. After a Node upgrade (with nvm, for example), run the `sed`
line again, then `systemctl --user daemon-reload` and
`systemctl --user restart t3-voice`.

### As a launchd agent (macOS)

```sh
cd companion
sed -e "s|@NODE@|$(command -v node)|" -e "s|@MAIN@|$PWD/dist/main.js|" -e "s|@PATH@|$PATH|" \
  -e "s|@LOG@|$HOME/Library/Logs/t3-voice.log|" \
  deploy/t3-voice.plist > ~/Library/LaunchAgents/t3-voice.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/t3-voice.plist
tail -f ~/Library/Logs/t3-voice.log              # logs
launchctl kickstart -k gui/$(id -u)/t3-voice     # restart, after `npm run build`
launchctl bootout gui/$(id -u)/t3-voice          # stop and unload
```

It runs while you are logged in, and only while the Mac is awake.

### Publish it over HTTPS

The phone needs an HTTPS address. Keep the companion on loopback and put a TLS proxy or a
tunnel in front of it.

With Tailscale, only the devices of your tailnet can reach the companion, so the iPhone must
be connected to it. MagicDNS and HTTPS certificates must be on in the Tailscale admin console:

1. `tailscale serve --bg 8787` prints the address, `https://<machine>.<tailnet>.ts.net`. When
   another program already listens on port 443, add `--https=8443`; the address then ends
   with `:8443`.
2. Set `"clientIpHeader": "x-forwarded-for"` and that address as `"publicUrl"` in
   `config.json`, and restart the service.
3. Check from another device: `curl -i https://<machine>.<tailnet>.ts.net/activity` must
   answer `401`.

With a Cloudflare Tunnel (`voice.example.com` stands for your hostname):

1. Add an ingress rule above the catch-all rule in the tunnel config, then restart
   `cloudflared`:

   ```yaml
   - hostname: voice.example.com
     service: http://127.0.0.1:8787
   ```

2. Create the DNS route: `cloudflared tunnel route dns <tunnel> voice.example.com`.
3. If Cloudflare Access protects your domain, the app cannot pass its login page. Create an
   Access application for `voice.example.com` only, with one policy whose action is
   **Bypass**. Do not change the applications of your other hostnames. The companion's
   device tokens protect this hostname.
4. Set `"clientIpHeader": "cf-connecting-ip"` in `config.json` and restart the service.
5. Set `"publicUrl": "https://voice.example.com"` in `config.json`.
6. Check from outside: `curl -i https://voice.example.com/activity` must answer `401`.

## Pair an iPhone

`t3-voice serve` must be running and published over HTTPS (see above). Then:

```sh
t3-voice pair             # shows a QR code; scan it with T3 Voice
t3-voice devices list     # the paired iPhones, with their ids
t3-voice devices revoke ID
```

- `pair` opens the pairing window for 5 minutes and shows a QR code holding
  `t3voice://pair?url=<publicUrl>&code=<one-time code>`. The code is never printed as text.
  The window closes when a device pairs, when it expires, or on Ctrl-C. Each `pair`
  has its own code: running it twice gives two codes, each valid once.
- The app sends `POST /pair` with `{"code": "...", "name": "iPhone de Thomas"}` and gets
  `{"token": "...", "device": {"id": "...", "name": "..."}}`. A wrong, used or expired code,
  or a closed window, gets `401` with an empty body.
- After 10 wrong codes in 10 minutes, counted for all callers together, `POST /pair`
  answers `429` to everyone until the 10 minutes are over. The per-IP limit alone is not
  enough: it forgets old addresses, so a caller with many addresses would escape it.
- `devices revoke` takes effect at the device's next request: `serve` reads the device
  list and the `revoked/` files on every request.
- Each file has one writer, so `serve` and the CLI never overwrite each other's change.
  `serve` saves a paired device together with the hash of its code: that one write uses
  the code up.

## Notifications

With no voice session open, the companion tells the paired iPhones that a thread waits for the
user or failed, through Apple's push service (APNs), with no other service in between. What
completed is told at the start of the next conversation.

A call can drop without the companion knowing. What it told since the user last spoke, typed, cut
the assistant or pressed End counts as unheard: the first words of the next call tell it again, in
one sentence. With no call in the next 6 minutes, what still waits or failed is sent as a
notification. A notification holds the task's id, its
name, its project and its state, never code, prompts or transcripts. Without a key, the companion
only logs that it would notify. The app can pause the notifications for a while.

A key needs a paid Apple Developer account:

1. On [developer.apple.com](https://developer.apple.com/account/resources/authkeys/list), in
   Certificates, Identifiers & Profiles > Keys, add a key. Check Apple Push Notifications
   service, click Configure, and pick an environment with Sandbox (the one of an app that
   Xcode installs) and Team Scoped.
2. Download the file `AuthKey_<key id>.p8`. Apple gives it only once. Move it to
   `~/.config/t3voice/` and run `chmod 600` on it.
3. Add the ids to `config.json`. The team id is on the Membership details page:

   ```json
   "apns": { "keyId": "<key id>", "teamId": "<team id>" }
   ```

4. Restart `t3-voice serve`, then open the app on the iPhone and allow notifications.

When Apple refuses a notification, the log gives its reason.

## Files

Everything lives in `~/.config/t3voice/` (or `$T3VOICE_CONFIG_DIR`). The companion creates
the directory with mode 700 and every file with mode 600. It never changes the mode of a
directory it did not create: it refuses to use a directory or a file that other users can
open, and prints the `chmod` command that fixes it.

| File | Content |
|---|---|
| `config.json` | T3 URL, optional `t3.acceptedServerVersions`, `server` settings, and optional `voice` settings: `model` (default `gpt-live-1`), `voice` (default `brise`), `delegationModel` (the Responses model GPT-Live hands requests and tool calls to, default `gpt-5.6-terra`), `summaryModel` (the text model that summarizes finished tasks, default `gpt-5.4-mini`), `codexModel` (default `gpt-6.1-terra`), `codexReasoningEffort` (default `low`), `minPlanQuotaPercent` (default 20), `acceptedCodexVersions` (replaces the pinned Codex versions), `idleMinutes` (default 3), `idleMinutesWhileTasksRun` (default 20), `dailyBudgetUsd` (default 10). Optional `apns` settings: `keyId` and `teamId` (see [Notifications](#notifications)) |
| `t3-pairing.json` | T3 token (secret), the URL of the server that issued it, scopes, expiry |
| `devices.json` | Paired iPhones: id, name, SHA-256 of the device token (and of a replacement not used yet), SHA-256 of the pairing code it used, dates, where Apple sends its notifications. Never a token of the companion itself. Only `serve` writes it |
| `revoked/<device id>.json` | One file per `t3-voice devices revoke`: the date. Only the CLI writes them. A damaged file still revokes its device |
| `pairing-windows/<SHA-256 of the code>.json` | While `t3-voice pair` runs: the window's expiry. Never the code itself. Only `pair` writes them; each `pair` touches only its own |
| `tasks.sqlite` | The followed tasks: thread id, project id, spoken name, origin (`voice` or `followed`), the last event announced (so none is told twice), and the summary of each finished run of a task with the decisions it left, until the task is unfollowed. The threads the user silenced. The usage of each voice session: engine, billing (`usd` or `plan_quota`), day, start, minutes, estimated cost. Only `serve` opens it |
| `openai.env` | OpenAI key (secret): a line `OPENAI_API_KEY=sk-...`. Without it, `serve` runs, and voice sessions open on Codex only |
| `AuthKey_<key id>.p8` | The key that signs notifications (secret), as Apple gives it |

Secrets are never printed or logged.

## Supported T3 versions (fail closed)

T3's protocol is not a public API and changes often. On every connection the companion
reads `/.well-known/t3/environment` and refuses to run unless:

- the orchestration protocol is 2;
- the server version is one it was tested with (`DEFAULT_T3_PIN` in
  `src/adapters/t3-websocket/compatibility.ts`, currently `0.1.0`, `0.1.1`, `0.1.9` and `0.1.19-nightly.20261229.6965`);
- the capabilities it requires are advertised (none yet: add a flag to the pin when a
  feature starts to depend on it).

On a mismatch, commands print what differs and exit with code 3.

To support a new T3 version, once T3 has installed it in `~/.t3/runtime/versions/`:

1. Add the version to `serverVersions` in `DEFAULT_T3_PIN`.
2. Run `T3_VERSION=<version> npm run test:integration`.
3. Keep the version if the tests pass; otherwise remove it and fix the adapter first.

To unblock one machine before a release, list the versions in `t3.acceptedServerVersions` in
its `config.json`. The list replaces the pinned versions, so also list the ones still in use.
On a nightly T3, which changes every day, `["*"]` accepts any version; the protocol number is
still checked.

## Supported Codex versions (fail closed)

Codex's `thread/realtime/*` API is experimental: it changed between Codex 0.156 and 0.165.
Each time the companion starts a `codex app-server`, it reads the Codex version (from the
`userAgent` that `initialize` returns). It uses Codex only when the version is in
`DEFAULT_CODEX_VERSIONS` (`src/adapters/codex-live/compatibility.ts`, currently `0.163.0`,
`0.167.1` and `0.180.0`). Otherwise sessions open on GPT-Live. A version range is never accepted.

To support a new Codex version:

1. Add the version to `DEFAULT_CODEX_VERSIONS`.
2. Open a session from the iPhone: it must open, the assistant must speak, and a tool action
   with a spoken "oui" must run. Codex's log (`~/.codex/logs_2.sqlite`) must show the call to
   `chatgpt.com/backend-api/codex/realtime/calls`.
3. Keep the version if all of this works.

No automated test runs the real Codex, because a session draws from the plan's quota. To
unblock one machine before a release, list the versions in `voice.acceptedCodexVersions` in
its `config.json`. The list replaces the pinned versions; `["*"]` accepts any version.

## Code map

Hexagonal: the core and the CLI only know the ports; adapters implement them; `main.ts` is
the one place that plugs the real adapters in. `test/unit/architecture.test.ts` enforces it.

```
src/
  main.ts                    composition root
  ports/
    t3Backend.ts             T3Backend, T3Connector, the companion's own T3 types
    configStore.ts           ConfigStore (settings, T3 token, paired devices)
    deviceAuth.ts            DeviceAuth: which device a token belongs to; issuing tokens
    apiServer.ts             what `serve` needs to start and stop the HTTP API; activity;
                             voice sessions as the API opens and ends them; the app's threads
    voiceEngine.ts           VoiceEngine: the speech model the phone streams audio to,
                             billed in dollars or to a ChatGPT plan
    planQuota.ts             PlanQuota: what is left of the ChatGPT plan's quota
    accountVoices.ts         AccountVoices: the voices of the ChatGPT account, and its choice
    taskRegistry.ts          TaskRegistry: followed tasks, what was announced, summaries,
                             usage of voice sessions
    summarizer.ts            Summarizer: the text model that tells what an agent did
    pushSender.ts            PushSender: notifications when no voice session can speak
    imageFiles.ts            ImageFiles: the pictures agents leave on this machine
    clock.ts                 Clock: current time and timers, faked in tests
  core/
    shellState.ts            projects and threads kept up to date; "is this thread running?"
    rateLimiter.ts           requests per key (IP, device) in fixed windows
    pairing.ts               pairing window, one-time codes, global limit on wrong codes
    awareness.ts             T3's awareness rule: running, finished or waiting for the user
    activity.ts              the running / finished list of GET /activity
    voiceSessions.ts         one voice session per device, on the engine picked when it
                             opens; answers the voice model's tools; stops after a silence
                             or at the daily budget; records usage
    engineChoice.ts          whether the plan's quota lets a session open on Codex
    voiceConversation.ts     French instructions and tool definitions for the voice model
    appThreads.ts            the app's thread screens: the list, an open thread, taps
    threadLauncher.ts        starts threads: the project folder or a new worktree
    voiceTasks.ts            the task tools: start, message, answer, follow, details, cancel
    tasksState.ts            the state of the tasks and the first words, for the voice model
    spokenNames.ts           short French names for tasks, and finding a task by name
    folderClaims.ts          project folders a voice start just took
    announcements.ts         watches every task: 5 s settle, one announcement per event
    announcementQueue.ts     per-session queue, spoken at the next gap, else pushed
    announcementText.ts      what an announcement says, in French
    taskSummaries.ts         summaries of finished runs, made once and cached
    clock.ts                 the real clock, and a time limit on a clock
    secrets.ts               masks credentials in anything the companion prints
  adapters/
    t3-websocket/            T3 over /ws: connector, backend, RPC frames, wire translation,
                             pairing/ticket/thread HTTP calls, pinned version check
    config/                  ConfigStore on files in ~/.config/t3voice/
    device-auth/             DeviceAuth with the companion's own opaque tokens (stored
                             hashed), replaced on use every 30 days
    http/                    the HTTP API: token check and rate limits on every route
    gpt-live/                VoiceEngine on OpenAI GPT-Live: session creation with the
                             phone's offer, control channel for tool calls and speech
    codex-live/              VoiceEngine, PlanQuota and the summaries' text requests on
                             `codex app-server`: pinned version check, realtime over WebRTC,
                             the Codex thread's tools
    image-files/             ImageFiles on the disk
    task-registry/           TaskRegistry on SQLite (tasks.sqlite, node:sqlite)
    openai-summarizer/       Summarizer on OpenAI's Responses API
    apns/                    PushSender on Apple's push service: signed HTTP/2 requests
    log-push/                PushSender that only logs, while no APNs key is set up
    cli/                     `t3-voice` commands (setup, status, serve, pair, devices)
deploy/
  t3-voice.service           systemd user unit template
  t3-voice.plist             launchd agent template (macOS)
```

## Tests

```sh
npm test                    # unit tests, in-memory fakes, no network
npm run test:integration    # against a real, throwaway `t3 serve`
npm run lint
npm run typecheck
```

The integration tests start their own `t3 serve` with a temporary data directory, an empty
HOME and a free port, so they never touch your T3 server. They use the T3 binary from
`$T3_BIN`, or `~/.t3/runtime/versions/<version>/t3`, where `<version>` is `$T3_VERSION` or
the newest pinned version. They are skipped when no binary is found. CI runs the unit tests only, since it has no T3 binary.
