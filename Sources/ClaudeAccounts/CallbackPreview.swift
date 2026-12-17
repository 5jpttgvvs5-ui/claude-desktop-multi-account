import Foundation

/// Display only the scheme and host. Callback paths, queries and fragments may carry credentials.
func callbackPreview(_ url: URL) -> String {
    guard url.scheme?.lowercased() == "claude" else { return "External link" }
    guard let host = url.host, !host.isEmpty else { return "claude://…" }
    return "claude://\(host)/…"
}
