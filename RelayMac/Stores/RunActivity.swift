//
//  RunActivity.swift
//  RelayMac
//
//  What the sidebar's activity card shows: the run going on now (and its place
//  in a batch), then a short result once everything finished. `AppServices.run`
//  and single-script runs report here; the card reads the live record from
//  `RunHistory`.
//

import Foundation
import SwiftUI

@MainActor
final class RunActivity: ObservableObject {
    static let shared = RunActivity()

    struct Batch: Equatable {
        var names: [String]
        /// Index of the app running now.
        var index: Int = 0
        var finished = false
        var failures = 0
        /// The run to open from 查看日志: the failure if there was one, else the last run.
        var recordID: UUID?
        var failureSummary: String?
        var startedAt = Date()
    }

    @Published private(set) var batch: Batch?
    private var hideTask: Task<Void, Never>?

    func start(names: [String]) {
        hideTask?.cancel()
        batch = Batch(names: names)
    }

    /// Adds apps queued while a batch is running.
    func append(names: [String]) {
        guard var current = batch, !current.finished else {
            start(names: names)
            return
        }
        current.names.append(contentsOf: names)
        batch = current
    }

    func advance(after record: RunRecord?) {
        guard var current = batch else { return }
        if let record {
            if record.failed {
                current.failures += 1
                if current.failureSummary == nil {
                    current.recordID = record.id
                    current.failureSummary = record.failureSummary ?? "运行失败"
                }
            } else if current.failures == 0 {
                current.recordID = record.id
            }
        }
        if current.index + 1 < current.names.count {
            current.index += 1
        } else {
            current.finished = true
            scheduleHide()
        }
        batch = current
    }

    func dismiss() {
        hideTask?.cancel()
        batch = nil
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, self?.batch?.finished == true else { return }
            withAnimation(.easeOut(duration: 0.2)) { self?.batch = nil }
        }
    }
}
