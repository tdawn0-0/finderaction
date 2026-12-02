import Foundation
import UserNotifications
import FinderActionsCore

/// What the user is asked to approve before Move Here moves anything.
struct MoveHereConfirmation: Sendable, Equatable {
    var sources: [String]
    var destination: String
}

/// Host IPC: receives execute requests from the extension; coordinates snapshot publish.
@MainActor
final class IPCServer {
    private let appState: HostRuntimeState
    var onSnapshotNeeded: (() -> Void)?
    var onConfigurationChanged: (() -> Void)?
    private nonisolated(unsafe) var executeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var snapshotRequestObserver: NSObjectProtocol?
    private nonisolated(unsafe) var configurationObserver: NSObjectProtocol?
    /// Ignore duplicate requestIds (e.g. launch-and-retry posts both landing).
    private let requestDedupe = RequestIdDedupe(windowSeconds: 5)

    typealias Validator = @Sendable (ExecuteRequest, ActionManifest) -> Result<ActionDefinition, ExecuteRejection>
    typealias Execution = @Sendable (ExecuteRequest, ActionManifest) -> ExecResult
    typealias MoveConfirmer = @MainActor (MoveHereConfirmation) async -> Bool
    private let validate: Validator
    private let execute: Execution
    private let confirmMove: MoveConfirmer?

    /// - Parameter confirmMove: asked before Move Here moves files. Distributed
    ///   notifications are unauthenticated (ADR 0001), so production must pass a
    ///   confirmer; `nil` means "never prompt" and exists only for tests.
    init(appState: HostRuntimeState,
         validate: @escaping Validator = { ExecuteRequestValidator.validate($0, manifest: $1) },
         execute: Execution? = nil,
         confirmMove: MoveConfirmer? = nil) {
        self.appState = appState
        self.validate = validate
        self.confirmMove = confirmMove
        let executor = appState.executor
        self.execute = execute ?? { executor.execute(request: $0, manifest: $1) }
    }

    func start() {
        let center = DistributedNotificationCenter.default()
        executeObserver = center.addObserver(
            forName: Notification.Name(IPCConstants.executeNotification),
            object: nil,
            queue: nil
        ) { [weak self] note in
            let json = (note.object as? String) ?? (note.userInfo?["json"] as? String)
            Task { @MainActor in
                guard let self, let json else { return }
                self.processJSON(json)
            }
        }
        snapshotRequestObserver = center.addObserver(
            forName: Notification.Name(IPCConstants.snapshotRequestNotification),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onSnapshotNeeded?()
            }
        }
        configurationObserver = center.addObserver(
            forName: Notification.Name(IPCConstants.configurationChangedNotification),
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onConfigurationChanged?()
            }
        }
    }

    deinit {
        if let executeObserver {
            DistributedNotificationCenter.default().removeObserver(executeObserver)
        }
        if let snapshotRequestObserver {
            DistributedNotificationCenter.default().removeObserver(snapshotRequestObserver)
        }
        if let configurationObserver {
            DistributedNotificationCenter.default().removeObserver(configurationObserver)
        }
    }

    func processJSON(_ json: String) {
        let request: ExecuteRequest
        do {
            request = try JSONCoding.decode(ExecuteRequest.self, from: json)
        } catch {
            appState.recordLog(ExecLogEntry(
                actionId: "?",
                success: false,
                summary: "Bad execute payload: \(error.localizedDescription)",
                paths: []
            ))
            return
        }
        guard requestDedupe.accept(request.requestId) else { return }

        let manifest = appState.effectiveManifest
        let actionName = manifest.actions.first { $0.id == request.actionId }?.name ?? request.actionId
        guard appState.beginExecution(request: request, actionName: actionName) else {
            let summary = String(localized: "Too many actions are running. Wait for a task to finish, then try again.")
            appState.recordLog(ExecLogEntry(actionId: request.actionId, success: false,
                summary: summary, paths: request.paths, actionName: actionName,
                durationSeconds: 0, source: .finder))
            notify(result: ExecResult(success: false, summary: summary), actionId: request.actionId, actionName: actionName)
            return
        }
        let validate = self.validate
        let execute = self.execute
        Task.detached(priority: .userInitiated) { [weak self] in
            let action: ActionDefinition
            switch validate(request, manifest) {
            case .failure(let rejection):
                await self?.reject(request: request, rejection: rejection)
                return
            case .success(let validated):
                action = validated
            }
            if action.id == CutActions.moveHereActionId {
                guard let self else { return }
                guard await self.approveMove(request: request) else {
                    await self.cancel(request: request)
                    return
                }
            }
            let result = execute(request, manifest)
            await self?.finish(request: request, result: result)
        }
    }

    /// True when Move Here may proceed: prompting is off, or the user approved and
    /// the queue did not change while the prompt was open.
    private func approveMove(request: ExecuteRequest) async -> Bool {
        guard appState.confirmMoveHere, let confirmMove else { return true }
        let sources = appState.cutBuffer.items
        guard !sources.isEmpty else { return true } // the executor reports "Cut queue is empty"
        let destination = request.paths.first ?? request.containerPath ?? ""
        let approved = await confirmMove(MoveHereConfirmation(sources: sources, destination: destination))
        // A Cut that lands while the prompt is open must not be moved under the old approval.
        return approved && appState.cutBuffer.items == sources
    }

    private func cancel(request: ExecuteRequest) {
        let run = appState.endExecution(requestID: request.requestId)
        appState.recordLog(ExecLogEntry(actionId: request.actionId, success: false,
            summary: String(localized: "Move Here cancelled"), paths: request.paths, actionName: run?.actionName,
            durationSeconds: run.map { max(0, Date().timeIntervalSince($0.startedAt)) }, source: .finder))
    }

    private func reject(request: ExecuteRequest, rejection: ExecuteRejection) {
        let run = appState.endExecution(requestID: request.requestId)
        appState.recordLog(ExecLogEntry(actionId: request.actionId, success: false,
            summary: rejection.summary, paths: request.paths, actionName: run?.actionName,
            durationSeconds: run.map { max(0, Date().timeIntervalSince($0.startedAt)) }, source: .finder))
        notify(result: ExecResult(success: false, summary: rejection.summary), actionId: request.actionId,
               actionName: run?.actionName ?? request.actionId)
    }

    private func finish(request: ExecuteRequest, result: ExecResult) {
        let run = appState.endExecution(requestID: request.requestId)
        appState.recordLog(ExecLogEntry(
            actionId: request.actionId,
            success: result.success,
            summary: result.summary,
            paths: request.paths,
            stderrTail: OutputTail.tail(result.stderr),
            actionName: run?.actionName,
            durationSeconds: run.map { max(0, Date().timeIntervalSince($0.startedAt)) }, source: .finder
        ))
        notify(result: result, actionId: request.actionId, actionName: run?.actionName ?? request.actionId)
        // The cut queue changed what the Finder menu should offer.
        if CutActions.isCutAction(request.actionId) { onSnapshotNeeded?() }
    }

    private func notify(result: ExecResult, actionId: String, actionName: String) {
        guard appState.notificationsEnabled && appState.notificationMode.shouldNotify(success: result.success) else { return }
        let title = result.success ? "FinderAction" : String(localized: "FinderAction failed")
        let body = "\(actionName): \(result.summary)"
        let playFailureSound = !result.success

        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }

            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = playFailureSound ? .default : nil
            content.userInfo = ["actionID": actionId, "destination": "logs"]
            let request = UNNotificationRequest(
                identifier: UUID().uuidString,
                content: content,
                trigger: nil
            )
            try? await center.add(request)
        }
    }
}

enum SnapshotPublisher {
    /// Publish menu snapshot via DistributedNotification (chunk if needed).
    static func publish(_ snapshot: MenuSnapshot) {
        guard let json = try? JSONCoding.encodeToString(snapshot) else { return }

        let center = DistributedNotificationCenter.default()
        let maxChunk = 40_000
        if json.utf8.count <= maxChunk {
            center.postNotificationName(
                Notification.Name(IPCConstants.snapshotNotification),
                object: json,
                userInfo: ["complete": true],
                deliverImmediately: true
            )
            return
        }

        guard let chunks = SnapshotTransport.chunks(json) else {
            NSLog("FinderAction snapshot exceeds supported transport budget")
            return
        }
        let batchId = UUID().uuidString
        for (i, part) in chunks.enumerated() {
            center.postNotificationName(
                Notification.Name(IPCConstants.snapshotNotification),
                object: part,
                userInfo: [
                    "batchId": batchId,
                    "index": i,
                    "total": chunks.count,
                    "complete": i == chunks.count - 1,
                ] as [String: Any],
                deliverImmediately: true
            )
        }
    }

}
