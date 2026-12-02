import Testing
import Foundation
import FinderActionsCore

@Suite("Services entry selection")
struct ServiceSelectionTests {
    private let snapshot = MenuSnapshot(items: [
        MenuSnapshotItem(actionId: "any", title: "Any"),
        MenuSnapshotItem(actionId: "folders-only", title: "Folders", showWhen: .foldersOnly),
    ])

    @Test func offersOnlyActionsMatchingTheSelection() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("svc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.txt")
        try Data().write(to: file)

        #expect(ServiceSelection.items(from: snapshot, paths: [file.path]).map(\.actionId) == ["any"])
        #expect(ServiceSelection.items(from: snapshot, paths: [dir.path]).map(\.actionId) == ["any", "folders-only"])
    }

    @Test func requestUsesParentFolderAsContainer() {
        let request = ServiceSelection.request(actionId: "any", paths: ["/Users/x/Documents/a.txt", "/Users/x/Documents/b.txt"])
        #expect(request.containerPath == "/Users/x/Documents")
        #expect(request.menuKind == .contextualMenuForItems)
        #expect(request.paths.count == 2)
    }
}
