import AVFoundation
import SwiftUI
import VisionKit

/// First launch: scan the QR code that `t3-voice pair` shows on the server. The camera looks
/// through the orb, which is there afterwards.
struct PairingView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                viewfinder
                VStack(spacing: 12) {
                    Text("Relie ton Mac")
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(Color.ink)
                        .accessibilityAddTraits(.isHeader)
                    explanation
                        .font(.body)
                        .foregroundStyle(Color.inkSoft)
                        .multilineTextAlignment(.center)
                        .frame(minHeight: 66, alignment: .top)
                }
                TextField("Nom de cet iPhone", text: $model.deviceName)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color.ink)
                    .submitLabel(.done)
                    .padding(.horizontal, 18)
                    .frame(minHeight: SpaceLayout.bar)
                    .glassEffect(.regular, in: .capsule)
                    .accessibilityLabel("Nom de cet iPhone")
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center, for: .alignment)
        .background(Color.ground.ignoresSafeArea())
        .animation(.smooth, value: model.pairingStatus)
        .task {
            if camera == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                camera = AVCaptureDevice.authorizationStatus(for: .video)
            }
        }
    }

    private var viewfinder: some View {
        let size: CGFloat = 300
        return OrbView(mood: mood, acting: model.pairingStatus == .pairing)
            .frame(width: size * OrbView.margin, height: size * OrbView.margin)
            .frame(width: size, height: size)
            .overlay {
                if camera == .authorized, DataScannerViewController.isSupported, model.pairingStatus == .scanning {
                    QRScannerView { text in Task { await model.scanned(text) } }
                        // A new view on each retry: the camera reports a code only when it first sees it.
                        .id(model.scanAttempt)
                        .frame(width: size * 0.84, height: size * 0.84)
                        .clipShape(.circle)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                }
            }
            .accessibilityHidden(true)
    }

    private var mood: OrbMood {
        switch model.pairingStatus {
        case .scanning: .rest
        case .pairing: .searching(lost: false)
        case .failed: .failed
        }
    }

    @ViewBuilder
    private var explanation: some View {
        switch model.pairingStatus {
        case .pairing:
            Text("Je me présente à ton Mac…")
        case let .failed(message):
            VStack(spacing: 14) {
                Text(message).foregroundStyle(Color.broken)
                Button("Scanner à nouveau") { model.retryScanning() }.buttonStyle(.answer)
            }
        case .scanning:
            if !DataScannerViewController.isSupported {
                Text("Cet appareil ne peut pas scanner de QR code.")
            } else if camera == .denied || camera == .restricted {
                VStack(spacing: 14) {
                    Text("J'ai besoin de la caméra pour lire le QR code.")
                    Button("Ouvrir les Réglages") {
                        if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
                    }
                    .buttonStyle(.answer)
                }
            } else {
                Text("Sur le Mac, lance « t3-voice pair », puis place le QR code dans le cercle.")
            }
        }
    }
}

/// The camera, reading QR codes. Each code is passed to `onScan` when the camera first sees it.
struct QRScannerView: UIViewControllerRepresentable {
    let onScan: @MainActor (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            isHighlightingEnabled: false
        )
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onScan: onScan)
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onScan: @MainActor (String) -> Void

        init(onScan: @escaping @MainActor (String) -> Void) {
            self.onScan = onScan
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case let .barcode(barcode) = item, let text = barcode.payloadStringValue {
                    onScan(text)
                }
            }
        }
    }
}
