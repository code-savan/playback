import AppKit

enum MainMenu {
    static func build(target: AppDelegate) -> NSMenu {
        let main = NSMenu()

        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command], target t: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = t
            return i
        }
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            i.submenu = m
            return i
        }

        // App
        main.addItem(submenu("Playback", [
            item("About Playback", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item("Hide Playback", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:)), ""),
            .separator(),
            item("Quit Playback", #selector(NSApplication.terminate(_:)), "q"),
        ]))

        // File
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let recentMenu = NSMenu(title: "Open Recent")
        recentMenu.perform(NSSelectorFromString("_setMenuName:"), with: "NSRecentDocumentsMenu")
        recentMenu.addItem(item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:)), ""))
        recent.submenu = recentMenu
        main.addItem(submenu("File", [
            item("Open…", #selector(AppDelegate.openDocument(_:)), "o", target: target),
            item("Browse Folder…", #selector(AppDelegate.openFolderPanel(_:)), "o", [.command, .shift], target: target),
            recent,
            .separator(),
            item("Show in Finder", #selector(AppDelegate.menuShowInFinder(_:)), "r", target: target),
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ]))

        // Edit
        main.addItem(submenu("Edit", [
            item("Copy Frame", #selector(AppDelegate.menuCopyFrame(_:)), "c", [.command, .shift], target: target),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ]))

        // Playback
        main.addItem(submenu("Controls", [
            item("Play", #selector(AppDelegate.menuTogglePlay(_:)), "", [], target: target),
            .separator(),
            item("Forward 10 Seconds", #selector(AppDelegate.menuForward(_:)), "l", [], target: target),
            item("Back 10 Seconds", #selector(AppDelegate.menuBack(_:)), "j", [], target: target),
            item("Next Frame", #selector(AppDelegate.menuFrameForward(_:)), ".", [], target: target),
            item("Previous Frame", #selector(AppDelegate.menuFrameBack(_:)), ",", [], target: target),
            .separator(),
            item("Faster", #selector(AppDelegate.menuSpeedUp(_:)), "=", [.command], target: target),
            item("Slower", #selector(AppDelegate.menuSpeedDown(_:)), "-", [.command], target: target),
            item("Normal Speed", #selector(AppDelegate.menuSpeedReset(_:)), "0", [.command], target: target),
            .separator(),
            item("Volume Up", #selector(AppDelegate.menuVolumeUp(_:)), "\u{F700}", [.command], target: target),
            item("Volume Down", #selector(AppDelegate.menuVolumeDown(_:)), "\u{F701}", [.command], target: target),
            item("Mute", #selector(AppDelegate.menuMute(_:)), "m", [], target: target),
        ]))

        // Subtitles
        main.addItem(submenu("Subtitles", [
            item("Find Subtitles Online…", #selector(AppDelegate.menuFindSubtitles(_:)), "f", [.command, .shift], target: target),
            item("Add Subtitle File…", #selector(AppDelegate.menuAddSubtitle(_:)), "s", [.command, .shift], target: target),
            .separator(),
            item("Show 0.1 s Earlier", #selector(AppDelegate.menuSubEarlier(_:)), "[", [], target: target),
            item("Show 0.1 s Later", #selector(AppDelegate.menuSubLater(_:)), "]", [], target: target),
            item("Reset Timing", #selector(AppDelegate.menuSubReset(_:)), "\\", [], target: target),
        ]))

        // View
        main.addItem(submenu("View", [
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
            item("Picture in Picture", #selector(AppDelegate.menuPiP(_:)), "p", [.command, .shift], target: target),
        ]))

        // Window
        let windowMenu = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:)), ""),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), ""),
        ])
        NSApp.windowsMenu = windowMenu.submenu
        main.addItem(windowMenu)
        return main
    }
}
