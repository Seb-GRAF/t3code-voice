import SwiftUI

/// How far a photo is on its way: a thread of silk goes around it, and leaves once T3 has it.
struct PhotoSilk: View {
    let photo: Photo
    let cornerRadius: CGFloat

    var body: some View {
        ZStack {
            Outline(cornerRadius: cornerRadius)
                .trim(from: 0, to: photo.hasArrived ? 1 : photo.sent)
                .stroke(Color.yours, style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
                .animation(.easeOut(duration: 0.5), value: photo.sent)
                .opacity(photo.hasArrived ? 0 : 1)
                .animation(.easeOut(duration: 0.35).delay(0.45), value: photo.hasArrived)
            if let symbol {
                Image(systemName: symbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.ink)
                    .frame(width: 30, height: 30)
                    .background(Color.ground.opacity(0.85), in: .circle)
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: symbol)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var symbol: String? {
        switch photo.state {
        case .leaving, .arrived: nil
        case .waiting: "wifi.slash"
        case .refused: "exclamationmark"
        }
    }

    /// Starts in the middle of the top, like a clock.
    private struct Outline: Shape {
        let cornerRadius: CGFloat

        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            for (corner, end) in [
                (CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY)),
                (CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.midX, y: rect.maxY)),
                (CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY)),
                (CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.midX, y: rect.minY)),
            ] {
                path.addArc(tangent1End: corner, tangent2End: end, radius: cornerRadius)
                path.addLine(to: end)
            }
            return path
        }
    }
}

extension Photo {
    /// What VoiceOver says of it.
    var stateLabel: String {
        switch state {
        case .leaving: "En route"
        case .waiting: "Attend le réseau"
        case .arrived: "Prête"
        case .refused: "N'a pas pu partir"
        }
    }
}
