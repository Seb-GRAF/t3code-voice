import Foundation

/// Where a voice conversation is, from the user's point of view (spec #15, "Session state
/// machine").
enum SessionState: Equatable {
    case idle
    /// Face ID is on screen.
    case authenticating
    /// The companion opens the session with the voice engine. The microphone sends nothing yet.
    case connecting
    /// Muted, the microphone sends nothing, and the assistant still speaks.
    case live(muted: Bool)
    /// The connection dropped. The app waits for it to come back, then opens a new one for the
    /// same conversation.
    case reconnecting
    /// A phone call, an alarm or Siri has the sound. At this date the call is over.
    case paused(until: Date)
    case ending(EndReason)

    /// What the screen and the Live Activity say about the session. Nil when no session runs.
    var label: String? {
        switch self {
        case .idle, .authenticating: nil
        case .connecting: "Connexion…"
        case .live(muted: false): "À l'écoute"
        case .live(muted: true): "Micro fermé"
        case .reconnecting: "Reconnexion…"
        case .paused: "En pause"
        case .ending: "Fin…"
        }
    }

    var isLive: Bool {
        if case .live = self { return true }
        return false
    }

    var isPaused: Bool {
        if case .paused = self { return true }
        return false
    }
}

enum EndReason: Equatable {
    /// The End button, in the app or on the Live Activity.
    case user
    /// `session.closed` arrived, and nothing went wrong. Most often the voice model ended it
    /// ("fin", "c'est bon, merci"), but the companion also closes it after a silence, at the
    /// daily budget, when the device is revoked, or when a newer session replaces it: the
    /// assistant says why first.
    case voice
    case error(SessionFailure)
}

enum SessionFailure: Equatable {
    case microphoneDenied
    case companion(CompanionError)
    /// No answer came from the companion.
    case network(URLError.Code)
    /// WebRTC could not make the offer or apply the answer.
    case callFailed
    /// The connection to the voice engine dropped, or none could be made.
    case lost

    var message: String {
        switch self {
        case .microphoneDenied: "Autorise le micro dans Réglages > Apps > T3 Voice."
        case let .companion(error): companionMessage(for: error)
        case let .network(code): companionMessage(for: URLError(code))
        case .callFailed: "Le son n'a pas démarré. Si un autre appel est en cours, termine-le, puis réessaie."
        case .lost: "Le son ne passe pas sur ce réseau. Change de réseau, puis rappelle."
        }
    }

    /// Another try would get the same answer.
    var isFinal: Bool {
        switch self {
        case .companion(.notPaired), .companion(.unauthorized), .companion(.budgetReached): true
        case let .companion(.voiceUnavailable(problem)): problem.reason != .codexSilent
        default: false
        }
    }

    var isUnreachable: Bool {
        if case .network = self { true } else { self == .companion(.unreachable) }
    }

    init(_ error: Error) {
        switch error {
        case VoiceCallError.microphoneDenied: self = .microphoneDenied
        case VoiceCallError.failed: self = .callFailed
        case let error as CompanionError: self = .companion(error)
        case let error as URLError: self = .network(error.code)
        default: self = .companion(.unreachable)
        }
    }
}

/// Face ID, or the device passcode when Face ID fails.
protocol Authenticator {
    /// The reason is what iOS shows with the passcode.
    func authenticate(to reason: String) async -> Bool
}

enum VoiceCallError: Error {
    case microphoneDenied
    case failed
}

/// What the voice engine and the audio route report on the call.
enum VoiceCallEvent: Equatable {
    /// `session.started` on the data channel: the phone may talk.
    case sessionStarted
    /// `session.closed` on the data channel: the session ended on the voice engine's side.
    case sessionClosed
    /// The user starts to speak.
    case userSpeaks
    /// The assistant says a word.
    case assistantSpeaks
    /// The assistant starts to act on what the user said: it calls the companion's tools.
    case assistantActs
    /// The voice learns something from the companion: the result of its action, or T3's new state.
    case assistantLearns
    /// The audio route changed: a headset came or went, or the speaker was turned on or off.
    case routeChanged
    case dropped
    case recovered
    /// The peer connection or the data channel failed, or did not come back.
    case lost
    /// A phone call, an alarm or Siri took the sound.
    case interrupted
    /// The sound may be free again: iOS says so, or the user opened the app.
    case canResume
    /// The AirPods (or another headset) went away: iOS would go on with the phone's own mic.
    case headsetLost
    /// The user pressed the AirPods stem: iOS asks to mute or unmute.
    case headsetMuteChanged(muted: Bool)
    /// The music of another app started or stopped, over a call that leaves it on.
    case musicToggled
    /// The user said the word that opens the microphone.
    case called
    /// The iPhone hears the user say something else, over a call that waits for that word.
    case talks
    /// What one side says, for the captions.
    case transcript(Transcript)
    /// A word, and when it is said on the call's clock, in milliseconds. It comes just before its
    /// sound, while a turn can come 2 s after its first words.
    case word(Speaker, String, start: Int, end: Int)
}

/// One WebRTC call to the voice engine, with the audio session. A new one for each session.
@MainActor
protocol VoiceCall: AnyObject {
    /// Opens the audio session, with the microphone muted, and returns the SDP offer, without
    /// waiting for full ICE gathering.
    func start(onEvent: @escaping @MainActor (VoiceCallEvent) async -> Void) async throws -> String
    /// A new connection in place of the one that dropped, and its SDP offer. The microphone is
    /// muted, and the audio session stays as it is.
    func reconnect() async throws -> String
    /// Closes the connection, until `reconnect`.
    func disconnect()
    /// False while a phone call keeps the sound.
    func takeAudioBack() async -> Bool
    func accept(answer: String) async throws
    /// Sends the voice to the iPhone speaker, or back to the earpiece or the headset. It
    /// changes only the output: the audio session stays active.
    func setSpeaker(_ on: Bool) throws
    /// Where the voice goes now.
    var output: AudioOutput { get }
    /// Closes the connection and the microphone. Safe to call twice.
    func hangUp()
    /// Sends silence instead of the microphone, or the microphone again.
    func setMuted(_ muted: Bool)
    /// Plays nothing of the assistant, or plays it again. A new connection plays it.
    func setSilenced(_ silenced: Bool)
    /// The orb asks at each frame it draws, so nothing is measured while it is hidden.
    func levels() -> VoiceLevels
}

enum SessionSound {
    /// Once per session, when the user can press and talk.
    case start
    case microphoneOpen
    case microphoneClosed
    /// The connection dropped, and the app tries to get it back.
    case lost
    /// The call did not start, or ended without the user.
    case gaveUp
}

/// What the user sees and hears of the session: the Live Activity and the sounds.
@MainActor
protocol SessionFeedback {
    func showSpeaker(_ on: Bool)
    func show(_ state: SessionState)
    /// The Live Activity goes away at this date, also when iOS suspended the app.
    func endActivity(at date: Date)
    func play(_ sound: SessionSound)
    /// A quiet sound that repeats from 1.2 s after this call, for 10 s at most.
    func playActingSound()
    func stopActingSound()
}

/// Runs a voice conversation from "Parler" to its end: Face ID, the WebRTC call, and the
/// session on the companion.
@MainActor
@Observable
final class VoiceSessionController {
    private(set) var state: SessionState = .idle
    /// Why the last session failed, until the next start.
    private(set) var lastFailure: SessionFailure?
    /// The voice goes to the iPhone speaker. Off at the start of each session, unless the user
    /// set it otherwise: an answer about the code must not play aloud in a room by surprise
    /// (decided by Thomas in #19).
    private(set) var speaker = false
    /// Where the voice goes while the speaker is off.
    private(set) var output = AudioOutput.iPhone
    /// A finger on the orb keeps the microphone open.
    private(set) var isHeld = false
    /// The assistant acts, and did not tell the result yet.
    private(set) var acting = false
    /// The user typed to the assistant, which did not start to answer yet. The voice engine
    /// says nothing about this wait, and it makes no sound.
    private(set) var answerDue = false
    /// How many times the user cut the assistant.
    private(set) var cuts = 0
    /// When the current call was first live.
    private(set) var liveSince: Date?
    let captions = Captions()

    private let client: CompanionClient
    private let authenticator: Authenticator
    private let settings: AppSettings
    private let makeCall: @MainActor () -> VoiceCall
    private let feedback: SessionFeedback
    /// The IANA zone the companion uses for "today".
    private let timeZone: String
    private let now: () -> Date
    private let sleep: (TimeInterval) async -> Void

    /// The call of the current session, and the session on the companion once it answered.
    private var call: VoiceCall?
    private var session: OpenedSession?
    /// What the user last asked for. A call that comes back after a network loss finds it again.
    private var microphoneOpen = false
    /// The headset went away with the microphone open: nobody heard the sound that says it closed.
    private var closedByHeadset = false
    private var musicToggledAt: Date?
    /// When the user last spoke, while the microphone that their word opened waits for a silence.
    private var talkedAt: Date?
    /// What the user typed before the call could take it.
    private var waitingText: String?
    private var resultArrived = false
    /// The user cut the assistant, and its next answer did not start.
    private var cut: Cut?
    /// When the assistant was last heard, and where its last word ends on the call's clock.
    private var heardAt = Date.distantPast
    private var lastWordEnd = 0
    /// When the connection dropped, until it is back or a new one works.
    private var lostAt: Date?
    private var canRecover = false
    /// When something else took the sound, until the call is live again.
    private var pausedAt: Date?
    /// A call is over after this long without its connection or its sound.
    private static let lossLimit: TimeInterval = 5 * 60
    /// How long a pause keeps the connection. iOS leaves about 30 s to an app that lost the sound,
    /// and closing the call takes the last ones.
    private static let connectionKept: TimeInterval = 20

    init(
        client: CompanionClient,
        authenticator: Authenticator,
        settings: AppSettings,
        makeCall: @escaping @MainActor () -> VoiceCall,
        feedback: SessionFeedback,
        timeZone: String,
        now: @escaping () -> Date = Date.init,
        sleep: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.client = client
        self.authenticator = authenticator
        self.settings = settings
        self.makeCall = makeCall
        self.feedback = feedback
        self.timeZone = timeZone
        self.now = now
        self.sleep = sleep
    }

    /// Returns once the call waits for `session.started`, or when the start failed.
    /// Before pairing it does nothing: the app shows the pairing screen.
    func start() async {
        await endLongPause()
        if case .paused = state { return await resume() }
        guard state == .idle, client.isPaired else { return }
        lastFailure = nil
        if settings.asksFaceID {
            show(.authenticating)
            guard await authenticator.authenticate(to: "Démarrer une conversation avec T3") else {
                show(.idle)
                return
            }
        }
        show(.connecting)
        microphoneOpen = settings.microphone == .open
        let call = makeCall()
        self.call = call
        do {
            let offer = try await call.start { [weak self, weak call] event in
                guard let self, let call else { return }
                await self.handle(event, from: call)
            }
            guard isCurrent(call) else { return }
            let session = try await client.openSession(offer: offer, timeZone: timeZone)
            guard isCurrent(call) else {
                // Ended while the companion opened it: close it there too.
                try? await client.closeSession(session)
                return
            }
            self.session = session
            try await call.accept(answer: session.answer)
        } catch {
            // Once ended, `finish` already closed what it could.
            guard isCurrent(call) else { return }
            await giveUp(call, SessionFailure(error))
        }
    }

    /// What the user types to the assistant. With no conversation running, it starts one, and the
    /// text goes out once it is live. False when the text could not go: the field keeps it.
    func say(_ text: String) async -> Bool {
        if state.isLive { return await deliver(text) }
        waitingText = text
        await start()
        if state == .idle { waitingText = nil }
        return state != .idle
    }

    /// The text that a call which ended too early never sent.
    func takeWaitingText() -> String? {
        defer { waitingText = nil }
        return waitingText
    }

    func levels() -> VoiceLevels {
        var levels = call?.levels() ?? VoiceLevels()
        if cut != nil {
            // The call still gives the level of the last moment before the cut.
            levels.assistant = 0
        } else if levels.assistant > 0 {
            heardAt = now()
        }
        return levels
    }

    /// A tap on the orb: it starts the call, then cuts the assistant, or opens and closes the
    /// microphone.
    func tap() async {
        if !state.isLive { await start() } else if settings.microphone != .hold { await toggleMute() }
    }

    /// A finger touches the orb, or leaves it.
    func hold(_ pressed: Bool) async {
        isHeld = pressed && state.isLive && settings.microphone == .hold
        guard settings.microphone == .hold else { return }
        microphoneOpen = pressed
        await setMuted(!pressed)
    }

    /// The Mute/Unmute button of the Live Activity, or VoiceOver on the orb. An open microphone
    /// stays open when the user cuts the assistant: they go on with their own words.
    func toggleMute() async {
        guard case let .live(muted) = state else { return }
        if !muted, cutAssistant() {
            await tellCut()
        } else {
            await setMuted(!muted)
        }
    }

    // MARK: Settings a running call follows

    func setMicrophone(_ mode: MicrophoneMode) async {
        settings.microphone = mode
        guard mode != .tap else { return }
        microphoneOpen = mode == .open
        await setMuted(!microphoneOpen)
    }

    /// Whoever holds the unlocked iPhone could then start a call: turning Face ID off asks for it.
    func setAsksFaceID(_ on: Bool) async {
        if !on, await !authenticator.authenticate(to: "Démarrer les appels sans Face ID") { return }
        settings.asksFaceID = on
    }

    func setPlaysWaitingSound(_ on: Bool) {
        settings.playsWaitingSound = on
        if !on { feedback.stopActingSound() }
    }

    func sendPreferences() async {
        guard let session else { return }
        try? await client.send(settings.callPreferences, in: session)
    }

    /// Nil when the companion cannot tell.
    func planLeft() async -> PlanLeft? {
        try? await client.planLeft()
    }

    // MARK: The call

    /// The End button, in the app or on the Live Activity.
    func end() async {
        guard state != .idle else {
            // After the app was killed, the End button of its Live Activity starts a new
            // process with no session: clear what the lock screen still shows.
            feedback.show(.idle)
            return
        }
        await finish(.user)
    }

    /// The Speaker button, in the app or on the Live Activity.
    func toggleSpeaker() {
        if state == .idle {
            // Like End: after the app was killed, its Live Activity still shows the microphone.
            feedback.show(.idle)
            return
        }
        guard case .live = state, let call else { return }
        do {
            try call.setSpeaker(!speaker)
        } catch {
            return
        }
        showSpeaker(!speaker)
    }

    private func handle(_ event: VoiceCallEvent, from call: VoiceCall) async {
        guard call === self.call else { return }
        if cut?.ends(with: event, at: now()) == true { endCut() }
        switch event {
        case .sessionStarted:
            guard state == .connecting || state == .reconnecting else { return }
            let isBack = liveSince != nil
            goLive(call)
            if liveSince == nil {
                liveSince = now()
                if settings.startsOnSpeaker, call.output == .iPhone { toggleSpeaker() }
            }
            let lostAt = pausedAt ?? self.lostAt
            pausedAt = nil
            self.lostAt = nil
            guard let session else { return }
            if settings.callPreferences != CallPreferences() { await sendPreferences() }
            if let lostAt, isBack {
                // The phone notices the loss about 9 s late, and it can cut a sentence.
                let lostSeconds = Int(now().timeIntervalSince(lostAt)) + 15
                try? await client.send(.reconnected, lostSeconds: lostSeconds, in: session)
            } else {
                try? await client.send(.connected, in: session)
            }
            if microphoneOpen { try? await client.send(.unmute, in: session) }
            if let text = waitingText, await deliver(text) { waitingText = nil }
        case .sessionClosed:
            await sessionClosed(call)
        case .userSpeaks:
            stopActing()
        case .assistantActs:
            acting = true
            resultArrived = false
            playActingSound()
        case .assistantLearns:
            resultArrived = true
        case .assistantSpeaks:
            guard cut == nil else { return }
            answerDue = false
            // Words before the result ("je m'en occupe") only put the sound off.
            if resultArrived { stopActing() } else if acting { playActingSound() }
        case .routeChanged:
            // The event can arrive after a tap turned the speaker on again, so read the route
            // now. A route change only ever turns the speaker off (spec #15, "Audio").
            output = call.output
            if output != .speaker { showSpeaker(false) }
            if closedByHeadset, output == .airPods || output == .headset {
                closedByHeadset = false
                feedback.play(.microphoneClosed)
            }
        case .dropped:
            guard state.isLive else { return }
            canRecover = true
            feedback.play(.lost)
            loseSound(of: call)
        case .recovered:
            guard canRecover, state == .reconnecting, let lostAt else { return }
            self.lostAt = nil
            canRecover = false
            goLive(call)
            guard let session else { return }
            let lostSeconds = Int(now().timeIntervalSince(lostAt)) + 6
            try? await client.send(.recovered, lostSeconds: lostSeconds, in: session)
            try? await client.send(microphoneOpen ? .unmute : .mute, in: session)
        case .lost:
            if state.isLive {
                feedback.play(.lost)
                loseSound(of: call)
                await reconnect(call)
            } else if canRecover, state == .reconnecting {
                await reconnect(call)
            } else if state == .connecting {
                await giveUp(call, .lost)
            } else if case .paused = state {
                letGo(call)
            }
        case .interrupted:
            await pause(call)
        case .canResume:
            await endLongPause()
            await resume()
        case .headsetLost:
            // Muted rather than going on with the phone's own microphone (spec #15, "Audio"), also
            // when a lost call comes back.
            closedByHeadset = microphoneOpen
            microphoneOpen = false
            await setMuted(true)
        case let .headsetMuteChanged(muted):
            await setMuted(muted, byHeadset: true)
        case .musicToggled:
            guard output == .airPods || output == .headset else { return }
            if let last = musicToggledAt, now().timeIntervalSince(last) < 2.5 {
                musicToggledAt = nil
                await toggleMute()
            } else {
                musicToggledAt = now()
            }
        case .called:
            guard state == .live(muted: true) else { return }
            Task { await setMuted(false) }
            await closeAfterSilence(of: 5)
        case .talks:
            if talkedAt != nil { await closeAfterSilence(of: 1.5) }
        case let .transcript(transcript):
            captions.read(transcript)
        case let .word(.assistant, text, _, end):
            lastWordEnd = end
            guard cut == nil else { return }
            heardAt = now()
            captions.hear(text)
        case .word(.user, _, _, _):
            break
        }
    }

    /// The user can press and talk, for the first time or again.
    private func goLive(_ call: VoiceCall) {
        output = call.output
        // A phone call takes the voice off the speaker, and a call over music starts on it.
        showSpeaker(output == .speaker)
        // Again, so that the next press on the AirPods does the opposite, also after a press
        // while connecting.
        call.setMuted(!microphoneOpen)
        show(.live(muted: !microphoneOpen))
        feedback.play(.start)
    }

    /// The user said "fin", or something went wrong: only the companion knows.
    private func sessionClosed(_ call: VoiceCall) async {
        guard let session else { return }
        show(.ending(.voice))
        call.setMuted(true)
        lostAt = nil
        stopActing()
        var problem: CallProblem?
        do {
            problem = try await client.problem(of: session)
        } catch CompanionError.unreachable {
            // It stopped just after it closed the session.
            problem = CallProblem(reason: .stopping, backAt: nil)
        } catch {}
        guard call === self.call else { return }
        if let problem {
            await giveUp(call, .companion(.voiceUnavailable(problem)))
        } else {
            await finish(.voice)
        }
    }

    private func deliver(_ text: String) async -> Bool {
        if cutAssistant() { await tellCut() }
        guard let session, (try? await client.say(text, in: session)) == true else { return false }
        captions.typed(text)
        answerDue = true
        return true
    }

    private func loseSound(of call: VoiceCall) {
        lostAt = now()
        stopActing()
        answerDue = false
        call.setMuted(true)
        show(.reconnecting)
    }

    /// Tries for 5 minutes, without Face ID: it is the same conversation. The companion closes
    /// the old session when it opens the new one. Only the loss and the end of the tries make a
    /// sound.
    private func reconnect(_ call: VoiceCall) async {
        guard let lostAt else { return }
        canRecover = false
        endCut()
        var failure = SessionFailure.lost
        // The call can be back, and even lost again, after each wait.
        while self.lostAt == lostAt, now().timeIntervalSince(pausedAt ?? lostAt) < Self.lossLimit {
            do {
                let offer = try await call.reconnect()
                let session = try await client.openSession(offer: offer, timeZone: timeZone, resumes: true)
                guard self.lostAt == lostAt else {
                    try? await client.closeSession(session)
                    return
                }
                self.session = session
                try await call.accept(answer: session.answer)
                failure = .lost
                await sleep(10)
            } catch {
                failure = SessionFailure(error)
                if failure.isFinal { break }
                await sleep(2)
            }
        }
        guard self.lostAt == lostAt else { return }
        await giveUp(call, failure)
    }

    /// Most pauses last a few seconds: a phone call that is declined, an alarm, Siri. So the call
    /// first keeps its connection. After a longer one, the companion ends the session by itself.
    private func pause(_ call: VoiceCall) async {
        let isConnected = state.isLive, session = self.session
        let pausedAt = self.pausedAt ?? lostAt ?? now()
        let end = pausedAt + Self.lossLimit
        self.pausedAt = pausedAt
        lostAt = nil
        call.setMuted(true)
        silence()
        feedback.stopActingSound()
        show(.paused(until: end))
        if !isConnected { letGo(call) }
        if let session { try? await client.send(.paused, in: session) }
        await sleep((pausedAt + Self.connectionKept).timeIntervalSince(now()))
        guard state == .paused(until: end) else { return }
        letGo(call)
        feedback.endActivity(at: end)
        await sleep(end.timeIntervalSince(now()) + 1)
        await endLongPause()
    }

    private func letGo(_ call: VoiceCall) {
        call.disconnect()
        session = nil
    }

    /// Within the first seconds the same session goes on. Later it is a new one, with the
    /// microphone closed: the user was elsewhere.
    private func resume() async {
        guard case .paused = state, let call, await call.takeAudioBack(), case .paused = state, let pausedAt else { return }
        if let session, now().timeIntervalSince(pausedAt) < Self.connectionKept {
            self.pausedAt = nil
            goLive(call)
            try? await client.send(.resumed, in: session)
            if let text = waitingText, await deliver(text) { waitingText = nil }
        } else {
            microphoneOpen = settings.microphone == .open
            loseSound(of: call)
            await reconnect(call)
        }
    }

    /// iOS suspends the app during a pause, and its timers: the clock tells that the call is over.
    private func endLongPause() async {
        if case let .paused(end) = state, now() >= end { await finish(.user) }
    }

    /// The iPhone can be in a pocket: the user hears that there is no call, then sees why.
    private func giveUp(_ call: VoiceCall, _ failure: SessionFailure) async {
        feedback.play(.gaveUp)
        await sleep(1)
        guard call === self.call else { return }
        await finish(.error(failure))
    }

    private func playActingSound() {
        if settings.playsWaitingSound { feedback.playActingSound() }
    }

    private func stopActing() {
        acting = false
        feedback.stopActingSound()
    }

    /// Mutes or unmutes the microphone at once. The companion is told so it counts muted
    /// time as silence; a failed request leaves the microphone as the user asked.
    private func setMuted(_ muted: Bool, byHeadset: Bool = false) async {
        guard case let .live(current) = state, current != muted, let call else { return }
        microphoneOpen = !muted
        if muted { talkedAt = nil }
        let cuts = !muted && cutAssistant()
        if !muted {
            closedByHeadset = false
            stopActing()
        }
        call.setMuted(muted)
        show(.live(muted: muted))
        // iOS plays its own sound for a press on the AirPods.
        if !byHeadset { feedback.play(muted ? .microphoneClosed : .microphoneOpen) }
        if cuts { await tellCut() }
        guard let session else { return }
        try? await client.send(muted ? .mute : .unmute, in: session)
    }

    /// Everything the user says starts a new wait.
    private func closeAfterSilence(of seconds: TimeInterval) async {
        let time = now()
        talkedAt = time
        await sleep(seconds)
        guard talkedAt == time else { return }
        talkedAt = nil
        // A call that comes back finds it closed.
        microphoneOpen = false
        await setMuted(true)
    }

    /// Silences the assistant at once when it speaks. What is left of its answer is never heard.
    private func cutAssistant() -> Bool {
        // It stops for 0.6 s at most between two sentences.
        guard state.isLive, cut == nil, now().timeIntervalSince(heardAt) < 0.8 else { return false }
        cuts += 1
        silence()
        stopActing()
        return true
    }

    private func silence() {
        cut = Cut(time: now(), lastWordEnd: lastWordEnd, isTurnComing: captions.isTurnComing)
        call?.setSilenced(true)
        captions.cut()
    }

    private func tellCut() async {
        guard let session else { return }
        try? await client.send(.cut, in: session)
    }

    private func endCut() {
        cut = nil
        call?.setSilenced(false)
        captions.goOn()
    }

    /// Closes the microphone at once, then the session on the companion if it has one.
    /// While the companion is still opening it, `start()` closes it when its answer arrives.
    private func finish(_ reason: EndReason) async {
        guard let call else { return }
        if case let .error(failure) = reason { lastFailure = failure }
        show(.ending(reason))
        call.hangUp()
        self.call = nil
        lostAt = nil
        pausedAt = nil
        closedByHeadset = false
        talkedAt = nil
        cut = nil
        stopActing()
        showSpeaker(false)
        captions.clear()
        answerDue = false
        liveSince = nil
        let session = self.session
        self.session = nil
        // After `session.closed` the companion has nothing left to close.
        if let session, reason != .voice { try? await client.closeSession(session) }
        show(.idle)
    }

    private func isCurrent(_ call: VoiceCall) -> Bool {
        call === self.call && state == .connecting
    }

    private func showSpeaker(_ on: Bool) {
        guard speaker != on else { return }
        speaker = on
        feedback.showSpeaker(on)
    }

    private func show(_ state: SessionState) {
        self.state = state
        feedback.show(state)
    }
}
