import Foundation

/// Decodes HDRezka's obfuscated stream strings (`#h...`) — including JSON-escaped
/// `\/` payloads embedded in HTML `<script>` blocks — and parses `[quality]hls or mp4` lists.
public enum StreamDeobfuscator {
    private static let trashTokens = ["@", "#", "!", "^", "$"]

    /// Longer 3-token base64 trash patterns first, then 2-token patterns, so partial
    /// prefixes never corrupt longer matches.
    private static let trashPatterns: [String] = {
        var threeChar: [String] = []
        var twoChar: [String] = []
        for a in trashTokens {
            for b in trashTokens {
                let s2 = a + b
                if let b64 = s2.data(using: .utf8)?.base64EncodedString() {
                    twoChar.append(b64)
                }
                for c in trashTokens {
                    let s3 = a + b + c
                    if let b64 = s3.data(using: .utf8)?.base64EncodedString() {
                        threeChar.append(b64)
                    }
                }
            }
        }
        return threeChar + twoChar
    }()

    /// Deobfuscates an HDRezka `#h...` stream string into a plain quality-mapped string.
    public static func deobfuscate(_ raw: String) -> String {
        let unescaped = raw
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "\\u002f", with: "/")
            .replacingOccurrences(of: "\\u002F", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard unescaped.hasPrefix("#h") else {
            return unescaped
        }

        var cleaned = String(unescaped.dropFirst(2))

        // Multi-pass removal of `//_//<trash>` and bare `//_//` + trash chunks
        for _ in 0..<2 {
            for pattern in trashPatterns {
                cleaned = cleaned.replacingOccurrences(of: "//_//" + pattern, with: "")
            }
            cleaned = cleaned.replacingOccurrences(of: "//_//", with: "")
            for pattern in trashPatterns {
                cleaned = cleaned.replacingOccurrences(of: pattern, with: "")
            }
        }

        // Remove any non-base64 whitespace/control chars
        cleaned = cleaned.filter {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "/" || $0 == "=")
        }

        // Normalize base64 padding
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "="))
        let remainder = cleaned.count % 4
        if remainder != 0 {
            cleaned += String(repeating: "=", count: 4 - remainder)
        }

        guard let data = Data(base64Encoded: cleaned),
              let decoded = String(data: data, encoding: .utf8),
              decoded.contains("http") else {
            return unescaped
        }
        return decoded
    }

    public static func parseStreams(from raw: String, subtitlesRaw: String? = nil) -> StreamBundle {
        let decoded = deobfuscate(raw)
        var sources: [StreamSource] = []

        let entries = splitQualityEntries(decoded)
        for entry in entries {
            guard let openIdx = entry.firstIndex(of: "["),
                  let closeIdx = entry.firstIndex(of: "]"),
                  openIdx < closeIdx else {
                continue
            }

            let qualityLabel = String(entry[entry.index(after: openIdx)..<closeIdx])
            let quality = StreamQuality.parse(qualityLabel)
            let urlsPart = String(entry[entry.index(after: closeIdx)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let candidates = urlsPart
                .components(separatedBy: " or ")
                .map {
                    $0.replacingOccurrences(of: "\\/", with: "/")
                      .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                .filter { $0.hasPrefix("http://") || $0.hasPrefix("https://") }

            var hlsURLs: [URL] = []
            var mp4URLs: [URL] = []

            for candidate in candidates {
                guard candidate != "null", candidate != "false",
                      let url = URL(string: candidate) else { continue }
                if candidate.contains(".m3u8") || candidate.contains(":hls:") {
                    if !hlsURLs.contains(url) {
                        hlsURLs.append(url)
                    }
                } else {
                    if !mp4URLs.contains(url) {
                        mp4URLs.append(url)
                    }
                }
            }

            if !hlsURLs.isEmpty || !mp4URLs.isEmpty {
                sources.append(StreamSource(quality: quality, hlsURLs: hlsURLs, mp4URLs: mp4URLs))
            }
        }

        let subtitles = parseSubtitles(from: subtitlesRaw)
        return StreamBundle(sources: sources, subtitles: subtitles)
    }

    public static func parseSubtitles(from raw: String?) -> [SubtitleTrack] {
        guard let raw, !raw.isEmpty, raw != "false" else { return [] }
        let entries = splitQualityEntries(raw.replacingOccurrences(of: "\\/", with: "/"))
        var tracks: [SubtitleTrack] = []
        for entry in entries {
            guard let openIdx = entry.firstIndex(of: "["),
                  let closeIdx = entry.firstIndex(of: "]"),
                  openIdx < closeIdx else {
                continue
            }
            let lang = String(entry[entry.index(after: openIdx)..<closeIdx])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let urlStr = String(entry[entry.index(after: closeIdx)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = URL(string: urlStr), urlStr.hasPrefix("http") {
                tracks.append(SubtitleTrack(language: lang, url: url))
            }
        }
        return tracks
    }

    private static func splitQualityEntries(_ input: String) -> [String] {
        var result: [String] = []
        var current = ""
        let chars = Array(input)
        var i = 0
        while i < chars.count {
            if chars[i] == "," && i + 1 < chars.count && chars[i + 1] == "[" {
                result.append(current)
                current = ""
            } else {
                current.append(chars[i])
            }
            i += 1
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }
}
