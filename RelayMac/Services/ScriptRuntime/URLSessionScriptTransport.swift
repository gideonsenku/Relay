//
//  URLSessionScriptTransport.swift
//  RelayMac
//
//  `$httpClient` over the real network, as Surge's would behave: no shared cookie
//  jar or cache (scripts send their own cookies), redirects followed unless the
//  script says `auto-redirect: false`, and the script's own headers sent as given.
//
//  Foundation only: Tools/ScriptRuntimeTests compiles it with swiftc.
//

import Foundation

final class URLSessionScriptTransport: NSObject, ScriptHTTPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = URLSessionScriptTransport()

    private let lock = NSLock()
    /// Tasks that must not follow redirects, by task identifier.
    private var noRedirect: Set<Int> = []

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    /// Headers proxy tools act on and never send, and ones URLSession sets itself.
    private static let dropped: Set<String> = ["x-surge-skip-scripting", "content-length", "host", "connection"]

    func send(_ request: ScriptHTTPRequest, completion: @escaping @Sendable (Result<ScriptHTTPResponse, Error>) -> Void) {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpShouldHandleCookies = false
        if let timeout = request.timeout, timeout > 0 {
            // Surge takes seconds; scripts written for Node or Quantumult X pass milliseconds.
            urlRequest.timeoutInterval = timeout > 300 ? timeout / 1000 : timeout
        }
        for (name, value) in request.headers where !Self.dropped.contains(name.lowercased()) {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        if !["GET", "HEAD"].contains(request.method) {
            urlRequest.httpBody = request.body
        }

        let task = session.dataTask(with: urlRequest) { data, response, error in
            if let error {
                completion(.failure(ScriptHTTPError(description: (error as NSError).localizedDescription)))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                completion(.failure(ScriptHTTPError(description: "不是 HTTP 响应")))
                return
            }
            completion(.success(ScriptHTTPResponse(status: http.statusCode, headers: Self.headers(of: http), body: data ?? Data())))
        }
        if !request.followRedirects {
            lock.withLock { _ = noRedirect.insert(task.taskIdentifier) }
        }
        task.resume()
    }

    /// The response's headers as the server named them, plus lower-case names
    /// (HTTP/2 sends those, and scripts written against Surge often read `set-cookie`).
    static func headers(of response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            headers["\(key)"] = "\(value)"
        }
        for (key, value) in headers where headers[key.lowercased()] == nil {
            headers[key.lowercased()] = value
        }
        return headers
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let follow = lock.withLock { !noRedirect.contains(task.taskIdentifier) }
        completionHandler(follow ? request : nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.withLock { _ = noRedirect.remove(task.taskIdentifier) }
    }
}
