import SwiftUI

/// The alerts that come outside a call, and how to have none for a while.
struct AlertSettings: View {
    @Environment(ThreadStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    /// iOS shows none of them.
    @State private var areRefused = false
    @State private var isAsking = false
    @State private var hasFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if areRefused {
                row("Ton iPhone les refuse", "Autorise les notifications pour savoir quand un thread t'attend.", action: "Autoriser") {
                    openURL(URL(string: UIApplication.openNotificationSettingsURLString)!)
                }
            } else if let end = settings.alertsPausedUntil {
                row("En pause jusqu'à \(end.timeOfPause)", "Ce qui t'attend encore à ce moment-là sera annoncé.", action: "Reprendre") {
                    pause(until: nil)
                }
            } else {
                Text("T3 te prévient quand un thread t'attend ou échoue. Pour une pause :")
                    .font(.subheadline)
                    .foregroundStyle(Color.inkSoft)
                TimelineView(.everyMinute) { _ in
                    let choices = AlertPause.choices(at: .now)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { ForEach(choices, id: \.title, content: choice) }
                        VStack(spacing: 8) { ForEach(choices, id: \.title, content: choice) }
                    }
                }
            }
            if hasFailed {
                Text("Ton Mac n'a pas répondu : les alertes \(settings.alertsPausedUntil == nil ? "ne sont pas" : "sont encore") en pause.")
                    .font(.subheadline)
                    .foregroundStyle(Color.broken)
                    .transition(.opacity)
            }
        }
        .disabled(isAsking)
        .opacity(isAsking ? 0.5 : 1)
        .scenePadding(.horizontal)
        .padding(.top, 8)
        .animation(.smooth(duration: 0.3), value: settings.alertsPausedUntil)
        .animation(.smooth(duration: 0.3), value: hasFailed)
        .animation(.smooth(duration: 0.3), value: isAsking)
        // The button of the home also ends the pause.
        .onChange(of: settings.alertsPausedUntil) { hasFailed = false }
        .task(id: scenePhase) { areRefused = await PushNotifications.areRefused }
    }

    private func choice(_ pause: AlertPause) -> some View {
        Button { self.pause(until: pause.end) } label: {
            VStack(spacing: 2) {
                Text(pause.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                Text("jusqu'à \(pause.end.clock)").font(.footnote).monospacedDigit().foregroundStyle(Color.inkSoft)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Color.ink.opacity(0.06), in: .rect(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Met les alertes en pause")
    }

    private func row(_ title: String, _ detail: String, action: String, act: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            SettingsLabel(title: title, detail: detail)
            Button(action, action: act)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.yours)
                .frame(minHeight: 44)
        }
    }

    private func pause(until end: Date?) {
        Task {
            isAsking = true
            hasFailed = await !store.pauseAlerts(until: end)
            isAsking = false
        }
    }
}

/// On the home while no alert comes: until when. A touch ends the pause.
struct AlertPauseButton: View {
    @Environment(ThreadStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @State private var isAsking = false

    var body: some View {
        ZStack {
            if let end = settings.alertsPausedUntil {
                Button {
                    Task {
                        isAsking = true
                        if await !store.pauseAlerts(until: nil) {
                            store.problem = "Ton Mac n'a pas répondu : les alertes sont encore en pause."
                        }
                        isAsking = false
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "bell.slash.fill").foregroundStyle(Color.inkSoft)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) {
                                Text("Jusqu'à \(end.clock)").foregroundStyle(Color.ink)
                                Text("Reprendre").foregroundStyle(Color.yours)
                            }
                            Text(end.clock).foregroundStyle(Color.ink)
                        }
                        .lineLimit(1)
                    }
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .padding(.horizontal, 15)
                    .frame(minHeight: 44)
                    .contentShape(.capsule)
                }
                .glassEffect(.regular.interactive(), in: .capsule)
                .disabled(isAsking)
                // What went wrong is said at the same place.
                .opacity(store.problem != nil ? 0 : isAsking ? 0.5 : 1)
                .accessibilityLabel("Alertes en pause jusqu'à \(end.timeOfPause)")
                .accessibilityHint("Les alertes reprennent")
                .transition(.blurReplace)
            }
        }
        .animation(Space.spring, value: settings.alertsPausedUntil)
        .sensoryFeedback(.selection, trigger: settings.alertsPausedUntil)
    }
}
