//
//  AssistantBackground.swift
//  Relay
//
//  UIKit background time covers ordinary turns and snapshots. Only an explicit
//  opt-in requests the iOS 26 continued-processing task with its system UI.
//  On macOS, a ProcessInfo activity keeps App Nap from throttling a turn.
//  Both platforms flush pending conversation writes before releasing a lease.
//

import Foundation
#if canImport(UIKit)
import BackgroundTasks
import UIKit
#endif

enum AssistantBackgroundMode: String, Sendable {
    case standard
    case continued
    case hidden
}

enum AssistantBackgroundWork {
    case turn
    case continuedTurn(title: String)
    case snapshot

    // Keep conversation content out of diagnostic task names.
    var name: String {
        switch self {
        case .turn: return "Assistant.Turn"
        case .continuedTurn: return "Assistant.ContinuedTurn"
        case .snapshot: return "Assistant.Snapshot"
        }
    }
}

/// An active background execution lease.
struct AssistantBackgroundLease: Hashable, Sendable {
    let id: Int
}

/// Platform abstraction for acquiring and releasing finite background execution time.
@MainActor
protocol AssistantBackgroundTasks: AnyObject {
    /// Requests a background lease. `expired` runs synchronously on the main actor
    /// just before the system reclaims the background window; the lease must be ended
    /// before `expired` returns.
    func begin(_ work: AssistantBackgroundWork, expired: @escaping @MainActor (AssistantBackgroundLease) -> Void) -> AssistantBackgroundLease?
    /// Releases a lease. Each lease is ended at most once.
    func end(_ lease: AssistantBackgroundLease)
    func end(_ lease: AssistantBackgroundLease, success: Bool)
    func reportProgress(for lease: AssistantBackgroundLease)
    func showFallback(for lease: AssistantBackgroundLease, _ show: @escaping @MainActor () -> Void)
    func updateStatus(_ status: String, for lease: AssistantBackgroundLease)
    func didBecomeActive(_ lease: AssistantBackgroundLease)
}

extension AssistantBackgroundTasks {
    func end(_ lease: AssistantBackgroundLease, success: Bool) { end(lease) }
    func reportProgress(for lease: AssistantBackgroundLease) {}
    func showFallback(for lease: AssistantBackgroundLease, _ show: @escaping @MainActor () -> Void) {}
    func updateStatus(_ status: String, for lease: AssistantBackgroundLease) {}
    func didBecomeActive(_ lease: AssistantBackgroundLease) {}
}

#if canImport(UIKit)
@MainActor
final class AssistantSystemBackgroundTasks: AssistantBackgroundTasks {
    @MainActor
    private final class Execution {
        let expired: @MainActor (AssistantBackgroundLease) -> Void
        var legacyTask = UIBackgroundTaskIdentifier.invalid
        var requestIdentifier: String?
        var continuedTask: BGTask?
        var fallback: (@MainActor () -> Void)?
        var awaitingForeground = false
        var title = ""
        var status = "正在连接模型"
        var completedUnits: Int64 = 0
        var lastProgressTime: TimeInterval = -.infinity

        init(expired: @escaping @MainActor (AssistantBackgroundLease) -> Void) {
            self.expired = expired
        }

        func endLegacyTask() {
            guard legacyTask != .invalid else { return }
            let task = legacyTask
            legacyTask = .invalid
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    private var held: [AssistantBackgroundLease: Execution] = [:]
    private var nextID = 1
    private static let totalProgressUnits: Int64 = 10_000

    func begin(_ work: AssistantBackgroundWork, expired: @escaping @MainActor (AssistantBackgroundLease) -> Void) -> AssistantBackgroundLease? {
        let lease = AssistantBackgroundLease(id: nextID)
        nextID += 1
        let execution = Execution(expired: expired)
        held[lease] = execution
        execution.legacyTask = UIApplication.shared.beginBackgroundTask(withName: work.name) { [weak self] in
            MainActor.assumeIsolated {
                guard execution.legacyTask != .invalid else { return }
                if let self {
                    self.expire(lease)
                } else {
                    execution.endLegacyTask()
                }
            }
        }
        // An approval starts a new segment when the person resumes the turn.
        if #available(iOS 26.0, *), case .continuedTurn(let title) = work {
            execution.title = title
            execution.awaitingForeground = true
            didBecomeActive(lease)
        }
        guard execution.legacyTask != .invalid || execution.requestIdentifier != nil else {
            held.removeValue(forKey: lease)
            return nil
        }
        return lease
    }

    func didBecomeActive(_ lease: AssistantBackgroundLease) {
        guard #available(iOS 26.0, *), let execution = held[lease], execution.awaitingForeground,
              UIApplication.shared.applicationState == .active else { return }
        execution.awaitingForeground = false
        beginContinuedTask(for: lease, execution: execution)
        if execution.requestIdentifier == nil {
            execution.fallback?()
            execution.fallback = nil
        }
    }

    @available(iOS 26.0, *)
    private func beginContinuedTask(for lease: AssistantBackgroundLease, execution: Execution) {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let identifier = "\(bundleID).assistant-turn.\(UUID().uuidString)"
        let scheduler = BGTaskScheduler.shared
        let registered = scheduler.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.didStartContinuedTask(task, for: lease)
            }
        }
        guard registered else {
            appLog(.warning, category: .viewModel, "[assistant] continued background task registration failed; using UIKit background time")
            return
        }
        execution.requestIdentifier = identifier
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: execution.title, subtitle: execution.status)
        // The live turn already runs in the app. Do not leave behind a queued job
        // that could be delivered after the turn has ended.
        request.strategy = .fail
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            Task.detached { [weak self] in
                do {
                    try await BGTaskScheduler.shared.submitTaskRequest(request)
                    if let self {
                        await self.didSubmitContinuedTask(identifier, for: lease)
                    } else {
                        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
                    }
                } catch {
                    await self?.didFailSubmission(error, for: lease)
                }
            }
            return
        }
        #endif
        do {
            try scheduler.submit(request)
        } catch {
            didFailSubmission(error, for: lease)
        }
    }

    private func didSubmitContinuedTask(_ identifier: String, for lease: AssistantBackgroundLease) {
        // The asynchronous submit can finish after cancellation has already run.
        if held[lease]?.requestIdentifier != identifier {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
    }

    private func didFailSubmission(_ error: Error, for lease: AssistantBackgroundLease) {
        guard let execution = held[lease], execution.continuedTask == nil else { return }
        execution.requestIdentifier = nil
        execution.fallback?()
        execution.fallback = nil
        let error = error as NSError
        appLog(.warning, category: .viewModel, "[assistant] continued background task rejected (\(error.domain):\(error.code)); using UIKit background time")
    }

    @available(iOS 26.0, *)
    private func didStartContinuedTask(_ task: BGContinuedProcessingTask, for lease: AssistantBackgroundLease) {
        guard let execution = held[lease], execution.requestIdentifier == task.identifier else {
            task.setTaskCompleted(success: false)
            return
        }
        execution.continuedTask = task
        execution.fallback = nil
        task.updateTitle(execution.title, subtitle: execution.status)
        task.expirationHandler = { [weak self, weak task] in
            let finish = { @MainActor in
                if let self {
                    self.expire(lease)
                } else {
                    task?.setTaskCompleted(success: false)
                }
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated { finish() }
            } else {
                DispatchQueue.main.sync { finish() }
            }
        }
        task.progress.totalUnitCount = Self.totalProgressUnits
        task.progress.completedUnitCount = execution.completedUnits
        execution.endLegacyTask()
        appLog(.info, category: .viewModel, "[assistant] continued background task started")
    }

    func showFallback(for lease: AssistantBackgroundLease, _ show: @escaping @MainActor () -> Void) {
        guard let execution = held[lease], execution.requestIdentifier != nil || execution.awaitingForeground else {
            show()
            return
        }
        if execution.continuedTask == nil { execution.fallback = show }
    }

    func updateStatus(_ status: String, for lease: AssistantBackgroundLease) {
        guard #available(iOS 26.0, *), let execution = held[lease], execution.status != status else { return }
        execution.status = status
        (execution.continuedTask as? BGContinuedProcessingTask)?.updateTitle(execution.title, subtitle: status)
    }

    func reportProgress(for lease: AssistantBackgroundLease) {
        guard #available(iOS 26.0, *), let execution = held[lease], execution.requestIdentifier != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - execution.lastProgressTime >= 0.2 else { return }
        execution.lastProgressTime = now
        // The stream has no known length. Report work as it arrives, reserving
        // the end of the scale for the actual completion of the turn.
        let limit = Self.totalProgressUnits - 100
        let remaining = limit - execution.completedUnits
        guard remaining > 0 else { return }
        execution.completedUnits += max(1, remaining / 100)
        (execution.continuedTask as? BGContinuedProcessingTask)?.progress.completedUnitCount = execution.completedUnits
    }

    private func expire(_ lease: AssistantBackgroundLease) {
        guard let execution = held[lease] else { return }
        execution.expired(lease)
        end(lease, success: false)
    }

    func end(_ lease: AssistantBackgroundLease) {
        end(lease, success: true)
    }

    func end(_ lease: AssistantBackgroundLease, success: Bool) {
        guard let execution = held.removeValue(forKey: lease) else { return }
        if let task = execution.continuedTask {
            if #available(iOS 26.0, *), success, let continued = task as? BGContinuedProcessingTask {
                continued.progress.completedUnitCount = Self.totalProgressUnits
            }
            task.setTaskCompleted(success: success)
        } else if let identifier = execution.requestIdentifier {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
        execution.endLegacyTask()
    }
}
#elseif os(macOS)
/// Production macOS implementation backed by `ProcessInfo.beginActivity` to prevent App Nap.
@MainActor
final class AssistantSystemBackgroundTasks: AssistantBackgroundTasks {
    private var held: [Int: NSObjectProtocol] = [:]
    private var nextID = 1

    func begin(_ work: AssistantBackgroundWork, expired: @escaping @MainActor (AssistantBackgroundLease) -> Void) -> AssistantBackgroundLease? {
        let token = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: work.name)
        let id = nextID
        nextID += 1
        held[id] = token
        return AssistantBackgroundLease(id: id)
    }

    func end(_ lease: AssistantBackgroundLease) {
        guard let token = held.removeValue(forKey: lease.id) else { return }
        ProcessInfo.processInfo.endActivity(token)
    }
}
#endif

/// Coordinates active-turn and background-snapshot leases against persistence flushes.
@MainActor
final class AssistantLeaseKeeper {
    private let background: AssistantBackgroundTasks?
    private let flushAsync: @MainActor () async -> Void
    private let flushSync: @MainActor () -> Void
    private let stopTurn: @MainActor () -> Void
    private var turnLease: AssistantBackgroundLease?
    private var leases = Set<AssistantBackgroundLease>()

    init(background: AssistantBackgroundTasks?,
         flushAsync: @escaping @MainActor () async -> Void,
         flushSync: @escaping @MainActor () -> Void,
         stopTurn: @escaping @MainActor () -> Void) {
        self.background = background
        self.flushAsync = flushAsync
        self.flushSync = flushSync
        self.stopTurn = stopTurn
    }

    convenience init(background: AssistantBackgroundTasks?,
                     store: AssistantConversationStore,
                     stopTurn: @escaping @MainActor () -> Void) {
        self.init(
            background: background,
            flushAsync: { await store.flush() },
            flushSync: { store.flushNow() },
            stopTurn: stopTurn
        )
    }

    /// Number of leases currently held (for diagnostics and tests).
    var activeLeaseCount: Int { leases.count }

    /// Acquires a lease while work is running, and waits for disk writes to land before releasing.
    func turnActivity(_ running: Bool, success: Bool = true, mode: AssistantBackgroundMode = .standard,
                      title: String = "新对话",
                      showActivity: (@MainActor () -> Void)? = nil) {
        if running {
            guard turnLease == nil else { return }
            // iOS controls presentation of the continued task, including expansion.
            // A regular ActivityKit card can be updated without sending an alert.
            turnLease = begin(mode == .continued ? .continuedTurn(title: title) : .turn)
            guard mode != .hidden, let showActivity else { return }
            guard mode == .continued, let lease = turnLease, let background else {
                showActivity()
                return
            }
            background.showFallback(for: lease) { [weak self] in
                guard self?.turnLease == lease else { return }
                showActivity()
            }
        } else if let lease = turnLease {
            turnLease = nil
            endAfterFlush(lease, success: success)
        }
    }

    var holdsTurn: Bool { turnLease != nil }

    func didBecomeActive() {
        guard let turnLease else { return }
        background?.didBecomeActive(turnLease)
    }

    func updateStatus(_ status: String) {
        guard let turnLease else { return }
        background?.updateStatus(status, for: turnLease)
    }

    func reportTurnProgress() {
        guard let turnLease else { return }
        background?.reportProgress(for: turnLease)
    }

    /// Holds a short lease so a background-entry snapshot finishes writing to disk.
    func holdForSnapshot() {
        guard let lease = begin(.snapshot) else { return }
        endAfterFlush(lease)
    }

    /// A late snapshot or completion lease must not interrupt a newer turn.
    private func expired(_ lease: AssistantBackgroundLease) {
        guard leases.contains(lease) else { return }
        if turnLease == lease {
            turnLease = nil
            stopTurn()
        }
        flushSync()
        end(lease, success: false)
    }

    private func begin(_ work: AssistantBackgroundWork) -> AssistantBackgroundLease? {
        guard let background else { return nil }
        guard let lease = background.begin(work, expired: { [weak self] in self?.expired($0) }) else {
            return nil
        }
        leases.insert(lease)
        return lease
    }

    private func endAfterFlush(_ lease: AssistantBackgroundLease, success: Bool = true) {
        Task { @MainActor [self] in
            await flushAsync()
            end(lease, success: success)
        }
    }

    private func end(_ lease: AssistantBackgroundLease, success: Bool) {
        guard leases.remove(lease) != nil else { return }
        background?.end(lease, success: success)
    }
}
