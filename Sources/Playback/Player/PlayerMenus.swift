import AppKit
import PlaybackCore

/// Native pop-up menus for the bar's buttons. Real NSMenus open instantly and never fight the
/// overlay for clicks (the SwiftUI menus did).
enum PlayerMenus {
    static func make(_ kind: MenuKind, model: PlayerModel, actions: PlayerActions) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        switch kind {
        case .speed:
            m.addItem(header("Speed"))
            for r in [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0] {
                m.addItem(item(r == 1 ? "Normal" : "\(r.formatted())×", on: model.rate == r) { actions.setRate(r) })
            }
        case .audio:
            m.addItem(header("Audio"))
            if model.audioTracks.isEmpty { m.addItem(disabled("No audio tracks")) }
            for t in model.audioTracks {
                m.addItem(item(t.label, on: model.audioID == t.id) { actions.selectAudio(t.id) })
            }
        case .subtitles:
            m.addItem(header("Subtitles"))
            m.addItem(item("Off", on: model.subtitleID == nil) { actions.selectSubtitle(nil) })
            for t in model.subtitleTracks {
                m.addItem(item(t.label, on: model.subtitleID == t.id) { actions.selectSubtitle(t.id) })
            }
            if model.subtitleTracks.isEmpty { m.addItem(disabled("None in this video")) }
            m.addItem(.separator())
            m.addItem(item("Find Subtitles Online…") { actions.findSubtitlesOnline() })
            m.addItem(item("Add Subtitle File…") { actions.chooseSubtitleFile() })
            m.addItem(.separator())
            m.addItem(submenu("Timing", [
                item("Show 0.1 s Earlier", key: "[") { actions.nudgeSubtitles(by: -0.1) },
                item("Show 0.1 s Later", key: "]") { actions.nudgeSubtitles(by: 0.1) },
                item("Reset Timing", key: "\\") { actions.resetSubtitleDelay() },
            ]))
            m.addItem(submenu("Size", [("Small", 0.8), ("Medium", 1.0), ("Large", 1.25), ("Extra Large", 1.5)].map { name, s in
                item(name, on: model.subtitleScale == s) { actions.setSubtitleScale(s) }
            }))
            m.addItem(submenu("Position", [("Bottom", 100.0), ("Higher", 90.0), ("Top", 12.0)].map { name, p in
                item(name, on: model.subtitlePosition == p) { actions.setSubtitlePosition(p) }
            }))
        case .episodes:
            m.addItem(header(model.url?.deletingLastPathComponent().lastPathComponent ?? "Up Next"))
            for u in model.playlist {
                let name = u.deletingPathExtension().lastPathComponent
                let watched = ResumeStore.isWatched(u) && u != model.url
                let i = item(name, on: u == model.url) { actions.play(u) }
                if watched { i.attributedTitle = NSAttributedString(string: name, attributes: [.foregroundColor: NSColor.secondaryLabelColor]) }
                m.addItem(i)
            }
        }
        return m
    }

    private final class Item: NSMenuItem {
        var handler: (() -> Void)?
        @objc func fire() { handler?() }
    }

    private static func item(_ title: String, on: Bool = false, key: String = "", _ action: @escaping () -> Void) -> NSMenuItem {
        let i = Item(title: title, action: #selector(Item.fire), keyEquivalent: "")
        i.target = i
        i.handler = action
        i.state = on ? .on : .off
        if !key.isEmpty { i.keyEquivalent = key; i.keyEquivalentModifierMask = [] }
        return i
    }
    private static func header(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) { return NSMenuItem.sectionHeader(title: title) }
        return disabled(title)
    }
    private static func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }
    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        items.forEach(sub.addItem)
        i.submenu = sub
        return i
    }
}
