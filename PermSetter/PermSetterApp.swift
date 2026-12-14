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

enum TCCReset {
    private static let token = try! NSRegularExpression(pattern: "^[A-Za-z0-9._-]+$")

    static func run(service: String, bundleIDs: [String]) -> ResetOutcome {
        guard isSafe(service) else {
            return ResetOutcome(ok: false, message: "That permission name cannot be passed to tccutil.")
        }
        let commands = bundleIDs.filter(isSafe).map { bundleID in
            "tccutil reset \(shellQuote(service)) \(shellQuote(bundleID)) || fail=1"
        }
        guard !commands.isEmpty else {
            return ResetOutcome(ok: false, message: "No application had a bundle identifier PermSetter can pass to tccutil.")
        }
        let shell = "fail=0; " + commands.joined(separator: "; ") + "; echo PERMSETTER_EXIT:$fail"
        let escaped = shell
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = """
        tell application "Terminal"
            activate
            set theTab to do script "\(escaped)"
            repeat 720 times
                delay 0.25
                try
                    if not busy of theTab then exit repeat
                end try
            end repeat
            set theText to ""
            try
                set theText to history of theTab as text
            end try
            try
                close (window of theTab) saving no
            end try
            return theText
        end tell
        """
        var error: NSDictionary?
        let descriptor = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error, (error["NSAppleScriptErrorNumber"] as? Int ?? 0) != 0 {
            let number = error["NSAppleScriptErrorNumber"] as? Int ?? 0
            if number == -1743 {
                return ResetOutcome(ok: false, message: "Allow PermSetter to control Terminal in System Settings, Privacy & Security, Automation. Then reset again.")
            }
            let message = error["NSAppleScriptErrorMessage"] as? String ?? "Terminal did not run the reset."
            return ResetOutcome(ok: false, message: message)
        }
        let text = descriptor?.stringValue ?? ""
        if text.contains("PERMSETTER_EXIT:0") {
            return ResetOutcome(ok: true, message: "Reset \(service) for \(commands.count) application\(commands.count == 1 ? "" : "s").")
        }
        if text.contains("PERMSETTER_EXIT:") {
            let detail = text
                .replacingOccurrences(of: "PERMSETTER_EXIT:1", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = String(detail.suffix(500))
            return ResetOutcome(ok: false, message: tail.isEmpty ? "tccutil reported a problem." : tail)
        }
        return ResetOutcome(ok: false, message: "Terminal did not finish. Allow PermSetter to control Terminal in System Settings, Privacy & Security, Automation, then reset again.")
    }

    private static func isSafe(_ value: String) -> Bool {
        let range = NSRange(location: 0, length: (value as NSString).length)
        return token.firstMatch(in: value, options: [], range: range) != nil
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

@main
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

        let fileItem = NSMenuItem()
        main.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenu.addItem(menuItem("Refresh Applications", #selector(refresh(_:)), "r", self))
        fileItem.submenu = fileMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit

        let windowItem = NSMenuItem()
        main.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(menuItem("Reveal in Finder", #selector(revealInFinder(_:)), "", self))
        windowItem.submenu = windowMenu

        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }

    private func menuItem(_ title: String, _ action: Selector, _ key: String, _ target: AnyObject) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target
        return item
    }

    private func buildWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "PermSetter"
        window.minSize = NSSize(width: 780, height: 480)
        window.center()

        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false

        let left = NSView()
        searchField = NSSearchField()
        searchField.placeholderString = "Filter applications"
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        let refreshButton = NSButton(title: "Refresh", target: self, action: #selector(refresh(_:)))
        refreshButton.bezelStyle = .rounded
        refreshButton.translatesAutoresizingMaskIntoConstraints = false

        allAppsButton = NSButton(checkboxWithTitle: "All applications", target: self, action: #selector(toggleAllApps))
        allAppsButton.translatesAutoresizingMaskIntoConstraints = false

        table = NSTableView()
        table.headerView = nil
        table.rowHeight = 40
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("app"))
        column.title = "Application"
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        left.addSubview(searchField)
        left.addSubview(refreshButton)
        left.addSubview(allAppsButton)
        left.addSubview(scroll)

        let right = NSView()
        nameLabel = label(font: .systemFont(ofSize: 22, weight: .semibold), lines: 2)
        idLabel = label(font: .monospacedSystemFont(ofSize: 12, weight: .regular), lines: 2)
        pathLabel = label(font: .systemFont(ofSize: 12), lines: 3)
        pathLabel.textColor = .secondaryLabelColor

        let serviceCaption = label(font: .systemFont(ofSize: 13, weight: .medium), lines: 1)
        serviceCaption.stringValue = "Permission"
        servicePopup = NSPopUpButton()
        servicePopup.addItems(withTitles: PrivacyService.names)
        servicePopup.translatesAutoresizingMaskIntoConstraints = false

        resetButton = NSButton(title: "Reset to default", target: self, action: #selector(resetSelected))
        resetButton.bezelStyle = .rounded
        resetButton.keyEquivalent = "\r"
        resetButton.translatesAutoresizingMaskIntoConstraints = false

        let other = NSButton(title: "Choose Another App…", target: self, action: #selector(chooseOther))
        other.bezelStyle = .rounded
        other.translatesAutoresizingMaskIntoConstraints = false

        revealButton = NSButton(title: "Reveal in Finder", target: self, action: #selector(revealInFinder(_:)))
        revealButton.bezelStyle = .rounded
        revealButton.translatesAutoresizingMaskIntoConstraints = false

        quitButton = NSButton(title: "Quit", target: self, action: #selector(quit(_:)))
        quitButton.bezelStyle = .rounded
        quitButton.translatesAutoresizingMaskIntoConstraints = false

        let note = label(font: .systemFont(ofSize: 12), lines: 4)
        note.textColor = .secondaryLabelColor
        note.stringValue = "Asks Terminal to run tccutil for this Mac user. Allow PermSetter to control Terminal when macOS asks. The app asks again the next time it needs access. This does not grant access. Location Services is changed in System Settings."

        status = label(font: .monospacedSystemFont(ofSize: 11, weight: .regular), lines: 6)
        status.stringValue = "Pick an application."

        right.addSubview(nameLabel)
        right.addSubview(idLabel)
        right.addSubview(pathLabel)
        right.addSubview(serviceCaption)
        right.addSubview(servicePopup)
        right.addSubview(resetButton)
        right.addSubview(other)
        right.addSubview(revealButton)
        right.addSubview(quitButton)
        right.addSubview(note)
        right.addSubview(status)
        split.addSubview(left)
        split.addSubview(right)
        window.contentView?.addSubview(split)

        let pad: CGFloat = 16
        NSLayoutConstraint.activate([
            split.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor),
            split.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
            split.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor),

            searchField.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: pad),
            searchField.trailingAnchor.constraint(equalTo: refreshButton.leadingAnchor, constant: -8),
            searchField.topAnchor.constraint(equalTo: left.topAnchor, constant: pad),
            refreshButton.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -pad),
            refreshButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            allAppsButton.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: pad),
            allAppsButton.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -pad),
            allAppsButton.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: pad),
            scroll.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -pad),
            scroll.topAnchor.constraint(equalTo: allAppsButton.bottomAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: left.bottomAnchor, constant: -pad),

            nameLabel.leadingAnchor.constraint(equalTo: right.leadingAnchor, constant: pad),
            nameLabel.trailingAnchor.constraint(equalTo: right.trailingAnchor, constant: -pad),
            nameLabel.topAnchor.constraint(equalTo: right.topAnchor, constant: pad),
            idLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            idLabel.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
            idLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 8),
            pathLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            pathLabel.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
            pathLabel.topAnchor.constraint(equalTo: idLabel.bottomAnchor, constant: 4),
            serviceCaption.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            serviceCaption.topAnchor.constraint(equalTo: pathLabel.bottomAnchor, constant: 20),
            servicePopup.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            servicePopup.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
            servicePopup.topAnchor.constraint(equalTo: serviceCaption.bottomAnchor, constant: 6),
            resetButton.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            resetButton.topAnchor.constraint(equalTo: servicePopup.bottomAnchor, constant: 16),
            other.leadingAnchor.constraint(equalTo: resetButton.trailingAnchor, constant: 8),
            other.centerYAnchor.constraint(equalTo: resetButton.centerYAnchor),
            revealButton.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            revealButton.topAnchor.constraint(equalTo: resetButton.bottomAnchor, constant: 8),
            note.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            note.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
            note.topAnchor.constraint(equalTo: revealButton.bottomAnchor, constant: 16),
            status.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
            status.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 12),
            status.bottomAnchor.constraint(lessThanOrEqualTo: quitButton.topAnchor, constant: -12),
            quitButton.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
            quitButton.bottomAnchor.constraint(equalTo: right.bottomAnchor, constant: -pad)
        ])
        split.setPosition(340, ofDividerAt: 0)
        show(nil)
    }

    private func label(font: NSFont, lines: Int) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: "")
        field.font = font
        field.maximumNumberOfLines = lines
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false
        return field
    }

    private func reload() {
        apps = AppCatalog.load()
        window.subtitle = apps.count == 1 ? "1 application" : "\(apps.count) applications"
        applyFilter()
    }

    private func applyFilter() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            shown = apps
        } else {
            shown = apps.filter {
                $0.name.localizedCaseInsensitiveContains(query) || $0.bundleID.localizedCaseInsensitiveContains(query)
            }
        }
        adjustingSelection = true
        table.reloadData()
        if !shown.isEmpty && (table.selectedRow < 0 || table.selectedRow >= shown.count) {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        adjustingSelection = false
        show(selectedApp())
    }

    private func selectedApp() -> InstalledApp? {
        let row = table.selectedRow
        guard row >= 0, row < shown.count else { return nil }
        return shown[row]
    }

    private func allAppsSelected() -> Bool {
        allAppsButton.state == .on
    }

    private func resetTargets() -> [InstalledApp] {
        if allAppsSelected() {
            var seen = Set<String>()
            return apps.filter { seen.insert($0.bundleID).inserted }
        }
        if let app = selectedApp() { return [app] }
        return []
    }

    private func show(_ app: InstalledApp?) {
        if allAppsSelected() {
            let count = resetTargets().count
            nameLabel.stringValue = "All applications"
            idLabel.stringValue = count == 1 ? "1 application" : "\(count) applications"
            pathLabel.stringValue = "Every application PermSetter found, including ones hidden by the filter."
            resetButton.isEnabled = count > 0
            revealButton.isEnabled = false
            return
        }
        nameLabel.stringValue = app?.name ?? "No application selected"
        idLabel.stringValue = app?.bundleID ?? ""
        pathLabel.stringValue = app?.url.path ?? ""
        resetButton.isEnabled = app != nil
        revealButton.isEnabled = app != nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView
            ?? NSTableCellView()
        cell.identifier = id
        if cell.textField == nil {
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            image.imageScaling = .scaleProportionallyUpOrDown
            let text = NSTextField(labelWithString: "")
            text.translatesAutoresizingMaskIntoConstraints = false
            text.lineBreakMode = .byTruncatingTail
            cell.addSubview(image)
            cell.addSubview(text)
            cell.imageView = image
            cell.textField = text
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 28),
                image.heightAnchor.constraint(equalToConstant: 28),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 8),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        let app = shown[row]
        let icon = NSWorkspace.shared.icon(forFile: app.url.path)
        icon.size = NSSize(width: 28, height: 28)
        cell.imageView?.image = icon
        cell.textField?.stringValue = app.name
        cell.textField?.font = .systemFont(ofSize: 13, weight: .medium)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if adjustingSelection { return }
        if allAppsSelected() {
            allAppsButton.state = .off
        }
        show(selectedApp())
    }

    @objc private func toggleAllApps() {
        show(selectedApp())
    }

    @objc private func refresh(_ sender: Any?) {
        reload()
    }

    @objc private func revealInFinder(_ sender: Any?) {
        guard let app = selectedApp(), !allAppsSelected() else { return }
        NSWorkspace.shared.activateFileViewerSelecting([app.url])
    }

    @objc private func quit(_ sender: Any?) {
        NSApp.terminate(sender)
    }

    @objc private func openPrivacy(_ sender: Any?) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    func controlTextDidChange(_ obj: Notification) {
        applyFilter()
    }

    @objc private func chooseOther() {
        let panel = NSOpenPanel()
        panel.title = "Choose an application"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        guard panel.runModal() == .OK, let url = panel.url, let app = AppCatalog.readPublic(url) else { return }
        if !apps.contains(where: { $0.url == app.url }) {
            apps.append(app)
            apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        searchField.stringValue = ""
        applyFilter()
        if let index = shown.firstIndex(where: { $0.url == app.url }) {
            adjustingSelection = true
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            adjustingSelection = false
            table.scrollRowToVisible(index)
            show(selectedApp())
        }
    }

    @objc private func resetSelected() {
        let targets = resetTargets()
        guard !targets.isEmpty else { return }
        let service = servicePopup.titleOfSelectedItem ?? PrivacyService.all
        let alert = NSAlert()
        if targets.count == 1, let app = targets.first {
            alert.messageText = "Reset \(service) for \(app.name)?"
            alert.informativeText = "macOS forgets the saved decision for \(app.bundleID). The app asks again the next time it needs that access. Nothing is granted."
        } else {
            alert.messageText = "Reset \(service) for all \(targets.count) applications?"
            alert.informativeText = "macOS forgets the saved decision for every application in the list. Each app asks again the next time it needs that access. Nothing is granted."
        }
        alert.addButton(withTitle: "Reset")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        resetButton.isEnabled = false
        allAppsButton.isEnabled = false
        let count = targets.count
        let ids = targets.map(\.bundleID)
        status.stringValue = "Asking Terminal to run tccutil reset \(service) for \(count) application\(count == 1 ? "" : "s")."
        DispatchQueue.main.async {
            let result = TCCReset.run(service: service, bundleIDs: ids)
            self.status.stringValue = result.message
            self.allAppsButton.isEnabled = true
            self.show(self.selectedApp())
        }
    }
}

private extension AppCatalog {
    static func readPublic(_ url: URL) -> InstalledApp? { read(url) }
}
