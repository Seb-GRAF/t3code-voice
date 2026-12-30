import SwiftUI
import UniformTypeIdentifiers

/// The sheet of "T3 Voice" among the ways to share of iOS.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let client = CompanionClient(transport: URLSessionTransport(), store: PairedConnection())
        let share = Share(client: client, newThreadModel: try? KeychainStore.newThreadModel.load())
        let context = extensionContext!
        let host = UIHostingController(rootView: ShareView(share: share) { context.completeRequest(returningItems: nil) })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        for case let item as NSExtensionItem in context.inputItems { read(item, into: share, client: client) }
    }

    private func read(_ item: NSExtensionItem, into share: Share, client: CompanionClient) {
        for provider in item.attachments ?? [] {
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                // One after the other: iOS leaves little memory to a share sheet.
                let before = share.photos.last
                share.photos.append(Photo(id: UUID(), read: {
                    _ = await before?.jpeg
                    guard let data = await provider.image() else { return nil }
                    return await photoJPEG(from: data)
                }, client: client, sleep: { try? await Task.sleep(for: .seconds($0)) }))
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                // The title of the page. When an app shares a text next to it, this is that text again.
                let title = item.attachments?.count == 1 ? item.attributedContentText?.string : nil
                Task {
                    guard let url = await provider.url() else { return }
                    share.link = Share.Link(title: title, url: url)
                }
            } else {
                Task { share.text = await provider.text() ?? "" }
            }
        }
    }
}

/// The pairing of the app. Only the app changes it: this sheet can end at any time.
private struct PairedConnection: ConnectionStore {
    func load() throws -> CompanionConnection? { try KeychainStore.connection.load() }
    func save(_ connection: CompanionConnection) {}
    func delete() {}
}

private extension NSItemProvider {
    /// Photos gives a file. Other apps also give what they have in memory.
    func image() async -> Data? {
        switch await item(of: .image) {
        case let file as URL: try? Data(contentsOf: file)
        case let image as UIImage: image.jpegData(compressionQuality: 1)
        case let data as Data: data
        default: nil
        }
    }

    func text() async -> String? {
        switch await item(of: .plainText) {
        case let text as String: text
        case let data as Data: String(decoding: data, as: UTF8.self)
        default: nil
        }
    }

    func url() async -> URL? { await item(of: .url) as? URL }

    private func item(of type: UTType) async -> NSSecureCoding? { try? await loadItem(forTypeIdentifier: type.identifier) }
}
