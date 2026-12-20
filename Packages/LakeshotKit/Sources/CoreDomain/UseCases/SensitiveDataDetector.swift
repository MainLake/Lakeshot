import CoreGraphics
import Foundation

/// Pure text detector behind Auto-Redact. It knows nothing about OCR or images: it receives
/// recognised text and reports which sub-ranges look sensitive and why.
///
/// Detection is deliberately conservative about look-alikes (dates, versions, dimensions,
/// commit hashes, UUIDs, loopback addresses) because every hit becomes an opaque box on the capture.
public struct SensitiveDataDetector: Sendable {
    public init() {}

    // MARK: - Public API

    /// Sensitive regions for a list of text fragments (normally one per OCR line).
    public func detect(in fragments: [SensitiveTextFragment]) -> [SensitiveRegion] {
        let ordered = fragments.sorted { a, b in
            if a.normalizedRect.minY != b.normalizedRect.minY {
                return a.normalizedRect.minY < b.normalizedRect.minY
            }
            return a.normalizedRect.minX < b.normalizedRect.minX
        }

        var regions: [SensitiveRegion] = []
        // A PEM private key spans many OCR lines; they are merged into one region.
        var openKeyBlock: (rect: CGRect, lines: Int)?

        func closeKeyBlock() {
            if let block = openKeyBlock {
                regions.append(SensitiveRegion(category: .privateKey, normalizedRect: block.rect, matchedText: "PRIVATE KEY"))
            }
            openKeyBlock = nil
        }

        for fragment in ordered {
            if let block = openKeyBlock {
                let hasEnd = Patterns.pemEnd.hasMatch(in: fragment.text)
                if block.lines < 80, hasEnd || Self.looksLikeKeyMaterial(fragment.text) {
                    openKeyBlock = (block.rect.union(fragment.normalizedRect), block.lines + 1)
                    if hasEnd { closeKeyBlock() }
                    continue
                }
                closeKeyBlock()
            }

            for match in matches(in: fragment.text) {
                let rect = fragment.rect(for: match.range)
                if match.category == .privateKey, !Patterns.pemEnd.hasMatch(in: match.text) {
                    openKeyBlock = (rect, 1)
                } else {
                    regions.append(
                        SensitiveRegion(category: match.category, normalizedRect: rect, matchedText: match.text)
                    )
                }
            }
        }
        closeKeyBlock()
        return regions
    }

    /// Sensitive sub-ranges of a single string, in order of appearance and never overlapping.
    public func matches(in text: String) -> [SensitiveTextMatch] {
        var scan = Scan(text: text)

        // Order matters: earlier passes claim their range and later ones skip anything overlapping.
        for m in Patterns.pemBlock.all(in: text) { scan.claim(.privateKey, m.range) }

        for m in Patterns.urlUserInfo.all(in: text) { scan.claim(.credentialURL, m.range(at: 1)) }
        for m in Patterns.urlTokenParameter.all(in: text) { scan.claim(.credentialURL, m.range(at: 1)) }

        for m in Patterns.keyValueSecret.all(in: text) {
            let key = scan.ns.substring(with: m.range(at: 1)).lowercased()
            let valueRange = m.range(at: 2)
            let value = scan.ns.substring(with: valueRange)
            let before = scan.ns.substring(to: m.range.location).lowercased()
            let after = scan.ns.substring(from: NSMaxRange(valueRange))
            let isPasswordKey = ["pass", "pwd", "contrase", "clave"].contains { key.contains($0) }
            if key == "clave", before.hasSuffix("palabra ") { continue }
            guard Self.isPlausibleSecretValue(value, isPasswordKey: isPasswordKey, textAfter: after) else { continue }
            scan.claim(isPasswordKey ? .password : .secretToken, valueRange)
        }

        for m in Patterns.authorizationScheme.all(in: text) {
            let range = m.range(at: 1)
            if scan.ns.substring(with: range).contains(where: \.isNumber) {
                scan.claim(.secretToken, range)
            }
        }

        for pattern in Patterns.knownTokens {
            for m in pattern.all(in: text) { scan.claim(.secretToken, m.range) }
        }

        for m in Patterns.email.all(in: text) {
            let candidate = scan.ns.substring(with: m.range).lowercased()
            let assetSuffixes = [".png", ".jpg", ".jpeg", ".gif", ".svg", ".webp", ".pdf", ".heic"]
            if assetSuffixes.contains(where: candidate.hasSuffix) { continue } // "icon@2x.png"
            scan.claim(.email, m.range)
        }

        for m in Patterns.cardCandidate.all(in: text) {
            if let range = Self.cardNumberRange(in: scan.ns, candidate: m.range) {
                scan.claim(.creditCard, range)
            }
        }

        for m in Patterns.ipv4.all(in: text) {
            let before = scan.ns.substring(to: m.range.location)
            if Self.isSensitiveIPv4(scan.ns.substring(with: m.range), textBefore: before) {
                scan.claim(.ipAddress, m.range)
            }
        }
        for m in Patterns.ipv6Candidate.all(in: text) {
            if Self.isSensitiveIPv6(scan.ns.substring(with: m.range)) {
                scan.claim(.ipAddress, m.range)
            }
        }

        for m in Patterns.phoneInternational.all(in: text) {
            let digits = scan.ns.substring(with: m.range).filter(\.isNumber).count
            if (8...15).contains(digits) { scan.claim(.phoneNumber, m.range) }
        }
        for m in Patterns.phoneNational.all(in: text) { scan.claim(.phoneNumber, m.range) }
        for m in Patterns.phoneLabelled.all(in: text) {
            let range = m.range(at: 1)
            let digits = scan.ns.substring(with: range).filter(\.isNumber).count
            if (7...15).contains(digits) { scan.claim(.phoneNumber, range) }
        }

        for m in Patterns.entropyCandidate.all(in: text) {
            if Self.looksLikeRandomSecret(scan.ns.substring(with: m.range)) {
                scan.claim(.secretToken, m.range)
            }
        }

        return scan.found
            .sorted { $0.range.location < $1.range.location }
            .compactMap { item in
                guard let range = Range(item.range, in: text) else { return nil }
                return SensitiveTextMatch(category: item.category, range: range, text: String(text[range]))
            }
    }

    /// Luhn checksum used by payment card numbers. `digits` may contain spaces or hyphens.
    public static func passesLuhn(_ digits: String) -> Bool {
        let values = digits.compactMap(\.wholeNumberValue)
        guard values.count >= 2 else { return false }
        var sum = 0
        for (offset, digit) in values.reversed().enumerated() {
            if offset % 2 == 1 {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
        }
        return sum % 10 == 0
    }

    // MARK: - Validators

    private static func isPlausibleSecretValue(_ value: String, isPasswordKey: Bool, textAfter: String) -> Bool {
        let lowered = value.lowercased()
        let placeholders: Set<String> = [
            "true", "false", "null", "nil", "none", "undefined", "string", "str", "bool", "required",
            "optional", "yes", "no", "not", "your", "the", "must", "should", "is", "are", "was"
        ]
        if placeholders.contains(lowered) { return false }
        // Already masked ("••••••••", "********"), templates ("<token>", "${TOKEN}") and code ("getToken()").
        if value.allSatisfy({ "•*·●∙xX".contains($0) }) { return false }
        if let first = value.first, "<{$[(".contains(first) { return false }
        if value.contains("(") { return false }

        if isPasswordKey {
            // "Password: must contain 8 characters" is prose, not a credential.
            let isPlainWord = value.allSatisfy { $0.isLetter && $0.isLowercase }
            if isPlainWord, let next = textAfter.dropFirst().first, textAfter.first == " ", next.isLetter {
                return false
            }
            return true
        }

        // token / secret / api_key: skip counters and plain words ("max_tokens=1024", "token: expired").
        guard value.count >= 8 else { return false }
        let hasDigit = value.contains(where: \.isNumber)
        let hasLetter = value.contains(where: \.isLetter)
        let hasMixedCase = value.contains(where: \.isUppercase) && value.contains(where: \.isLowercase)
        return hasLetter && (hasDigit || hasMixedCase || value.count >= 16)
    }

    /// Finds a Luhn-valid 13–19 digit run inside a loose "digits with separators" candidate.
    private static func cardNumberRange(in ns: NSString, candidate: NSRange) -> NSRange? {
        // Split the candidate into digit groups so trailing/leading extras ("… 1111 12/26") can be dropped.
        var groups: [NSRange] = []
        var index = candidate.location
        let end = NSMaxRange(candidate)
        while index < end {
            let char = ns.character(at: index)
            if char >= 48, char <= 57 {
                var stop = index
                while stop < end, ns.character(at: stop) >= 48, ns.character(at: stop) <= 57 { stop += 1 }
                groups.append(NSRange(location: index, length: stop - index))
                index = stop
            } else {
                index += 1
            }
        }

        var best: NSRange?
        for start in groups.indices {
            for stop in groups.indices where stop >= start {
                let range = NSRange(
                    location: groups[start].location,
                    length: NSMaxRange(groups[stop]) - groups[start].location
                )
                let digits = ns.substring(with: range).filter(\.isNumber)
                guard (13...19).contains(digits.count),
                      let first = digits.first, "23456".contains(first),
                      Set(digits).count > 1,
                      passesLuhn(digits) else { continue }
                if best == nil || range.length > best!.length { best = range }
            }
        }
        return best
    }

    private static func isSensitiveIPv4(_ address: String, textBefore: String) -> Bool {
        let octets = address.split(separator: ".").map(String.init)
        guard octets.count == 4 else { return false }
        // Leading zeros ("01.02.03.04") are dates or build numbers, not addresses.
        if octets.contains(where: { $0.count > 1 && $0.hasPrefix("0") }) { return false }
        // Not identifying: unspecified, loopback and netmasks.
        if octets[0] == "0" || octets[0] == "127" || octets[0] == "255" { return false }
        // "version 10.15.7.1", "v1.2.3.4", "Build 14.2.0.1"
        if Patterns.versionLabelSuffix.hasMatch(in: textBefore) { return false }
        return true
    }

    private static func isSensitiveIPv6(_ candidate: String) -> Bool {
        guard candidate.filter({ $0 != ":" }).count >= 6 else { return false }
        let halves = candidate.components(separatedBy: "::")
        guard halves.count <= 2 else { return false }
        let groups = halves.flatMap { $0.split(separator: ":", omittingEmptySubsequences: false) }.filter { !$0.isEmpty }
        guard groups.allSatisfy({ (1...4).contains($0.count) }) else { return false }
        if halves.count == 1 {
            // No "::" – must be the full 8 groups (rules out times such as 12:30:45 and MAC addresses).
            return groups.count == 8 && !candidate.hasPrefix(":") && !candidate.hasSuffix(":")
        }
        if halves.contains(where: { $0.hasPrefix(":") || $0.hasSuffix(":") }) { return false }
        return (2...7).contains(groups.count)
    }

    /// Long strings that look machine-generated rather than words, paths, hashes or identifiers.
    private static func looksLikeRandomSecret(_ candidate: String) -> Bool {
        let core = candidate.trimmingCharacters(in: CharacterSet(charactersIn: "="))
        guard core.count >= 24 else { return false }
        // File and URL paths (random base64 rarely contains three or more slashes).
        if core.split(separator: "/", omittingEmptySubsequences: false).count >= 4 { return false }
        // Hashes and UUIDs are identifiers, not credentials (a labelled "api_key=<hex>" is still caught).
        let compact = core.filter { $0 != "-" && $0 != "_" }
        if compact.allSatisfy(\.isHexDigit) { return false }

        var upper = 0, lower = 0, digits = 0, transitions = 0
        var lowercaseRun = 0, longestLowercaseRun = 0
        var previousWasDigit: Bool?
        var frequencies: [Character: Int] = [:]
        for char in core {
            frequencies[char, default: 0] += 1
            if char.isNumber { digits += 1 } else if char.isUppercase { upper += 1 } else if char.isLowercase { lower += 1 }
            if char.isLowercase {
                lowercaseRun += 1
                longestLowercaseRun = max(longestLowercaseRun, lowercaseRun)
            } else {
                lowercaseRun = 0
            }
            if char.isNumber || char.isLetter {
                if let previous = previousWasDigit, previous != char.isNumber { transitions += 1 }
                previousWasDigit = char.isNumber
            }
        }
        // Random strings almost never contain nine lowercase letters in a row; identifiers do.
        if longestLowercaseRun >= 9 { return false }

        let total = Double(core.count)
        let entropy = frequencies.values.reduce(0.0) { partial, count in
            let p = Double(count) / total
            return partial - p * log2(p)
        }
        guard entropy >= 3.5 else { return false }

        let letters = Double(upper + lower)
        // Base64 punctuation is itself a hint, so one digit is enough there ("wJalr…/K7MDENG/bPx…").
        let hasBase64Punctuation = core.contains("/") || core.contains("+")
        let mixedCase = digits >= (hasBase64Punctuation ? 1 : 2)
            && Double(upper) >= 0.2 * letters && Double(lower) >= 0.2 * letters
        let interleaved = transitions >= 6 && Double(digits) >= 0.2 * total && letters >= 0.2 * total
        return mixedCase || interleaved
    }

    /// Base64-looking body line of a PEM block (no prose-like spacing).
    private static func looksLikeKeyMaterial(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        let spaces = trimmed.filter { $0 == " " }.count
        let body = trimmed.filter { $0 != " " }
        let base64 = body.filter { $0.isASCII && ($0.isLetter || $0.isNumber || "+/=".contains($0)) }.count
        return Double(spaces) < 0.1 * Double(trimmed.count) && Double(base64) >= 0.9 * Double(body.count)
    }
}

// MARK: - Scan state

private struct Scan {
    let ns: NSString
    var found: [(category: SensitiveDataCategory, range: NSRange)] = []

    init(text: String) {
        self.ns = text as NSString
    }

    mutating func claim(_ category: SensitiveDataCategory, _ range: NSRange) {
        guard range.location != NSNotFound, range.length > 0 else { return }
        guard !found.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) else { return }
        found.append((category, range))
    }
}

// MARK: - Patterns

private extension NSRegularExpression {
    func all(in text: String) -> [NSTextCheckingResult] {
        matches(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length))
    }

    func hasMatch(in text: String) -> Bool {
        firstMatch(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }
}

private enum Patterns {
    private static func make(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression {
        // Patterns are compile-time constants covered by tests; a failure here is a programmer error.
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    private static let notInWord = #"(?<![A-Za-z0-9])"#

    // -----BEGIN [RSA|EC|OPENSSH|ENCRYPTED] PRIVATE KEY----- … -----END … PRIVATE KEY-----
    static let pemBlock = make(
        #"[-—–]*\s*BEGIN\s+(?:[A-Z0-9]+\s+)*PRIVATE\s+KEY[\s\S]*?(?:END\s+(?:[A-Z0-9]+\s+)*PRIVATE\s+KEY\s*[-—–]*|\z)"#
    )
    static let pemEnd = make(#"END\s+(?:[A-Z0-9]+\s+)*PRIVATE\s+KEY"#)

    // scheme://user:password@host → "user:password"
    static let urlUserInfo = make(#"\b[a-z][a-z0-9+.\-]*://([^\s/:@]+:[^\s/@]+)@"#, caseInsensitive: true)

    // ?token=…&api_key=… → the value
    static let urlTokenParameter = make(
        #"[?&#;](?:access_token|id_token|refresh_token|auth_token|token|api[_\-]?key|key|secret|client_secret|password|passwd|pwd|auth|signature|sig|session_?id|sid|x-amz-signature|x-amz-credential|x-amz-security-token)=([^&\s#;]{8,})"#,
        caseInsensitive: true
    )

    // password: value / contraseña: value / API_KEY=value / "client_secret": "value"
    static let keyValueSecret = make(
        #"(?<![\p{L}\p{N}])((?:[\p{L}\p{N}_.\-]*(?:password|passwd|passphrase|contraseña|contrasena|secret|api[_\-\s]?key|apikey|access[_\-]?key|private[_\-]?key|token|credential)[\p{L}\p{N}_\-]*)|pass|pwd|clave)["'”]?\s*(?::=|=>|[:=])\s*["'“]?([^\s"'“”,;]{3,})"#,
        caseInsensitive: true
    )

    // Authorization: Bearer <token>
    static let authorizationScheme = make(#"\b(?:bearer|basic)\s+([A-Za-z0-9\-._~+/]{20,}=*)"#, caseInsensitive: true)

    static let knownTokens: [NSRegularExpression] = [
        make(notInWord + #"sk-[A-Za-z0-9_\-]{16,}"#),                       // OpenAI / Anthropic style
        make(notInWord + #"[spr]k_(?:live|test)_[A-Za-z0-9]{10,}"#),        // Stripe
        make(notInWord + #"gh[pousr]_[A-Za-z0-9]{20,}"#),                   // GitHub
        make(notInWord + #"github_pat_[A-Za-z0-9_]{20,}"#),
        make(notInWord + #"(?:AKIA|ASIA)[A-Z0-9]{16}(?![A-Za-z0-9])"#),     // AWS access key id
        make(notInWord + #"(?:xox[a-z]|xapp)-[A-Za-z0-9\-]{10,}"#),         // Slack
        make(notInWord + #"AIza[0-9A-Za-z_\-]{30,}"#),                      // Google API key
        make(notInWord + #"glpat-[A-Za-z0-9_\-]{16,}"#),                    // GitLab
        make(notInWord + #"(?:npm|hf)_[A-Za-z0-9]{20,}"#),                  // npm / Hugging Face
        make(notInWord + #"eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}(?:\.[A-Za-z0-9_\-]*)?"#) // JWT
    ]

    static let email = make(#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}"#)

    // 13–19 digits, optionally grouped with spaces or hyphens; validated with Luhn afterwards.
    static let cardCandidate = make(#"(?<![\p{L}\p{N}.\-])\d(?:[ \-]?\d){12,22}(?![\p{L}\p{N}]|[.\-]\d)"#)

    static let ipv4 = make(
        #"(?<![\p{L}\p{N}.])(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)(?![\p{L}\p{N}]|\.\d)"#
    )
    static let versionLabelSuffix = make(#"(?<![\p{L}])(?:version|versión|ver\.?|build|release|rev\.?)\s*[:=]?\s*$"#, caseInsensitive: true)
    static let ipv6Candidate = make(#"(?<![\p{L}\p{N}:.])[A-Fa-f0-9:]{6,39}(?![\p{L}\p{N}:])"#)

    private static let phoneEnd = #"(?![\p{L}\p{N}]|[.,:/\-]\d)"#
    // +34 612 345 678, +1 (555) 123-4567
    static let phoneInternational = make(#"(?<![\p{L}\p{N}+])\+\d{1,3}(?:[ .\-]?\(?\d{1,5}\)?){1,6}"# + phoneEnd)
    // Unlabelled national numbers are only accepted in unmistakable layouts, so that dates,
    // versions, dimensions and table figures are left alone.
    static let phoneNational = make(
        #"(?<![\p{L}\p{N}.,:/\-+#(])(?:"#
            + #"(?:1[ .\-])?\(?\d{3}\)?[ .\-]\d{3}[ .\-]\d{4}"#      // (555) 123-4567, 555.123.4567
            + #"|\d{2}[ \-]\d{4}[ \-]\d{4}"#                         // 55 1234 5678
            + #"|\(\d{2,4}\)[ ]?\d{3,4}[ \-]?\d{3,4}"#               // (91) 123 4567
            + #"|[6-9]\d{2}[ \-]\d{3}[ \-]\d{3}"#                    // 612 345 678
            + #"|[6-9]\d{2}[ \-]\d{2}[ \-]\d{2}[ \-]\d{2}"#          // 612 34 56 78
            + ")" + phoneEnd
    )
    // "Tel: 5551234", "WhatsApp 5512345678" – a label makes bare digit runs unambiguous.
    static let phoneLabelled = make(
        #"(?<![\p{L}])(?:tel|telf|teléfono|telefono|phone|mobile|móvil|movil|cel|celular|whatsapp|fax)[\p{L}]{0,5}\.?\s*[:#]?\s*(\(?\d[\d ().\-]{5,18}\d)"#
            + phoneEnd,
        caseInsensitive: true
    )

    static let entropyCandidate = make(#"(?<![A-Za-z0-9+/_\-=])[A-Za-z0-9+/_\-]{24,}={0,2}(?![A-Za-z0-9+/_\-=])"#)
}
