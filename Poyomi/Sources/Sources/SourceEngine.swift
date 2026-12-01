import Foundation
import UIKit
import WebKit
import os

/// Diagnostics for source operations: `log stream --predicate 'subsystem == "com.pogopocoyo.poyomi"'`.
enum SourceLog {
    static let logger = Logger(subsystem: "com.pogopocoyo.poyomi", category: "sources")
}

enum SourceError: LocalizedError {
    case engine(String)
    case invalidResponse
    case notInstalled
    case download(String)
    /// The site answered with a bot check (Cloudflare, DDoS-Guard, a WAF captcha) instead of content.
    case challenge(URL)

    var errorDescription: String? {
        switch self {
        case .engine(let message): message
        case .invalidResponse: "The source returned a response Poyomi couldn't read."
        case .notInstalled: "This source is no longer installed."
        case .download(let message): message
        case .challenge(let url):
            "\(url.host ?? "The site") is asking for a quick browser check. Open the website, complete it, then try again."
        }
    }

    /// Where the user should go to pass a challenge: the root of the site that issued it.
    var challengeSite: URL? {
        guard case .challenge(let url) = self, let scheme = url.scheme, let host = url.host else { return nil }
        return URL(string: "\(scheme)://\(host)/")
    }
}

extension SourceError {
    /// What to show people for a source failure: a plain title, an optional next step, and the raw text (for a
    /// "Details" disclosure) when the title replaced it.
    struct UserMessage {
        var title: String
        var detail: String?
        var raw: String?
    }

    static func userMessage(for error: Error) -> UserMessage {
        userMessage(forText: error.localizedDescription)
    }

    /// Engine traps ("wasm `unreachable` instruction executed", panics) mean the source itself broke; their wording
    /// helps nobody, so they get a plain title and keep the original text as a detail.
    static func userMessage(forText text: String) -> UserMessage {
        let lowered = text.lowercased()
        let markers = ["wasm", "unreachable", "panicked", "trap", "out of bounds", "stack overflow"]
        if markers.contains(where: { lowered.contains($0) }) {
            return UserMessage(title: "This source ran into a problem", detail: "It may need an update in Sources.", raw: text)
        }
        return UserMessage(title: text, detail: nil, raw: nil)
    }
}

/// A single long-lived thread. The Rust engine keeps interpreter instances in thread-local storage,
/// so every request has to run on the same thread.
private final class EngineThread: Thread {
    private let condition = NSCondition()
    private var jobs: [() -> Void] = []

    override init() {
        super.init()
        name = "Poyomi Source Interpreter"
        stackSize = 16 * 1024 * 1024
        qualityOfService = .userInitiated
    }

    override func main() {
        while !isCancelled {
            condition.lock()
            while jobs.isEmpty { condition.wait() }
            let job = jobs.removeFirst()
            condition.unlock()
            autoreleasepool { job() }
        }
    }

    func submit(_ job: @escaping () -> Void) {
        condition.lock()
        jobs.append(job)
        condition.signal()
        condition.unlock()
    }
}

private struct Envelope<T: Decodable>: Decodable {
    var result: T?
    var error: String?
    var challenge: String?
}

/// An engine result plus the bot-protection challenge the source hit while producing it, if any.
struct EngineReply<T> {
    var value: T
    var challenge: URL?
}

/// Tracks one queued engine request so a cancelled Swift task never runs (or stops running) source code.
private final class EngineJob: @unchecked Sendable {
    enum State { case pending, running, finished, cancelled }
    private let lock = NSLock()
    private var state = State.pending

    /// Returns false when the job was cancelled before it started.
    func start() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard state == .pending else { return false }
        state = .running
        return true
    }

    func finish() {
        lock.lock(); defer { lock.unlock() }
        if state == .running { state = .finished }
    }

    /// Returns true when the job was already executing and the engine must be interrupted.
    func cancel() -> Bool {
        lock.lock(); defer { lock.unlock() }
        switch state {
        case .pending: state = .cancelled; return false
        case .running: state = .cancelled; return true
        case .finished, .cancelled: return false
        }
    }
}

/// Swift front-end for `poyomi_engine_request` (engine), which runs Aidoku `.aix` sources in Wasmi.
final class SourceEngine: @unchecked Sendable {
    static let shared = SourceEngine()

    let host = SourceHost()
    private let thread = EngineThread()

    private init() { thread.start() }

    func run<T: Decodable>(_ request: [String: Any], as type: T.Type) async throws -> T {
        try await runDetailed(request, as: type).value
    }

    /// Runs a request on the engine thread. If the calling task is cancelled the request is skipped when still queued,
    /// or interrupted when already running, so stale screens don't hold up the single interpreter thread.
    func runDetailed<T: Decodable>(_ request: [String: Any], as type: T.Type) async throws -> EngineReply<T> {
        try Task.checkCancellation()
        let payload = try JSONSerialization.data(withJSONObject: request)
        let host = self.host
        let job = EngineJob()
        let data: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                thread.submit {
                    guard job.start() else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    defer { job.finish() }
                    let text = String(decoding: payload, as: UTF8.self)
                    let context = Unmanaged.passUnretained(host).toOpaque()
                    let raw = text.withCString { poyomi_engine_request($0, poyomiHostCallback, context) }
                    guard let raw else {
                        continuation.resume(throwing: SourceError.invalidResponse)
                        return
                    }
                    let output = Data(String(cString: raw).utf8)
                    poyomi_engine_free(raw)
                    continuation.resume(returning: output)
                }
            }
        } onCancel: {
            if job.cancel() {
                poyomi_engine_cancel()
                host.cancelAll()
            }
        }
        let envelope = try JSONDecoder().decode(Envelope<T>.self, from: data)
        let challenge = envelope.challenge.flatMap { URL(string: $0) }
        if let error = envelope.error {
            if error == "Cancelled" { throw CancellationError() }
            if let challenge { throw SourceError.challenge(challenge) }
            throw SourceError.engine(error)
        }
        guard let result = envelope.result else { throw SourceError.invalidResponse }
        return EngineReply(value: result, challenge: challenge)
    }

    func cancelCurrent() {
        poyomi_engine_cancel()
        host.cancelAll()
    }

    static func jsonObject<T: Encodable>(_ value: T) -> Any {
        guard let data = try? JSONEncoder().encode(value),
              let object = try? JSONSerialization.jsonObject(with: data) else { return [String: Any]() }
        return object
    }
}

/// C callback the engine uses for networking and source-controlled web views.
private let poyomiHostCallback: PoyomiHostCallback = { input, context in
    guard let input, let context else { return nil }
    let host = Unmanaged<SourceHost>.fromOpaque(context).takeUnretainedValue()
    let request = (try? JSONSerialization.jsonObject(with: Data(String(cString: input).utf8))) as? [String: Any] ?? [:]
    let response = host.handle(request)
    let data = (try? JSONSerialization.data(withJSONObject: response)) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}

/// Tracks the navigations a source starts in a hidden web view, so `webview.wait` returns only once they finish.
@MainActor
final class NavigationTracker: NSObject, WKNavigationDelegate {
    private var pending: Set<ObjectIdentifier> = []
    private(set) var lastError: String?

    var isLoading: Bool { !pending.isEmpty }

    func began(_ navigation: WKNavigation?) {
        guard let navigation else { return }
        pending.insert(ObjectIdentifier(navigation))
    }

    private func ended(_ navigation: WKNavigation?) {
        if let navigation { pending.remove(ObjectIdentifier(navigation)) } else { pending.removeAll() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { ended(navigation) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        lastError = error.localizedDescription
        SourceLog.logger.error("Source web view navigation failed: \(error.localizedDescription, privacy: .public)")
        ended(navigation)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        lastError = error.localizedDescription
        SourceLog.logger.error("Source web view navigation failed to start: \(error.localizedDescription, privacy: .public)")
        ended(navigation)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { pending.removeAll() }
}

private final class Box<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// Answers host requests from the engine. Runs on the engine thread; UI work hops to the main thread.
final class SourceHost: @unchecked Sendable {
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = .shared
        config.httpShouldSetCookies = true
        config.requestCachePolicy = .useProtocolCachePolicy
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()

    private let lock = NSLock()
    private var tasks: [URLSessionTask] = []
    private var cancelled = false
    @MainActor private var webViews: [Int: WKWebView] = [:]
    @MainActor private var navigations: [Int: NavigationTracker] = [:]
    @MainActor private var nextWebViewID = 1000

    func cancelAll() {
        lock.lock()
        cancelled = true
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        lock.unlock()
    }

    func handle(_ request: [String: Any]) -> [String: Any] {
        lock.lock()
        cancelled = false
        lock.unlock()
        let operation = request["operation"] as? String ?? ""
        if operation == "network" { return network(request) }
        if operation.hasPrefix("webview.") { return webview(operation, request) }
        return ["error": "Unknown source host operation"]
    }

    // MARK: Network

    private func network(_ request: [String: Any]) -> [String: Any] {
        guard let string = request["url"] as? String, let url = URL(string: string),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return ["error": "Unsupported source URL"]
        }
        let timeout = min(30, max(1, (request["timeout"] as? Double) ?? 25))
        var urlRequest = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: timeout)
        urlRequest.httpMethod = request["method"] as? String ?? "GET"
        if let headers = request["headers"] as? [String: Any] {
            for (key, value) in headers { if let value = value as? String { urlRequest.setValue(value, forHTTPHeaderField: key) } }
        }
        if urlRequest.value(forHTTPHeaderField: "User-Agent") == nil {
            urlRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        }
        if let body = request["body"] as? String { urlRequest.httpBody = Data(base64Encoded: body) }

        let semaphore = DispatchSemaphore(value: 0)
        let output = Box<[String: Any]>(["error": "Source request timed out"])
        let task = session.dataTask(with: urlRequest) { data, response, error in
            if let error {
                output.value = ["error": error.localizedDescription]
            } else if let data, data.count > 32 * 1024 * 1024 {
                output.value = ["error": "Source response is too large"]
            } else if let http = response as? HTTPURLResponse {
                var headers: [String: String] = [:]
                for (key, value) in http.allHeaderFields { headers["\(key)"] = "\(value)" }
                output.value = ["url": http.url?.absoluteString ?? url.absoluteString, "status": http.statusCode,
                                "headers": headers, "data": (data ?? Data()).base64EncodedString()]
            }
            semaphore.signal()
        }
        lock.lock()
        tasks.append(task)
        lock.unlock()
        task.resume()
        if semaphore.wait(timeout: .now() + timeout + 2) == .timedOut { task.cancel() }
        lock.lock()
        tasks.removeAll { $0 === task }
        let wasCancelled = cancelled
        lock.unlock()
        return wasCancelled ? ["error": "Cancelled"] : output.value
    }

    // MARK: Web views

    private func onMain(timeout: TimeInterval = 32, _ work: @escaping @MainActor (@escaping ([String: Any]) -> Void) -> Void) -> [String: Any] {
        let semaphore = DispatchSemaphore(value: 0)
        let output = Box<[String: Any]?>(nil)
        let finishLock = NSLock()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                work { value in
                    finishLock.lock()
                    if output.value == nil {
                        output.value = value
                        semaphore.signal()
                    }
                    finishLock.unlock()
                }
            }
        }
        if semaphore.wait(timeout: .now() + timeout) == .timedOut { return ["error": "Source browser timed out"] }
        return output.value ?? ["error": "Source browser failed"]
    }

    private func webview(_ operation: String, _ request: [String: Any]) -> [String: Any] {
        let identifier = (request["view"] as? NSNumber)?.intValue ?? 0
        if operation == "webview.wait" {
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                // A load counts as finished only when WebKit reports the navigation done: right after load/loadHTMLString
                // `isLoading` is still false because the navigation hasn't started yet.
                let loading = onMain { finish in
                    let tracker = self.navigations[identifier]
                    finish(["loading": (tracker?.isLoading ?? false) || (self.webViews[identifier]?.isLoading ?? false)])
                }
                if (loading["loading"] as? Bool) != true {
                    syncCookiesFromWebViews()
                    return [:]
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            return ["error": "Source browser timed out"]
        }
        return onMain { finish in
            if operation == "webview.create" {
                if self.webViews.count >= 2, let oldest = self.webViews.keys.min() {
                    self.webViews[oldest]?.stopLoading()
                    self.webViews[oldest]?.removeFromSuperview()
                    self.webViews[oldest] = nil
                    self.navigations[oldest] = nil
                }
                let configuration = WKWebViewConfiguration()
                configuration.websiteDataStore = .default()
                let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: configuration)
                web.customUserAgent = SourceHost.userAgent
                web.alpha = 0.01
                web.isUserInteractionEnabled = false
                let tracker = NavigationTracker()
                web.navigationDelegate = tracker
                Self.keyWindow?.insertSubview(web, at: 0)
                self.nextWebViewID += 1
                self.webViews[self.nextWebViewID] = web
                self.navigations[self.nextWebViewID] = tracker
                finish(["id": self.nextWebViewID])
                return
            }
            guard let web = self.webViews[identifier] else {
                finish(["error": "Source browser no longer exists"])
                return
            }
            switch operation {
            case "webview.destroy":
                web.stopLoading()
                web.removeFromSuperview()
                self.webViews[identifier] = nil
                self.navigations[identifier] = nil
                Task { @MainActor in
                    await SourceHost.syncWebCookies()
                    finish([:])
                }
            case "webview.load":
                guard let url = URL(string: request["url"] as? String ?? ""), ["http", "https"].contains(url.scheme ?? "") else {
                    finish(["error": "Invalid source browser URL"])
                    return
                }
                var urlRequest = URLRequest(url: url)
                for (key, value) in request["headers"] as? [String: String] ?? [:] { urlRequest.setValue(value, forHTTPHeaderField: key) }
                if let body = request["body"] as? String { urlRequest.httpBody = Data(base64Encoded: body) }
                self.navigations[identifier]?.began(web.load(urlRequest))
                finish([:])
            case "webview.html":
                self.navigations[identifier]?.began(web.loadHTMLString(request["html"] as? String ?? "", baseURL: URL(string: request["url"] as? String ?? "")))
                finish([:])
            case "webview.eval":
                let script = request["script"] as? String ?? ""
                let literal = (try? JSONSerialization.data(withJSONObject: [script])).map { String(decoding: $0, as: UTF8.self) } ?? "[\"\"]"
                web.evaluateJavaScript("String(eval(\(literal)[0]))") { value, error in
                    if let error { SourceLog.logger.error("Source web view script failed: \(error.localizedDescription, privacy: .public)") }
                    finish(error.map { ["error": $0.localizedDescription] } ?? ["value": value.map { "\($0)" } ?? ""])
                }
            case "webview.evalAsync":
                // Indirect eval runs the source's code in global scope, as evaluateJavaScript does for webview.eval.
                web.callAsyncJavaScript("return String(await (0, eval)(code));", arguments: ["code": request["script"] as? String ?? ""],
                                        in: nil, in: .page) { result in
                    switch result {
                    case .success(let value): finish(["value": "\(value)"])
                    case .failure(let error):
                        SourceLog.logger.error("Source web view async script failed: \(error.localizedDescription, privacy: .public)")
                        finish(["error": error.localizedDescription])
                    }
                }
            case "webview.script":
                let script = WKUserScript(source: request["script"] as? String ?? "",
                                          injectionTime: (request["end"] as? Bool) == true ? .atDocumentEnd : .atDocumentStart,
                                          forMainFrameOnly: (request["main"] as? Bool) ?? false)
                web.configuration.userContentController.addUserScript(script)
                finish([:])
            case "webview.rules":
                let rules = request["rules"] as? String ?? "[]"
                WKContentRuleListStore.default().compileContentRuleList(forIdentifier: SourceHash.hex(rules), encodedContentRuleList: rules) { list, error in
                    if let list { web.configuration.userContentController.add(list) }
                    finish(error.map { ["error": $0.localizedDescription] } ?? [:])
                }
            case "webview.cookies", "webview.deleteCookie":
                let store = web.configuration.websiteDataStore.httpCookieStore
                store.getAllCookies { cookies in
                    var values: [[String: Any]] = []
                    for cookie in cookies {
                        if operation == "webview.deleteCookie" {
                            if cookie.name == request["name"] as? String && cookie.domain == request["domain"] as? String {
                                store.delete(cookie)
                            }
                        } else {
                            var entry: [String: Any] = ["name": cookie.name, "value": cookie.value, "domain": cookie.domain, "path": cookie.path,
                                                        "is_secure": cookie.isSecure, "is_http_only": cookie.isHTTPOnly, "expires_date": NSNull()]
                            if let expires = cookie.expiresDate { entry["expires_date"] = Int(expires.timeIntervalSince1970) }
                            values.append(entry)
                        }
                    }
                    finish(["cookies": values])
                }
            default:
                finish(["error": "Unsupported source browser operation"])
            }
        }
    }

    /// Web views keep cookies (e.g. Cloudflare clearance, WAF passes) in WebKit's store; source requests and image
    /// downloads go through URLSession. Copy them across so both see the same session. Runs on the engine thread.
    private func syncCookiesFromWebViews() {
        _ = onMain(timeout: 5) { finish in
            Task { @MainActor in
                await SourceHost.syncWebCookies()
                finish([:])
            }
        }
    }

    @MainActor static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow } ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.windows.first
    }

    /// Copies cookies from WebKit (e.g. after solving a site check) into the store URLSession uses.
    @MainActor static func syncWebCookies() async {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        for cookie in cookies { HTTPCookieStorage.shared.setCookie(cookie) }
    }
}
