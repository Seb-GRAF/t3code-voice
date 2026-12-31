import Foundation
import Observation

/// When the microphone is open during a call.
enum MicrophoneMode: String, CaseIterable {
    /// A tap opens it, another one closes it.
    case tap
    /// Open while a finger holds the orb. A press on the AirPods or on the lock screen, which
    /// cannot hold, opens and closes it.
    case hold
    /// Open from the start of the call, until the user closes it.
    case open
}

/// What the orb is made of.
enum OrbMatter: String, CaseIterable {
    case silk
    case glass
    case character
}

/// The wool of the character.
enum CharacterColour: String, CaseIterable {
    case violet
    case pink
    case ecru
    case grey
}

enum CharacterEyes: String, CaseIterable {
    case round
    case small
    case large
}

/// How often the character looks around.
enum CharacterTemper: String, CaseIterable {
    case steady
    case curious
}

struct CharacterStyle: Hashable {
    var colour = CharacterColour.violet
    var eyes = CharacterEyes.round
    var temper = CharacterTemper.steady
}

/// When the lock screen shows what a thread asks. The names are Apple's, for notifications.
enum Previews: String, CaseIterable {
    case always
    case whenUnlocked
    case never

    func areShown(isUnlocked: Bool) -> Bool { self == .always || self == .whenUnlocked && isUnlocked }
}

/// What the user chose, kept on this iPhone.
@MainActor
@Observable
final class AppSettings {
    var microphone: MicrophoneMode {
        didSet { defaults.set(microphone.rawValue, forKey: "microphone") }
    }
    /// A call starts by itself when the app opens.
    var callsOnOpening: Bool {
        didSet { defaults.set(callsOnOpening, forKey: "callsOnOpening") }
    }
    /// Face ID at the start of a call. Allowing what an agent asks always needs it.
    var asksFaceID: Bool {
        didSet { defaults.set(asksFaceID, forKey: "asksFaceID") }
    }
    /// A call without a headset starts on the iPhone speaker.
    var startsOnSpeaker: Bool {
        didSet { defaults.set(startsOnSpeaker, forKey: "startsOnSpeaker") }
    }
    /// The music of the other apps goes on during a call, lower while the assistant speaks. The
    /// microphone is then the iPhone's: the one of the AirPods stops the music.
    var keepsMusic: Bool {
        didSet { defaults.set(keepsMusic, forKey: "keepsMusic") }
    }
    /// Opens the microphone during a call that keeps the music. Empty, nothing listens for it.
    var callWord: String {
        didSet { defaults.set(callWord, forKey: "callWord") }
    }
    /// The quiet sound while the assistant looks for its answer.
    var playsWaitingSound: Bool {
        didSet { defaults.set(playsWaitingSound, forKey: "playsWaitingSound") }
    }
    /// The assistant tells the tasks that complete during a call.
    var announcesFinished: Bool {
        didSet { defaults.set(announcesFinished, forKey: "announcesFinished") }
    }
    /// The iPhone does not lock while a call is on screen.
    var keepsScreenOn: Bool {
        didSet { defaults.set(keepsScreenOn, forKey: "keepsScreenOn") }
    }
    var orbMatter: OrbMatter {
        didSet { defaults.set(orbMatter.rawValue, forKey: "orbMatter") }
    }
    var character: CharacterStyle {
        didSet {
            defaults.set(character.colour.rawValue, forKey: "characterColour")
            defaults.set(character.eyes.rawValue, forKey: "characterEyes")
            defaults.set(character.temper.rawValue, forKey: "characterTemper")
        }
    }
    /// The threads that run and those that wait turn around the orb.
    var showsThreadsAround: Bool {
        didSet { defaults.set(showsThreadsAround, forKey: "showsThreadsAround") }
    }
    /// The orb moves less, and draws half the frames.
    var isCalm: Bool {
        didSet { defaults.set(isCalm, forKey: "isCalm") }
    }
    /// The orb and the call answer the finger with a vibration, and a request that reached its thread too.
    var vibrates: Bool {
        didSet { defaults.set(vibrates, forKey: "vibrates") }
    }
    var previews: Previews {
        didSet { defaults.set(previews.rawValue, forKey: "previews") }
    }
    /// The companion sends no alert before this time.
    var alertsPausedUntil: Date? {
        didSet { defaults.set(alertsPausedUntil, forKey: "alertsPausedUntil") }
    }
    /// The model of the threads the user starts, or nil for each project's own.
    var newThreadModel: ModelChoice? {
        didSet { defaults.set(newThreadModel.flatMap { try? JSONEncoder().encode($0) }, forKey: "newThreadModel") }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            "callsOnOpening": true, "asksFaceID": true, "playsWaitingSound": true, "announcesFinished": true,
            "keepsMusic": true, "callWord": "Majordome", "showsThreadsAround": true, "vibrates": true,
        ])
        microphone = defaults.string(forKey: "microphone").flatMap(MicrophoneMode.init) ?? .tap
        callsOnOpening = defaults.bool(forKey: "callsOnOpening")
        asksFaceID = defaults.bool(forKey: "asksFaceID")
        startsOnSpeaker = defaults.bool(forKey: "startsOnSpeaker")
        keepsMusic = defaults.bool(forKey: "keepsMusic")
        callWord = defaults.string(forKey: "callWord")!
        playsWaitingSound = defaults.bool(forKey: "playsWaitingSound")
        announcesFinished = defaults.bool(forKey: "announcesFinished")
        keepsScreenOn = defaults.bool(forKey: "keepsScreenOn")
        orbMatter = defaults.string(forKey: "orbMatter").flatMap(OrbMatter.init) ?? .silk
        character = CharacterStyle(
            colour: defaults.string(forKey: "characterColour").flatMap(CharacterColour.init) ?? .violet,
            eyes: defaults.string(forKey: "characterEyes").flatMap(CharacterEyes.init) ?? .round,
            temper: defaults.string(forKey: "characterTemper").flatMap(CharacterTemper.init) ?? .steady
        )
        showsThreadsAround = defaults.bool(forKey: "showsThreadsAround")
        isCalm = defaults.bool(forKey: "isCalm")
        vibrates = defaults.bool(forKey: "vibrates")
        previews = defaults.string(forKey: "previews").flatMap(Previews.init) ?? .whenUnlocked
        alertsPausedUntil = defaults.object(forKey: "alertsPausedUntil") as? Date
        newThreadModel = defaults.data(forKey: "newThreadModel")
            .flatMap { try? JSONDecoder().decode(ModelChoice.self, from: $0) }
    }

    var callPreferences: CallPreferences {
        CallPreferences(announceFinished: announcesFinished, newThreadModel: newThreadModel)
    }
}

/// What the companion follows of the settings during a call. Every session starts with these values.
struct CallPreferences: Encodable, Equatable {
    var announceFinished = true
    var newThreadModel: ModelChoice?
}
