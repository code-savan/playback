import AppKit
import SwiftUI
import PlaybackCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var players: [PlayerController] = []
    private var folders: [FolderBrowserController] = []
    private var welcome: NSWindowController?
    private var openedSomething = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build(target: self)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Command-line paths (handy for development): Playback file.mkv
        let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        for a in args { open(URL(fileURLWithPath: a)) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            if !self.openedSomething { self.showWelcome() }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach(open)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showWelcome() }
        return true
    }

    // MARK: Opening

    func open(_ url: URL) {
        openedSomething = true
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        welcome?.close()
        if isDir.boolValue {
            openFolder(url)
            return
        }
        // One window at a time: a video replaces the folder view, and reuses the player that's already open.
        folders.forEach { $0.window?.close() }
        if let p = players.first {
            p.open(url)
            p.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let c = PlayerController()
        c.onClose = { [weak self] closed in self?.players.removeAll { $0 === closed } }
        players.append(c)
        c.open(url)
    }

    func openFolder(_ url: URL) {
        if let existing = folders.first(where: { $0.folder == url }) {
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        players.forEach { $0.window?.close() }
        folders.forEach { $0.window?.close() }
        let f = FolderBrowserController(folder: url) { [weak self] video in self?.open(video) }
        f.onClose = { [weak self] closed in self?.folders.removeAll { $0 === closed } }
        folders.append(f)
        f.showWindow(nil)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a video, or a folder to browse"
        if panel.runModal() == .OK { panel.urls.forEach(open) }
    }

    @objc func openFolderPanel(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Browse"
        if panel.runModal() == .OK, let u = panel.url { openFolder(u) }
    }

    @objc func openRecent(_ sender: NSMenuItem) {
        if let u = sender.representedObject as? URL { open(u) }
    }

    func showWelcome() {
        if welcome == nil {
            let view = WelcomeView(open: { [weak self] in self?.openDocument(nil) },
                                   openFolder: { [weak self] in self?.openFolderPanel(nil) },
                                   openURL: { [weak self] u in self?.open(u) })
            let host = NSHostingController(rootView: view)
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.setContentSize(NSSize(width: 560, height: 380))
            w.center()
            w.isReleasedWhenClosed = false
            welcome = NSWindowController(window: w)
        }
        welcome?.showWindow(nil)
        welcome?.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Menu actions routed to the key player

    private var keyPlayer: PlayerController? {
        players.first { $0.window?.isKeyWindow == true } ?? players.first { $0.window?.isMainWindow == true }
    }

    @objc func menuTogglePlay(_ s: Any?) { keyPlayer?.togglePlay() }
    @objc func menuForward(_ s: Any?) { keyPlayer?.seek(by: 10) }
    @objc func menuBack(_ s: Any?) { keyPlayer?.seek(by: -10) }
    @objc func menuFrameForward(_ s: Any?) { keyPlayer?.frameStep(forward: true) }
    @objc func menuFrameBack(_ s: Any?) { keyPlayer?.frameStep(forward: false) }
    @objc func menuVolumeUp(_ s: Any?) { keyPlayer?.changeVolume(by: 5) }
    @objc func menuVolumeDown(_ s: Any?) { keyPlayer?.changeVolume(by: -5) }
    @objc func menuMute(_ s: Any?) { keyPlayer?.toggleMute() }
    @objc func menuCopyFrame(_ s: Any?) { keyPlayer?.copyFrame() }
    @objc func menuAddSubtitle(_ s: Any?) { keyPlayer?.chooseSubtitleFile() }
    @objc func menuFindSubtitles(_ s: Any?) { keyPlayer?.findSubtitlesOnline() }
    @objc func menuSubEarlier(_ s: Any?) { keyPlayer?.nudgeSubtitles(by: -0.1) }
    @objc func menuSubLater(_ s: Any?) { keyPlayer?.nudgeSubtitles(by: 0.1) }
    @objc func menuSubReset(_ s: Any?) { keyPlayer?.resetSubtitleDelay() }
    @objc func menuPiP(_ s: Any?) { keyPlayer?.togglePiP() }
    @objc func menuSpeedUp(_ s: Any?) { if let p = keyPlayer { p.setRate(min(4, p.model.rate + 0.25)) } }
    @objc func menuSpeedDown(_ s: Any?) { if let p = keyPlayer { p.setRate(max(0.25, p.model.rate - 0.25)) } }
    @objc func menuSpeedReset(_ s: Any?) { keyPlayer?.setRate(1) }
    @objc func menuShowInFinder(_ s: Any?) {
        if let u = keyPlayer?.model.url { NSWorkspace.shared.activateFileViewerSelecting([u]) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let playerOnly: Set<Selector> = [#selector(menuTogglePlay), #selector(menuForward), #selector(menuBack),
            #selector(menuFrameForward), #selector(menuFrameBack), #selector(menuVolumeUp), #selector(menuVolumeDown),
            #selector(menuMute), #selector(menuCopyFrame), #selector(menuAddSubtitle), #selector(menuFindSubtitles), #selector(menuSubEarlier),
            #selector(menuSubLater), #selector(menuSubReset), #selector(menuSpeedUp), #selector(menuSpeedDown),
            #selector(menuSpeedReset), #selector(menuShowInFinder)]
        if let a = item.action, playerOnly.contains(a) { return keyPlayer != nil }
        if item.action == #selector(menuPiP) { return keyPlayer?.model.canPiP == true }
        if item.action == #selector(menuTogglePlay) { item.title = keyPlayer?.model.isPlaying == true ? "Pause" : "Play" }
        return true
    }
}

struct WelcomeView: View {
    let open: () -> Void
    let openFolder: () -> Void
    let openURL: (URL) -> Void
    @State private var dropTarget = false

    var recents: [URL] { Array(NSDocumentController.shared.recentDocumentURLs.prefix(5)) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Image(systemName: "play.rectangle.fill")
                    .font(.system(size: 46, weight: .regular))
                    .foregroundStyle(.linearGradient(colors: [Color(red: 1, green: 0.42, blue: 0.3), Color(red: 0.93, green: 0.2, blue: 0.4)],
                                                     startPoint: .top, endPoint: .bottom))
                Text("Playback").font(.system(size: 26, weight: .bold))
                Text("Drop a video or a folder here").font(.system(size: 13)).foregroundColor(.secondary)
            }
            .padding(.top, 44)
            HStack(spacing: 12) {
                Button("Open File…", action: open).keyboardShortcut("o")
                Button("Browse Folder…", action: openFolder)
            }
            .controlSize(.large)
            .padding(.top, 22)
            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recent").font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary).padding(.leading, 8)
                    ForEach(recents, id: \.self) { u in
                        Button { openURL(u) } label: {
                            HStack {
                                Image(systemName: u.hasDirectoryPath ? "folder" : "film")
                                    .foregroundColor(.secondary).frame(width: 18)
                                Text(u.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Spacer()
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(width: 360)
                .padding(.top, 24)
            }
            Spacer()
        }
        .frame(width: 560, height: 380)
        .background(dropTarget ? Color.accentColor.opacity(0.08) : Color.clear)
        .onDrop(of: [.fileURL], isTargeted: $dropTarget) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { openURL(url) } }
                }
            }
            return true
        }
    }
}
