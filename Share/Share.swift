import UIKit
import UniformTypeIdentifiers

/// "YouTube" in the share sheet: hands the link to the app, which plays it.
@objc(ShareController) final class ShareController: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Task { @MainActor in
            var link: String?
            for p in (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap({ $0.attachments ?? [] }) where link == nil {
                for t in [UTType.url, .plainText] where link == nil && p.hasItemConformingToTypeIdentifier(t.identifier) {
                    let x = try? await p.loadItem(forTypeIdentifier: t.identifier)
                    let s = (x as? URL)?.absoluteString ?? x as? String ?? (x as? Data).flatMap { String(data: $0, encoding: .utf8) }
                    link = s?.split(whereSeparator: \.isWhitespace).map(String.init).first { $0.contains("youtu") }
                }
            }
            guard let link else { return tell("That isn't a YouTube link.") }
            var c = URLComponents(); c.scheme = "quietplayer"; c.host = "play"; c.queryItems = [URLQueryItem(name: "u", value: link)]
            var r: UIResponder? = self
            while let x = r, !(x is UIApplication) { r = x.next }
            guard let app = r as? UIApplication, let u = c.url else { return copied(link) }
            app.open(u, options: [:]) { ok in Task { @MainActor in if ok { self.extensionContext?.completeRequest(returningItems: nil) } else { self.copied(link) } } }
        }
    }
    private func copied(_ s: String) { UIPasteboard.general.string = s; tell("Couldn’t open the app. The link is copied, so you can paste it in Search.") }
    private func tell(_ s: String) {
        let a = UIAlertController(title: "YouTube", message: s, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in self.extensionContext?.completeRequest(returningItems: nil) })
        present(a, animated: true)
    }
}
