import AppKit

struct InstalledApp {
    let name: String
    let bundleID: String
    let url: URL
}

enum PrivacyService {
    static let all = "All"
    static let names = [
        "All",
        "Accessibility",
        "AddressBook",
        "AppleEvents",
        "AudioCapture",
        "BluetoothAlways",
        "Calendar",
        "Camera",
        "DeveloperTool",
        "FileProviderPresence",
        "ListenEvent",
        "MediaLibrary",
        "Microphone",
        "Motion",
        "Photos",
        "PhotosAdd",
        "Reminders",
        "ScreenCapture",
        "SpeechRecognition",
        "SystemPolicyAllFiles",
        "SystemPolicyDesktopFolder",
        "SystemPolicyDocumentsFolder",
        "SystemPolicyDownloadsFolder",
        "SystemPolicyNetworkVolumes",
        "SystemPolicyRemovableVolumes",
        "SystemPolicySysAdminFiles"
    ]
}

enum AppCatalog {
    static func load() -> [InstalledApp] {
        var found: [InstalledApp] = []
        let root = URL(fileURLWithPath: "/Applications", isDirectory: true)
        collect(in: root, depth: 0, into: &found)
        let home = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
        if FileManager.default.fileExists(atPath: home.path) {
            collect(in: home, depth: 0, into: &found)
        }
        var seen = Set<String>()
        return found
            .filter { seen.insert($0.bundleID + $0.url.path).inserted }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func collect(in directory: URL, depth: Int, into found: inout [InstalledApp]) {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return }
        for url in items {
            if url.pathExtension == "app" {
                if let app = read(url) { found.append(app) }
                continue
            }
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir && depth < 1 {
                collect(in: url, depth: depth + 1, into: &found)
            }
        }
    }

    private static func read(_ url: URL) -> InstalledApp? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let info = url.appendingPathComponent("Contents/Info.plist")
        guard let plist = NSDictionary(contentsOf: info),
              let bundleID = plist["CFBundleIdentifier"] as? String,
              !bundleID.isEmpty else { return nil }
        let display = (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        return InstalledApp(name: display, bundleID: bundleID, url: url)
    }
}

struct ResetOutcome {
    let ok: Bool
    let message: String
}

enum PermSetterMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private var window: NSWindow!
    private var apps: [InstalledApp] = []
    private var shown: [InstalledApp] = []
    private var table: NSTableView!
    private var searchField: NSSearchField!
    private var allAppsButton: NSButton!
    private var nameLabel: NSTextField!
    private var idLabel: NSTextField!
    private var pathLabel: NSTextField!
    private var servicePopup: NSPopUpButton!
    private var resetButton: NSButton!
    private var revealButton: NSButton!
    private var quitButton: NSButton!
    private var status: NSTextField!
    private var adjustingSelection = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        buildWindow()
        reload()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func installMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu(title: "PermSetter")
        appMenu.addItem(menuItem("About PermSetter", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "", NSApp))
        appMenu.addItem(.separator())
        appMenu.addItem(menuItem("Privacy & Security…", #selector(openPrivacy(_:)), "", self))
        appMenu.addItem(.separator())
        appMenu.addItem(menuItem("Hide PermSetter", #selector(NSApplication.hide(_:)), "h", NSApp))
        let hideOthers = menuItem("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", NSApp)
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(menuItem("Show All", #selector(NSApplication.unhideAllApplications(_:)), "", NSApp))
        appMenu.addItem(.separator())
        appMenu.addItem(menuItem("Quit PermSetter", #selector(NSApplication.terminate(_:)), "q", NSApp))
        appItem.submenu = appMenu

// The rest of this source file is not published.
