import UIKit
import Capacitor

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }

        window = UIWindow(windowScene: windowScene)
        window?.rootViewController = CAPBridgeViewController()
        window?.makeKeyAndVisible()

        SceneDelegateProxy.shared.scene(scene, willConnectTo: session, options: connectionOptions)
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        // The screens load live from app.oneworldlabs.ai (capacitor.config.json server.url), so web
        // releases reach every phone on the next open with no store update, the same as the Android app.
        // This check covers the app shell itself: when the App Store has a newer version than the one
        // installed, ask the member to update and send them straight to the store page.
        AppStoreUpdateCheck.shared.checkIfDue(from: window?.rootViewController)
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        SceneDelegateProxy.shared.scene(scene, openURLContexts: URLContexts)
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        SceneDelegateProxy.shared.scene(scene, continue: userActivity)
    }
}

/// Compares the installed version with the App Store's current version (Apple's public lookup,
/// no key needed) and shows "A new version is available" with Update / Not now.
/// - Checks at most once every 6 hours, on open or on return to the app.
/// - "Not now" hides the prompt for that store version for 24 hours, then it asks again.
/// - Fails silently: no network, no store listing yet, or any odd answer means no prompt.
final class AppStoreUpdateCheck {
    static let shared = AppStoreUpdateCheck()

    private let checkEvery: TimeInterval = 6 * 60 * 60
    private let snoozeFor: TimeInterval = 24 * 60 * 60
    private let lastCheckKey = "ow.storeUpdate.lastCheck"
    private let snoozedVersionKey = "ow.storeUpdate.snoozedVersion"
    private let snoozedAtKey = "ow.storeUpdate.snoozedAt"
    private var inFlight = false
    private var showing = false

    func checkIfDue(from presenter: UIViewController?) {
        let defaults = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        if inFlight || showing || now - defaults.double(forKey: lastCheckKey) < checkEvery { return }
        guard let bundleId = Bundle.main.bundleIdentifier,
              let installed = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return }
        inFlight = true

        // Ask the member's own store first, then the US store, since a listing may not be in every country.
        var countries: [String] = []
        if let region = (Locale.current as NSLocale).countryCode?.lowercased() { countries.append(region) }
        if !countries.contains("us") { countries.append("us") }

        lookup(bundleId: bundleId, countries: countries) { result in
            DispatchQueue.main.async {
                self.inFlight = false
                guard let found = result else { return }
                let storeVersion = found.0
                let trackId = found.1
                defaults.set(now, forKey: self.lastCheckKey)
                guard AppStoreUpdateCheck.isNewer(storeVersion, than: installed) else { return }
                if defaults.string(forKey: self.snoozedVersionKey) == storeVersion,
                   now - defaults.double(forKey: self.snoozedAtKey) < self.snoozeFor { return }
                self.prompt(storeVersion: storeVersion, trackId: trackId, from: presenter)
            }
        }
    }

    private func lookup(bundleId: String, countries: [String], completion: @escaping ((String, Int)?) -> Void) {
        guard let country = countries.first else { completion(nil); return }
        var parts = URLComponents(string: "https://itunes.apple.com/lookup")
        parts?.queryItems = [
            URLQueryItem(name: "bundleId", value: bundleId),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "_", value: String(Int(Date().timeIntervalSince1970))),
        ]
        guard let url = parts?.url else { completion(nil); return }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        URLSession.shared.dataTask(with: request) { data, _, _ in
            if let data = data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let results = json["results"] as? [[String: Any]],
               let first = results.first,
               let version = first["version"] as? String,
               let trackId = first["trackId"] as? Int {
                completion((version, trackId))
            } else {
                self.lookup(bundleId: bundleId, countries: Array(countries.dropFirst()), completion: completion)
            }
        }.resume()
    }

    /// "1.10.0" is newer than "1.9.2"; missing parts count as 0.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private func prompt(storeVersion: String, trackId: Int, from presenter: UIViewController?) {
        guard var top = presenter else { return }
        while let next = top.presentedViewController { top = next }
        if top is UIAlertController { return }

        let spanish = (Locale.preferredLanguages.first ?? "en").lowercased().hasPrefix("es")
        let title = spanish ? "Hay una nueva versión" : "A new version is available"
        let message = spanish ? "Actualiza One World para tener lo último." : "Update One World to get the latest."
        let update = spanish ? "Actualizar" : "Update"
        let later = spanish ? "Ahora no" : "Not now"

        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: later, style: .cancel) { _ in
            let defaults = UserDefaults.standard
            defaults.set(storeVersion, forKey: self.snoozedVersionKey)
            defaults.set(Date().timeIntervalSince1970, forKey: self.snoozedAtKey)
            self.showing = false
        })
        let updateAction = UIAlertAction(title: update, style: .default) { _ in
            self.showing = false
            if let url = URL(string: "itms-apps://itunes.apple.com/app/id\(trackId)") {
                UIApplication.shared.open(url)
            }
        }
        alert.addAction(updateAction)
        alert.preferredAction = updateAction
        showing = true
        top.present(alert, animated: true)
    }
}
