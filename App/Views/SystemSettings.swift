import UIKit

@MainActor
enum SystemSettings {
    /// Opens the Settings app, where connected AirPods have their own row at
    /// the top that leads to Automatic Ear Detection.
    ///
    /// iOS has no public link to a paired accessory's page, and none at all to
    /// that one switch, so this is as close as a link gets. `App-prefs:` is an
    /// undocumented scheme: App Review rejects it, and it ignores any path to
    /// a particular pane (checked on iOS 27). If a future iOS drops it, this
    /// falls back to the app's own page in Settings.
    static func open() {
        let app = UIApplication.shared
        guard let settings = URL(string: "App-prefs:") else { return }
        app.open(settings) { opened in
            guard !opened, let fallback = URL(string: UIApplication.openSettingsURLString) else { return }
            app.open(fallback)
        }
    }
}
