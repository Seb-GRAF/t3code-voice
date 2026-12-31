# T3 Voice iOS app

The iPhone app of t3code-voice: it pairs with a `t3-voice` companion and starts voice
conversations behind Face ID. See the spec in issue #15.

Swift / SwiftUI, iOS 26 or later. Build it on a Mac with Xcode and
[XcodeGen](https://github.com/yonaskolb/XcodeGen): see "iOS app" in `AGENTS.md`.

## Start a conversation

Each way to start runs the same flow: Face ID, unless you turned it off in the
[settings](#settings), then the start sound, then you press to talk (see [Talk](#talk)). When the
iPhone is locked, iOS asks for Face ID to unlock it. The app does not ask a second time if
that unlock used Face ID less than 10 seconds before; after an unlock with the passcode, it
asks again.
When a conversation already runs, starting again does nothing.

- **In the app**: open it, also when you come back to it from another one. After you end the
  conversation, press the orb to start a new one.
- **Siri**: say "Dis Siri, T3 Voix". "Dis Siri, parler à T3 Voix" works too. With Siri in
  English, say "Hey Siri, talk to T3 Voice".
- **Control Center**: open Control Center, tap "+" (top left), then "Ajouter une commande",
  and pick "Parler à T3" under T3 Voice.
- **Action Button**: in Settings > Action Button, swipe to "Raccourci", tap "Choisir un
  raccourci", and pick "Parler à T3" under T3 Voice. You can also swipe to "Commandes" and
  pick the same control as in Control Center.

Open the app once after installing it: iOS lists its Siri phrases and its shortcuts only after
the first launch.

To know what waits for you without a conversation, say "Dis Siri, qu'est-ce qui m'attend dans
T3 Voix ?". Siri says it without opening the app, also on a locked iPhone. "Afficher les aperçus" in the
[settings](#settings) then decides whether it says the names and the first question, or only how many
threads wait. "Ce qui m'attend" is also a shortcut, for the Action Button and for the automations
of the Shortcuts app.

## Talk

The microphone is closed when a conversation starts, unless you chose another mode in the
[settings](#settings). Press to open it, and press again to close it, on any of these:

- the stem of the AirPods;
- the microphone button of the Live Activity, on the Lock Screen;
- the "Parler" button in the app.

Or say your [call word](#settings), "Majordome": the microphone then closes by itself 1.5 seconds
after your last word, or after 5 seconds when you say nothing.

Opened by a press, it stays open until you close it: anything said near you can then reach the
assistant. Only taking out the AirPods closes it for you, so that the iPhone's own microphone
does not take over. When you put them back, the low beep says that it is still closed. A short
high beep says that it is open, a short low one that it is closed. For a press on the AirPods,
you hear the sound of iOS instead. The assistant and its news play while the microphone is
closed.

While you wait for the result of what you asked, two soft low beeps repeat every 2 seconds,
for 10 seconds at most. They stop when the assistant tells it. A task that runs in T3 makes no
sound.

When the network drops (a tunnel, or from Wi-Fi to 5G), you hear two falling beeps about
9 seconds later, and the Live Activity shows "Reconnexion…". The app tries again for
5 minutes, without a sound.
Once it is back, without Face ID, you hear the start sound, and the assistant says that it is
back, with the news you missed (the last one, when there are more than two). It no longer knows what you said before. The microphone is
open again if you had left it open. If the network does not come back, three falling beeps
say that the conversation is over. You hear them also when a conversation does not start, or
ends without you, and the app shows why.

A phone call, an alarm or Siri pauses the conversation: the app and the Live Activity show "En
pause". When the sound is back within 20 seconds, as after a phone call that you decline, you hear
the start sound and the same conversation goes on, with the microphone as you left it.

After a longer one, as a phone call that you answer, open the app or tap the orb: the assistant
says that it is back, as after a network drop, and the microphone is closed, unless you chose
"Toujours activé". Meanwhile what your agents need comes as notifications. After 5 minutes the
conversation is over, and the Live Activity goes away.

## Settings

The gear at the top of the home screen opens them, also during a conversation: each one applies
at once. They stay on this iPhone.

- **Micro**: "Au toucher" is the mode described above. With "Push to talk", the microphone is
  open while your finger holds the orb. The AirPods and the Live Activity cannot hold: there, a
  press still opens it and another one closes it. With "Toujours activé", it opens when the
  conversation starts, until you close it. In each mode, taking out the AirPods closes it.
- **Mot d'appel** ("Majordome"): opens the microphone during a conversation. The dictation of iOS
  waits for it on the iPhone, in French, and nothing leaves before you say it. A long French word is
  heard better than a name. Leave it empty to turn it off. It needs "Laisser la musique", and
  applies from the next conversation.
- **Isolement de la voix** opens the microphone modes of iOS, which has them only during a call or a
  recording. It keeps your choice for this app.
- **Appeler dès l'ouverture** (on): when off, open the app and tap the orb to start.
- **Face ID avant chaque appel** (on): turning it off asks for Face ID once. Allowing what an
  agent asks always needs Face ID.
- **Démarrer sur le haut-parleur** (off): only when no headset is there.
- **Laisser la musique** (on): the music or the video of another app goes on during a
  conversation, and gets lower while the assistant speaks. The iPhone's microphone listens. When
  off, the music stops and the microphone of the AirPods listens. It applies from the next
  conversation. iOS gives the stem of the AirPods to the music: press it, wait a second and press
  it again to open or close the microphone.
- **Annoncer les tâches terminées** (on): when off, a task that completes during a conversation
  is only seen in the app. Questions, permissions and failures are always told.
- **Bips d'attente** (on): the two low beeps while you wait for a result.
- **Garder l'écran allumé** (off): during a conversation, while the app is on screen.
- **Modèle**: the model and effort of the threads you start, typed or by voice, in place of
  each project's own.
- **Ton Mac**: the connection, what is left of the ChatGPT plan, and "Oublier ce Mac".

## Without a network, or when iOS closes the app

What you write in a thread, in a new thread or as an answer stays on this iPhone until T3 has it,
with its photos, also when iOS closes the app. A message or a new thread that waits for the Mac
leaves by itself once the app is open and the Mac answers, once only. After 5 minutes, or when
somebody else wrote in the thread since, it leaves only when you touch "Envoyer".

The files are encrypted by iOS until you unlock the iPhone once after a restart, and no backup has
them. What left is erased from them, and "Oublier ce Mac" empties them. They hold neither the
threads nor anything that was said or typed to the assistant.

## Share to a thread

In Photos, in Safari or after a screenshot, tap "Partager", then "T3 Voice" (the first time, it can be
under "Plus"). Pick a project for a new thread or one of your threads, add a word if you want, and
send: the app does not open. It takes up to 4 photos, a page, or text. A new thread has the model of
the [settings](#settings), once you opened the app after choosing it. To a thread at work, it goes
after the turn.

Nothing waits on the iPhone here: without a network, the sheet says so and stays open until you send
again or close it. The sheet uses the pairing of the app, and never changes it.

The sheet has its own app id, which the first build creates: with `xcodebuild`, pass
`-allowProvisioningUpdates`.

## Notifications

Outside a conversation, a notification says that a task waits for you or failed: its name, its
project and its state. What completed is told at the start of the next conversation. Tap one to
open the app on that thread, without starting a conversation: on its question when it waits for
you. So does a link `t3voice://thread?id=<thread id>`. No notification covers the thread already
on screen. The app asks for the permission once it is paired.

"Alertes", at the top of the settings, pauses them for an hour, until this evening (19:00) or until
tomorrow morning (08:00), never for good. The home then shows when the pause ends, and a touch ends
it. At the end, what still waits for you or failed meanwhile is sent. The pause starts only if the
Mac answers.

The companion needs a key from Apple to send them: see "Notifications" in
`companion/README.md`. The app then needs a paid Apple Developer team. The first build after this
change adds Push Notifications to the app's id: with `xcodebuild`, pass
`-allowProvisioningUpdates`.
