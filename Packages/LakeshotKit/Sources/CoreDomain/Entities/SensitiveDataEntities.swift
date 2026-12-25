import CoreGraphics
import Foundation

/// Kinds of sensitive data Auto-Redact can recognise in captured text.
public enum SensitiveDataCategory: String, Sendable, CaseIterable, Codable {
    case email
    case phoneNumber
    case creditCard
    case ipAddress
    case credentialURL
    case secretToken
    case password
    case privateKey

    /// Lower-case noun used in user-facing summaries ("3 emails", "1 token").
    public func noun(count: Int) -> String {
        let plural = count != 1
        switch self {
        case .email: return plural ? "emails" : "email"
        case .phoneNumber: return plural ? "phone numbers" : "phone number"
        case .creditCard: return plural ? "card numbers" : "card number"
        case .ipAddress: return plural ? "IP addresses" : "IP address"
        case .credentialURL: return plural ? "URL credentials" : "URL credential"
        case .secretToken: return plural ? "tokens" : "token"
        case .password: return plural ? "passwords" : "password"
        case .privateKey: return plural ? "private keys" : "private key"
        }
    }
}

/// A sensitive match inside a single string, before it is mapped to image coordinates.
public struct SensitiveTextMatch: Sendable, Equatable {
    public let category: SensitiveDataCategory
    public let range: Range<String.Index>
    public let text: String

    public init(category: SensitiveDataCategory, range: Range<String.Index>, text: String) {
        self.category = category
        self.range = range
        self.text = text
    }
}

/// A sensitive area of an image in top-left normalized [0...1] coordinates.
public struct SensitiveRegion: Sendable, Equatable {
    public let category: SensitiveDataCategory
    public let normalizedRect: CGRect
    public let matchedText: String

    public init(category: SensitiveDataCategory, normalizedRect: CGRect, matchedText: String) {
        self.category = category
        self.normalizedRect = normalizedRect
        self.matchedText = matchedText
    }
}

/// A piece of recognised text (normally one OCR line) with its top-left normalized rectangle.
///
/// `rectResolver` lets the OCR adapter return a tight rectangle for a sub-range of `text`
/// (e.g. Vision's `boundingBox(for:)`). Without it the rectangle is interpolated
/// proportionally along the line, which is only approximate for proportional fonts.
public struct SensitiveTextFragment {
    public let text: String
    public let normalizedRect: CGRect
    private let rectResolver: ((Range<String.Index>) -> CGRect?)?

    public init(
        text: String,
        normalizedRect: CGRect,
        rectResolver: ((Range<String.Index>) -> CGRect?)? = nil
    ) {
        self.text = text
        self.normalizedRect = normalizedRect
        self.rectResolver = rectResolver
    }

    public func rect(for range: Range<String.Index>) -> CGRect {
        if let resolved = rectResolver?(range), resolved.width > 0, resolved.height > 0 {
            return resolved
        }
        let total = max(1, text.count)
        let lower = text.distance(from: text.startIndex, to: range.lowerBound)
        let length = text.distance(from: range.lowerBound, to: range.upperBound)
        return CGRect(
            x: normalizedRect.minX + normalizedRect.width * CGFloat(lower) / CGFloat(total),
            y: normalizedRect.minY,
            width: normalizedRect.width * CGFloat(length) / CGFloat(total),
            height: normalizedRect.height
        )
    }
}

public extension Array where Element == SensitiveRegion {
    /// "Redacted 3 emails, 1 token", or "Nothing sensitive found" when empty.
    var redactionSummary: String {
        guard !isEmpty else { return "Nothing sensitive found" }
        let parts: [String] = SensitiveDataCategory.allCases.compactMap { category in
            let count = self.filter { $0.category == category }.count
            return count > 0 ? "\(count) \(category.noun(count: count))" : nil
        }
        return "Redacted " + parts.joined(separator: ", ")
    }
}
