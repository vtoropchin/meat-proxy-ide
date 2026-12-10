import Core
import CryptoKit
import Foundation
import Synchronization

/// HTTP-запрос к API хостинга.
public struct HTTPRequest: Sendable, CustomStringConvertible {
    public var method: String
    public var url: URL
    /// Заголовки. `Authorization` в описание не попадает.
    public var headers: [String: String]
    public var body: Data?

    public init(method: String = "GET", url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }

    public var description: String { "\(method) \(url.absoluteString)" }
}

public struct HTTPResponse: Sendable {
    public var statusCode: Int
    public var headers: [String: String]
    public var body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }
}

/// Транспорт HTTP. Сбои сети и доверия — `HostingError`; HTTP-статус ошибкой транспорта не является.
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

/// Транспорт на `URLSession`: без кук и кэша. Сертификат, не прошедший системную проверку,
/// принимается только если его SHA-256 совпадает с закреплённым пользователем для хоста
/// (`pinnedCertificates`, self-hosted с самоподписанным сертификатом).
public final class URLSessionTransport: HTTPTransport {
    private let session: URLSession
    private let delegate: TrustDelegate

    public init(pinnedCertificates: @escaping @Sendable () -> [String: String], timeout: TimeInterval = 20) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        delegate = TrustDelegate(pinned: pinnedCertificates)
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        let host = request.url.host()?.lowercased() ?? ""
        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw HostingError(kind: .unexpectedResponse, message: "not an HTTP response: \(request)")
            }
            var headers: [String: String] = [:]
            for (name, value) in http.allHeaderFields {
                if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
            }
            return HTTPResponse(statusCode: http.statusCode, headers: headers, body: data)
        } catch let error as URLError {
            // Отклонённый делегатом сертификат: задача завершается отменой — сообщаем отпечаток.
            if let fingerprint = delegate.takeRejectedFingerprint(host: host) {
                throw HostingError(
                    kind: .untrustedCertificate, message: "\(host): certificate not trusted",
                    certificateFingerprint: fingerprint)
            }
            throw Self.hostingError(error, request: request)
        }
    }

    static func hostingError(_ error: URLError, request: HTTPRequest) -> Error {
        switch error.code {
        case .cancelled:
            return CancellationError()
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
            .serverCertificateNotYetValid, .secureConnectionFailed, .clientCertificateRejected:
            return HostingError(kind: .untrustedCertificate, message: "\(request.url.host() ?? ""): \(error.code.rawValue)")
        default:
            return HostingError(kind: .networkUnavailable, message: "\(request): URLError \(error.code.rawValue)")
        }
    }
}

/// SHA-256 сертификата в нижнем hex.
func certificateFingerprint(_ certificate: SecCertificate) -> String {
    let data = SecCertificateCopyData(certificate) as Data
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// Проверка сервера: системная; не прошла — закреплённый пользователем отпечаток.
private final class TrustDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let pinned: @Sendable () -> [String: String]
    private let rejected = Mutex<[String: String]>([:])

    init(pinned: @escaping @Sendable () -> [String: String]) {
        self.pinned = pinned
    }

    func takeRejectedFingerprint(host: String) -> String? {
        rejected.withLock { $0.removeValue(forKey: host) }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        if SecTrustEvaluateWithError(trust, nil) { return (.performDefaultHandling, nil) }
        let host = space.host.lowercased()
        guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
            return (.cancelAuthenticationChallenge, nil)
        }
        let fingerprint = certificateFingerprint(leaf)
        if pinned()[host] == fingerprint {
            return (.useCredential, URLCredential(trust: trust))
        }
        rejected.withLock { $0[host] = fingerprint }
        return (.cancelAuthenticationChallenge, nil)
    }

    // Редирект на другой origin (схема, хост, порт) не должен уносить заголовок авторизации.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let original = task.originalRequest?.url, let target = request.url else { return request }
        let sameOrigin = original.scheme?.lowercased() == target.scheme?.lowercased()
            && original.host()?.lowercased() == target.host()?.lowercased() && original.port == target.port
        guard !sameOrigin else { return request }
        var stripped = request
        stripped.setValue(nil, forHTTPHeaderField: "Authorization")
        stripped.setValue(nil, forHTTPHeaderField: "PRIVATE-TOKEN")
        return stripped
    }
}
