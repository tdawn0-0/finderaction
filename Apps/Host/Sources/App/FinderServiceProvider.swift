import AppKit
import FinderActionsCore

/// Pure part of the Services entry: turns the files Finder hands over into the
/// actions to offer and the request to send for a chosen one.
enum ServiceSelection {
    /// Items to offer for `paths`, filtered exactly like the Finder Sync menu.
    static func items(from snapshot: MenuSnapshot, paths: [String]) -> [MenuSnapshotItem] {
        let isDirectory = paths.map { path -> Bool in
            var flag: ObjCBool = false
            FileManager.default.fileExists(atPath: path, isDirectory: &flag)
            return flag.boolValue
        }
        let context = SelectionContext(paths: paths, isDirectory: isDirectory, menuKind: .contextualMenuForItems)
        return SnapshotBuilder.filter(snapshot, context: context).items
    }

    static func request(actionId: String, paths: [String]) -> ExecuteRequest {
        let container = paths.first.map { ($0 as NSString).deletingLastPathComponent }
        return ExecuteRequest(actionId: actionId, paths: paths, containerPath: container, menuKind: .contextualMenuForItems)
    }
}

/// macOS Services entry ("FinderAction", declared in Info.plist `NSServices`).
///
/// Finder never calls Finder Sync extensions inside iCloud-synced folders such as
/// ~/Documents (macOS limitation), so there the actions would be unreachable.
/// Services work everywhere: Finder lists "FinderAction" under Services in the
/// context menu, and this provider pops up the same actions at the pointer.
@MainActor
final class FinderServiceProvider: NSObject {
    private let snapshot: () -> MenuSnapshot
    private let run: (ExecuteRequest) -> Void
    private var paths: [String] = []

    init(snapshot: @escaping () -> MenuSnapshot, run: @escaping (ExecuteRequest) -> Void) {
        self.snapshot = snapshot
        self.run = run
    }

    /// `NSMessage` target: `showActions:userData:error:`.
    @objc func showActions(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        let legacy = pasteboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] ?? []
        let selected = urls.isEmpty ? legacy : urls.map(\.path)
        guard !selected.isEmpty else {
            error.pointee = "No files were provided." as NSString
            return
        }
        // Leave the Services call first; the menu tracks its own event loop.
        DispatchQueue.main.async { [weak self] in self?.popUpMenu(for: selected) }
    }

    private func popUpMenu(for selected: [String]) {
        let items = ServiceSelection.items(from: snapshot(), paths: selected)
        let menu = NSMenu(title: "FinderAction")
        menu.autoenablesItems = false
        if items.isEmpty {
            let empty = NSMenuItem(title: String(localized: "No actions available for this selection"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            paths = selected
            populate(menu, with: items)
        }
        NSApp.activate()
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func populate(_ menu: NSMenu, with items: [MenuSnapshotItem]) {
        var groups: [String: [MenuSnapshotItem]] = [:]
        var groupOrder: [String] = []
        for item in items {
            if item.isSeparator { menu.addItem(.separator()); continue }
            if let group = item.group, !group.isEmpty {
                if groups[group] == nil { groupOrder.append(group) }
                groups[group, default: []].append(item)
            } else {
                menu.addItem(makeItem(item))
            }
        }
        for group in groupOrder {
            let submenu = NSMenu(title: group)
            submenu.autoenablesItems = false
            groups[group]?.forEach { submenu.addItem(makeItem($0)) }
            let parent = NSMenuItem(title: group, action: nil, keyEquivalent: "")
            parent.submenu = submenu
            menu.addItem(parent)
        }
    }

    private func makeItem(_ item: MenuSnapshotItem) -> NSMenuItem {
        let title = item.subtitle.flatMap { $0.isEmpty ? nil : "\(item.title) — \($0)" } ?? item.title
        let menuItem = NSMenuItem(title: title, action: #selector(chose(_:)), keyEquivalent: "")
        menuItem.target = self
        menuItem.representedObject = item.actionId
        menuItem.isEnabled = item.enabled
        if let symbol = item.sfSymbol {
            menuItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        return menuItem
    }

    @objc private func chose(_ sender: NSMenuItem) {
        guard let actionId = sender.representedObject as? String else { return }
        run(ServiceSelection.request(actionId: actionId, paths: paths))
    }
}
