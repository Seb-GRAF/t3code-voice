import Foundation

/// A voice of the ChatGPT account. The account describes it in English.
struct AccountVoice: Decodable, Equatable, Identifiable {
    let id: String
    let name: String
    let description: String?
    let accent: String?
    /// A few seconds of this voice, in French.
    let sampleUrl: URL?

    var isFrench: Bool { accent == "French" }

    /// "Voix de femme, accent irlandais".
    var detail: String {
        let words = description?.split(separator: " ") ?? []
        let speaker = words.last == "female" ? "voix de femme" : words.last == "male" ? "voix d'homme" : nil
        let parts = [speaker, isFrench ? nil : accent.map { Self.accents[$0] ?? $0 }].compactMap { $0 }.joined(separator: ", ")
        return parts.prefix(1).uppercased() + parts.dropFirst()
    }

    private static let accents = [
        "Arabic (Egypt)": "accent égyptien",
        "English (Australia)": "accent australien",
        "English (India)": "accent indien",
        "English (Ireland)": "accent irlandais",
        "English (United Kingdom)": "accent britannique",
        "English (United States)": "accent américain",
        "German": "accent allemand",
        "Hindi": "accent hindi",
        "Japanese": "accent japonais",
        "Korean": "accent coréen",
        "Mandarin Chinese": "accent chinois",
        "Portuguese (Brazil)": "accent brésilien",
        "Seasonal": "voix de Noël",
        "Spanish (Argentina)": "accent argentin",
        "Spanish (Mexico)": "accent mexicain",
        "Spanish (Spain)": "accent espagnol",
        "Turkish": "accent turc",
    ]
}

struct VoiceList: Decodable, Equatable {
    /// The id of the voice that speaks.
    var selected: String
    let voices: [AccountVoice]
}

@MainActor
protocol SamplePlayer: AnyObject {
    /// Returns at the end of the sample. Cancelled, it stops.
    func play(_ sample: URL) async
    /// How loud the sample is now, from 0 to 1.
    var level: Float { get }
}

/// The voice T3 speaks with. It is the one of the ChatGPT account, so the ChatGPT app has it too.
@MainActor
@Observable
final class Voices {
    private(set) var list: VoiceList?
    /// The companion could not give the first list, or change the voice.
    private(set) var hasFailed = false
    /// The voice the user listens to, and the last one they listened to.
    private(set) var playing: AccountVoice.ID?
    private(set) var tried: AccountVoice.ID?

    private let client: CompanionClient
    private let player: SamplePlayer
    private var sample: Task<Void, Never>?

    init(client: CompanionClient, player: SamplePlayer) {
        self.client = client
        self.player = player
    }

    var selected: AccountVoice? {
        list?.voices.first { $0.id == list?.selected }
    }

    func load() async {
        do {
            list = try await client.voices()
            hasFailed = false
        } catch {
            hasFailed = list == nil
        }
    }

    /// Plays the sample of a voice, or stops it when it plays.
    func listen(to voice: AccountVoice) {
        let wasPlaying = playing == voice.id
        stop()
        tried = voice.id
        hasFailed = false
        guard !wasPlaying, let url = voice.sampleUrl else { return }
        playing = voice.id
        sample = Task {
            await player.play(url)
            if !Task.isCancelled { playing = nil }
        }
    }

    func stop() {
        sample?.cancel()
        playing = nil
    }

    func levels() -> VoiceLevels {
        VoiceLevels(assistant: player.level)
    }

    /// Changes the voice of the account.
    func choose(_ voice: AccountVoice) async {
        guard let before = list?.selected else { return }
        list?.selected = voice.id
        do {
            try await client.choose(voice.id)
            hasFailed = false
        } catch {
            list?.selected = before
            hasFailed = true
        }
    }
}
