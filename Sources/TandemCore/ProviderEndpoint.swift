import Foundation

/// A single validated base URL for settings, Keychain lookup and API requests.
public struct ProviderEndpoint: Sendable {
    public let base: URL
    public let isLoopback: Bool
    public var account: String { base.absoluteString }
    var completions: URL { base.appending(path: "chat/completions") }

    public init?(_ input: String) {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
        else { return nil }
        parts.scheme = scheme
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        guard let url = parts.url, let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let local = ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
        guard scheme == "https" || (scheme == "http" && local) else { return nil }
        base = url
        isLoopback = local
    }
}
