import Foundation

/// Sends the requests over the network with URLSession.
struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    /// Without a network, a request behind a VPN waits for its timeout: 60 s by default, all the
    /// time a lost call has to come back.
    init(timeout: TimeInterval = 25) {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = timeout
        session = URLSession(configuration: configuration)
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let (data, response) = try await session.data(for: request)
        let (status, headers) = try Self.head(of: response)
        return HTTPResponse(status: status, headers: headers, body: data)
    }

    func upload(_ body: Data, with request: URLRequest, onProgress: @escaping (Double) -> Void) async throws -> HTTPResponse {
        let (data, response) = try await session.upload(for: request, from: body, delegate: UploadProgress(onProgress: onProgress))
        let (status, headers) = try Self.head(of: response)
        return HTTPResponse(status: status, headers: headers, body: data)
    }

    func stream(_ request: URLRequest) async throws -> HTTPStream {
        let (bytes, response) = try await session.bytes(for: request)
        let (status, headers) = try Self.head(of: response)
        let lines = AsyncThrowingStream<String, Error> { continuation in
            let reading = Task {
                // `bytes.lines` leaves out the empty lines, which end the server's events.
                var line: [UInt8] = []
                do {
                    for try await byte in bytes {
                        if byte == UInt8(ascii: "\n") {
                            continuation.yield(String(decoding: line, as: UTF8.self))
                            line.removeAll(keepingCapacity: true)
                        } else {
                            line.append(byte)
                        }
                    }
                    if !line.isEmpty { continuation.yield(String(decoding: line, as: UTF8.self)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reading.cancel() }
        }
        return HTTPStream(status: status, headers: headers, lines: lines)
    }

    private static func head(of response: URLResponse) throws -> (Int, [String: String]) {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
        }
        return (http.statusCode, headers)
    }
}

private final class UploadProgress: NSObject, URLSessionTaskDelegate {
    private let onProgress: (Double) -> Void

    init(onProgress: @escaping (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        onProgress(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
    }
}
