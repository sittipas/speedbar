import Foundation

struct SpeedTest {
    enum Event {
        case phase(String)
        case ping(Double)
        case rate(Double, upload: Bool)
        case server(String?)
    }

    private struct HTTPFailure: LocalizedError {
        let status: Int
        var errorDescription: String? {
            "The test server returned HTTP \(status). Try again later."
        }
    }

    private let session: URLSession
    private let clock = ContinuousClock()

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        session = URLSession(configuration: config)
    }

    func run(report: @MainActor (Event) -> Void) async throws {
        defer { session.finishTasksAndInvalidate() }

        await report(.phase("Measuring ping"))
        let warmup = try await transfer(bytes: 0)
        var colo = edge(from: warmup.response)
        var samples: [Double] = []
        for _ in 0..<5 {
            samples.append(try await transfer(bytes: 0).seconds * 1000)
        }
        await report(.ping(samples.sorted()[samples.count / 2]))

        for upload in [false, true] {
            await report(.phase(upload ? "Testing upload" : "Testing download"))
            let cap = 10_000_000
            var size = 256_000
            var rates: [Double] = []
            for _ in 0..<6 {
                let sample = try await transfer(bytes: size, upload: upload)
                colo = edge(from: sample.response) ?? colo
                let rate = Double(size) * 8 / sample.seconds / 1_000_000
                if sample.seconds >= 0.9 || size == cap {
                    rates.append(rate)
                }
                let sorted = rates.sorted()
                await report(.rate(sorted.isEmpty ? rate : sorted[sorted.count / 2], upload: upload))
                if rates.count >= 3 || sample.seconds >= 5 { break }
                size = min(cap, size * (sample.seconds < 0.25 ? 8 : 3))
            }
        }

        await report(.server(colo))
    }

    private func transfer(bytes: Int, upload: Bool = false) async throws
        -> (seconds: Double, response: HTTPURLResponse) {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "speed.cloudflare.com"
        components.path = upload ? "/__up" : "/__down"
        components.queryItems = [
            URLQueryItem(name: "bytes", value: String(bytes)),
            URLQueryItem(name: "nonce", value: UUID().uuidString)
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let body = upload ? Data(count: bytes) : Data()
        if upload {
            request.httpMethod = "POST"
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        }
        let start = clock.now
        let result = try await (upload ? session.upload(for: request, from: body) : session.data(for: request))
        let elapsed = start.duration(to: clock.now).components
        let response = try validate(result.1)
        if !upload, result.0.count != bytes { throw URLError(.badServerResponse) }
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        return (max(seconds, 0.000_001), response)
    }

    private func validate(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(response.statusCode) else {
            throw HTTPFailure(status: response.statusCode)
        }
        return response
    }

    private func edge(from response: HTTPURLResponse) -> String? {
        response.value(forHTTPHeaderField: "cf-meta-colo")
            ?? response.value(forHTTPHeaderField: "cf-ray")?
                .split(separator: "-").dropFirst().last.map(String.init)
    }

}
