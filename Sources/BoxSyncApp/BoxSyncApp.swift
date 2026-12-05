import SwiftUI
import BoxSyncCore

/// `--check` runs the headless connection check (see `Diagnose`), anything else starts the menu bar app.
@main
@MainActor
enum Entry {
    static func main() {
        // Before anything connects: only this unsandboxed app can read the old login-keychain items. On failure nothing
        // connects (KeychainHostKeys refuses) and the next start tries again.
        do { try Keychain.migrateLegacyItems() }
        catch { FileHandle.standardError.write(Data("Schlüsselbund-Übernahme fehlgeschlagen: \(error.localizedDescription)\n".utf8)) }
        if let options = Diagnose.parse(CommandLine.arguments) { Diagnose.run(options) }
        BoxSyncApp.main()
    }
}

struct BoxSyncApp: App {
    @StateObject private var env = AppEnvironment()

    var body: some Scene {
        MenuBarExtra {
            MenuContent(env: env)
        } label: {
            StatusIcon(env: env)
        }
        Window("BoxSync Einstellungen", id: "settings") {
            SettingsView(env: env)
        }
        .windowResizability(.contentSize)
    }
}

private struct StatusIcon: View {
    @ObservedObject var env: AppEnvironment
    var body: some View { Image(systemName: statusSymbol(env)) }
}
