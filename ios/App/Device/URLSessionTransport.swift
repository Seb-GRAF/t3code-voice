import Foundation

/// Sends the requests over the network with URLSession.
struct URLSessionTransport: HTTPTransport {
    /// Without a network, a request behind a VPN waits for its timeout: 60 s by default, all the
    /// time a lost call has to come back.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 25
        return URLSession(configuration: configuration)
    }()

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
        }
        return HTTPResponse(status: http.statusCode, headers: headers, body: data)
    }
}
