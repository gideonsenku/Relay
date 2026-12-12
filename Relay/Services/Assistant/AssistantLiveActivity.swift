import ActivityKit
import Foundation

struct AssistantActivityPushConfiguration: Equatable {
    let origin: URL
    let token: String

    init?(origin: String, token: String) {
        let value = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              components.host?.isEmpty == false,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              let url = components.url, !token.isEmpty,
              !token.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains) else { return nil }
        self.origin = url
        self.token = token
    }
}

@MainActor
final class AssistantLiveActivity {
    static let shared = AssistantLiveActivity()

    @available(iOS 16.2, *)
    private final class Session {
        let activity: Activity<AssistantActivityAttributes>
        var tokenObserver: Task<Void, Never>?
        var activityOperation: Task<Void, Never>?
        var registrationOperation: Task<Void, Never>?
        var response: (id: String, push: AssistantActivityPushConfiguration)?
        var binding: Registration?
        var lastRegistered: Registration?
        var ending = false

        init(_ activity: Activity<AssistantActivityAttributes>) {
            self.activity = activity
        }
    }

    // Keep the iOS 15 app compatible while the stored objects require ActivityKit.
    private var sessions: [UUID: AnyObject] = [:]

    private init() {}

    func endOrphans(keeping turnIDs: Set<UUID>) {
        guard #available(iOS 16.2, *) else { return }
        for activity in Activity<AssistantActivityAttributes>.activities
        where !turnIDs.contains(activity.attributes.turnID) {
            if let session = sessions[activity.attributes.turnID] as? Session {
                finish(session, phase: nil)
            } else {
                Task { await activity.end(nil, dismissalPolicy: .immediate) }
            }
        }
    }

    func hasActivity(turnID: UUID) -> Bool {
        guard #available(iOS 16.2, *) else { return false }
        return session(for: turnID)?.ending == false
    }

    func start(conversationID: UUID, turnID: UUID, title: String, status: AssistantActivityStatus,
               push: AssistantActivityPushConfiguration? = nil) {
        guard #available(iOS 16.2, *), session(for: turnID) == nil,
              ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = AssistantActivityAttributes(conversationID: conversationID, turnID: turnID,
                                                     startedAt: Date(), conversationTitle: title)
        let initial = content(status)
        if push != nil, let activity = try? Activity.request(attributes: attributes, content: initial, pushType: .token) {
            sessions[turnID] = Session(activity)
        } else if let activity = try? Activity.request(attributes: attributes, content: initial) {
            sessions[turnID] = Session(activity)
        } else {
            appLog(.debug, category: .viewModel, "[assistant] Live Activity unavailable")
        }
    }

    func track(conversationID: UUID, turnID: UUID, responseID: String,
               push: AssistantActivityPushConfiguration? = nil) {
        guard #available(iOS 16.2, *) else { return }
        guard let push, let session = session(for: turnID), !session.ending,
              session.activity.attributes.conversationID == conversationID else { return }
        session.response = (responseID, push)
        if let token = session.activity.pushToken {
            register(token, for: session)
        }
        if session.tokenObserver == nil {
            let activity = session.activity
            session.tokenObserver = Task { [weak self, weak session] in
                for await token in activity.pushTokenUpdates {
                    guard let self, let session, !session.ending else { break }
                    self.register(token, for: session)
                }
            }
        }
    }

    // Streaming progress belongs to the same response. Keep its push registration
    // until the local tool loop takes over or the activity ends.
    func stopTracking(turnID: UUID) {
        guard #available(iOS 16.2, *), let session = session(for: turnID), !session.ending,
              session.response != nil else { return }
        session.response = nil
        enqueueRegistration(for: session) { await self.unregister(session) }
    }

    func update(conversationID: UUID, turnID: UUID, status: AssistantActivityStatus) {
        guard #available(iOS 16.2, *), let session = session(for: turnID), !session.ending,
              session.activity.attributes.conversationID == conversationID else { return }
        let previousUpdate = session.activityOperation
        session.activityOperation = Task {
            await previousUpdate?.value
            let current = session.activity.content.state
            guard current != status || session.activity.activityState == .stale else { return }
            // A late local chunk must not overwrite a provider completion push.
            if session.response != nil, [.ready, .failed, .stopped].contains(current.phase) { return }
            await session.activity.update(self.content(status), alertConfiguration: nil)
            #if DEBUG
            appLog(.debug, category: .viewModel, "[assistant] activity updated: \(status.phase.rawValue)")
            #endif
        }
    }

    func end(turnID: UUID, phase: AssistantActivityPhase) {
        guard #available(iOS 16.2, *), let session = session(for: turnID) else { return }
        finish(session, phase: phase)
    }

    @available(iOS 16.2, *)
    private func finish(_ session: Session, phase: AssistantActivityPhase?) {
        guard !session.ending else { return }
        session.ending = true
        session.response = nil
        session.tokenObserver?.cancel()
        session.tokenObserver = nil
        let previousUpdate = session.activityOperation
        session.activityOperation = Task {
            await previousUpdate?.value
            if let phase {
                let status = AssistantActivityStatus(phase: phase, step: session.activity.content.state.step)
                await session.activity.end(self.content(status), dismissalPolicy: .after(Date().addingTimeInterval(60)))
            } else {
                await session.activity.end(nil, dismissalPolicy: .immediate)
            }
            self.sessions[session.activity.attributes.turnID] = nil
        }
        enqueueRegistration(for: session) { await self.unregister(session) }
    }

    @available(iOS 16.2, *)
    private func session(for turnID: UUID) -> Session? {
        if let session = sessions[turnID] as? Session { return session }
        guard let activity = Activity<AssistantActivityAttributes>.activities.first(where: {
            $0.attributes.turnID == turnID && ($0.activityState == .active || $0.activityState == .stale)
        }) else { return nil }
        let session = Session(activity)
        sessions[turnID] = session
        return session
    }

    @available(iOS 16.2, *)
    private func content(_ status: AssistantActivityStatus) -> ActivityContent<AssistantActivityStatus> {
        ActivityContent(state: status, staleDate: status.isRunning ? Date().addingTimeInterval(600) : nil)
    }

    @available(iOS 16.2, *)
    private func enqueueRegistration(for session: Session, _ work: @escaping @MainActor () async -> Void) {
        let previous = session.registrationOperation
        session.registrationOperation = Task {
            await previous?.value
            await work()
        }
    }

    @available(iOS 16.2, *)
    private func register(_ token: Data, for session: Session) {
        guard let response = session.response else { return }
        let pushToken = token.map { String(format: "%02x", $0) }.joined()
        let binding = Registration(responseID: response.id, pushToken: pushToken, push: response.push)
        enqueueRegistration(for: session) {
            guard session.response?.id == binding.responseID, session.response?.push == binding.push,
                  session.lastRegistered != binding else { return }
            if session.binding != binding { await self.unregister(session) }
            // The server may receive a PUT even if the app loses its HTTP response.
            session.binding = binding
            if await binding.send(method: "PUT") {
                session.lastRegistered = binding
                return
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
            if session.response?.id == binding.responseID, session.response?.push == binding.push,
               await binding.send(method: "PUT") {
                session.lastRegistered = binding
            }
        }
    }

    @available(iOS 16.2, *)
    private func unregister(_ session: Session) async {
        guard let registration = session.binding else { return }
        session.binding = nil
        session.lastRegistered = nil
        _ = await registration.send(method: "DELETE")
    }

    private struct Registration: Equatable {
        let responseID: String
        let pushToken: String
        let push: AssistantActivityPushConfiguration

        func send(method: String) async -> Bool {
            guard !responseID.isEmpty, responseID.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }) else { return false }
            let url = push.origin.appendingPathComponent("v1/assistant-activity/responses")
                .appendingPathComponent(responseID)
            var request = URLRequest(url: url, timeoutInterval: 5)
            request.httpMethod = method
            request.setValue("Bearer \(push.token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONEncoder().encode(["pushToken": pushToken])
            do {
                let (_, response) = try await URLSession.shared.data(for: request, delegate: NoRedirects())
                return (response as? HTTPURLResponse)?.statusCode == 204
            } catch {
                return false
            }
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
