import Foundation

/// Detects Cloudflare, DDoS-Guard, and HDRezka anti-bot challenge pages
/// so they are never mistakenly parsed as movie/series titles.
public enum AntiBotDetector {
    private static let challengeMarkers: [String] = [
        "проверяем, что вы не бот",
        "проверка браузера",
        "making sure you're not a bot",
        "anubis_challenge",
        "techaro.lol-anubis",
        "checking your browser",
        "just a moment...",
        "attention required! | cloudflare",
        "cf-browser-verification",
        "cdn-cgi/challenge-platform",
        "ddos-guard",
        "enable javascript and cookies to continue",
        "вы не робот",
        "verify you are human"
    ]

    public static func isChallengePage(html: String, statusCode: Int = 200) -> Bool {
        if statusCode == 403 || statusCode == 429 || statusCode == 503 {
            let lower = html.lowercased()
            if challengeMarkers.contains(where: { lower.contains($0) }) {
                return true
            }
            if !lower.contains("b-content__inline_item") && !lower.contains("b-post__title") {
                return true
            }
        }

        let lower = html.lowercased()
        // If real HDRezka catalog or detail markup is present, it is NOT a challenge stub
        if lower.contains("b-content__inline_item") || lower.contains("initcdn") {
            return false
        }

        return challengeMarkers.contains(where: { lower.contains($0) })
    }
}
