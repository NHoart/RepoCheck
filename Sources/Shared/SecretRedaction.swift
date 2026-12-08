import Foundation

/// Removes GitHub credentials from any text that could end up in a window,
/// an error message, a log file or a screenshot.
///
/// Every message that leaves the app goes through this, so a token that a
/// network error happens to quote can never be read by someone else.
enum SecretRedaction {
    static let replacement = "«Token entfernt»"

    /// Shapes of GitHub credentials. Kept in one place so the shell scan in
    /// `secret-scan.sh` and the app agree on what a token looks like.
    private static let patterns: [NSRegularExpression] = {
        let sources = [
            "gh[pousr]_[A-Za-z0-9]{20,}",          // classic personal access token
            "github_pat_[A-Za-z0-9_]{20,}",        // fine-grained personal access token
            "(?i)bearer\\s+[A-Za-z0-9._-]{8,}"     // Authorization header value
        ]
        return sources.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    /// Replaces `secrets` verbatim and every token-shaped string in `text`.
    static func redact(_ text: String, secrets: [String] = []) -> String {
        var result = text
        for secret in secrets where secret.count >= 8 {
            result = result.replacingOccurrences(of: secret, with: replacement)
        }
        for pattern in patterns {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = pattern.stringByReplacingMatches(in: result, range: range, withTemplate: replacement)
        }
        return result
    }
}
