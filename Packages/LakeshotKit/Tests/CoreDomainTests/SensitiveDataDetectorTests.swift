import AnnotationCanvas
import CoreDomain
import CoreGraphics
import Foundation
import Testing

@Suite("SensitiveDataDetector")
struct SensitiveDataDetectorTests {
    private let detector = SensitiveDataDetector()

    private func found(_ text: String) -> [String] {
        detector.matches(in: text).map { "\($0.category.rawValue):\($0.text)" }
    }

    // MARK: Emails

    @Test("Emails: detected, tight to the address")
    func emails() {
        #expect(found("Contact maria.lopez@lakeshot.dev today") == ["email:maria.lopez@lakeshot.dev"])
        #expect(found("a+tag@mail.example.co.uk, b_c@x.io.") == ["email:a+tag@mail.example.co.uk", "email:b_c@x.io"])
    }

    @Test("Emails: handles, retina assets and decorators are ignored", arguments: [
        "Thanks @maria for the review",
        "icon@2x.png and logo@3x.png",
        "@MainActor final class Foo",
        "price @ 3.50 each"
    ])
    func notEmails(text: String) {
        #expect(found(text).isEmpty)
    }

    // MARK: Phone numbers

    @Test("Phone numbers: international, national layouts and labelled digits", arguments: [
        ("Call +34 612 345 678 now", "+34 612 345 678"),
        ("US +1 (555) 123-4567", "+1 (555) 123-4567"),
        ("Office (555) 123-4567 ext", "(555) 123-4567"),
        ("555-123-4567", "555-123-4567"),
        ("MX 55 1234 5678", "55 1234 5678"),
        ("Móvil 612 345 678", "612 345 678"),
        ("Tel: 55512345", "55512345"),
        ("WhatsApp 5512345678", "5512345678")
    ])
    func phones(text: String, expected: String) {
        #expect(found(text) == ["phoneNumber:\(expected)"])
    }

    @Test("Phone numbers: dates, times, versions, dimensions and plain figures are ignored", arguments: [
        "Updated 2026-12-19 10:30:45",
        "19/12/2026 and 12.19.2026",
        "2020-2024 roadmap",
        "Version 120.0.6099.129",
        "1920×1080 and 1920x1080 @ 60 FPS",
        "Total 1,234,567.89 USD",
        "Order 1234567890",
        "Timestamp 1766102400",
        "100 200 300 400",
        "ISBN 978-3-16-148410-0"
    ])
    func notPhones(text: String) {
        #expect(found(text).isEmpty)
    }

    // MARK: Card numbers

    @Test("Card numbers: Luhn-valid numbers with or without separators", arguments: [
        ("Card 4111 1111 1111 1111 exp 12/27", "4111 1111 1111 1111"),
        ("5500-0000-0000-0004", "5500-0000-0000-0004"),
        ("amex 378282246310005", "378282246310005"),
        ("4242424242424242", "4242424242424242")
    ])
    func cards(text: String, expected: String) {
        #expect(found(text) == ["creditCard:\(expected)"])
    }

    @Test("Card numbers: Luhn failures and non-card digit runs are ignored", arguments: [
        "4111 1111 1111 1112",
        "1234 5678 9012 3456",
        "0000 0000 0000 0000",
        "Tracking 9400111899223197428490",
        "Account 1234567890123"
    ])
    func notCards(text: String) {
        #expect(!found(text).contains { $0.hasPrefix("creditCard") })
    }

    @Test("Luhn checksum")
    func luhn() {
        #expect(SensitiveDataDetector.passesLuhn("4111 1111 1111 1111"))
        #expect(SensitiveDataDetector.passesLuhn("79927398713"))
        #expect(!SensitiveDataDetector.passesLuhn("79927398714"))
        #expect(!SensitiveDataDetector.passesLuhn(""))
    }

    // MARK: IP addresses

    @Test("IP addresses: IPv4 and IPv6", arguments: [
        ("ssh root@203.0.113.42", "203.0.113.42"),
        ("Server 192.168.1.20:8080 up", "192.168.1.20"),
        ("inet6 2001:0db8:85a3:0000:0000:8a2e:0370:7334", "2001:0db8:85a3:0000:0000:8a2e:0370:7334"),
        ("addr fe80::1ff:fe23:4567:890a", "fe80::1ff:fe23:4567:890a")
    ])
    func ipAddresses(text: String, expected: String) {
        #expect(found(text).contains("ipAddress:\(expected)"))
    }

    @Test("IP addresses: versions, loopback, masks, times and MACs are ignored", arguments: [
        "Version 10.15.7.1 installed",
        "macOS v14.2.1.0",
        "Build: 1.2.3.4",
        "listening on 127.0.0.1 and 0.0.0.0",
        "netmask 255.255.255.0",
        "Chrome 120.0.6099.129",
        "section 1.2.3 and 999.1.1.1",
        "at 12:30:45 on ::1",
        "ether aa:bb:cc:dd:ee:ff",
        "std::vector<int> a::b"
    ])
    func notIPAddresses(text: String) {
        #expect(found(text).isEmpty)
    }

    // MARK: URLs with credentials

    @Test("URLs: only the credentials or the token value are covered")
    func credentialURLs() {
        #expect(found("postgres://admin:s3cr3tPass@db.internal:5432/app") == ["credentialURL:admin:s3cr3tPass"])
        #expect(found("https://api.example.com/v1?user=7&access_token=9f8e7d6c5b4a3210&x=1") == ["credentialURL:9f8e7d6c5b4a3210"])
        #expect(found("https://maps.example.com/js?key=AIzaSyA1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q") == ["credentialURL:AIzaSyA1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q"])
    }

    @Test("URLs: ordinary links are ignored", arguments: [
        "https://github.com/MainLake/Lakeshot/pull/42",
        "http://localhost:8080/path?page=2&sort=asc",
        "https://example.com/docs?key=en&code=200",
        "https://example.com/a/b/c/index.html#section-2"
    ])
    func ordinaryURLs(text: String) {
        #expect(found(text).isEmpty)
    }

    // MARK: Keys and tokens

    @Test("Tokens: known prefixes, JWT, bearer and high-entropy strings", arguments: [
        "sk-proj-A1b2C3d4E5f6G7h8I9j0K1l2",
        "sk-ant-api03-Zx9Yw8Vu7Ts6Rq5Po4Nm3Lk2",
        "sk_test_EXAMPLEnotarealkey",
        "ghp_R8kT2mQ9xW4vB7nL3pZ6sD1fH5jC0aYeUiOq",
        "gho_16C7e42F292c6912E7710c838347Ae178B4a",
        "github_pat_11ABCDEFG0aBcDeFgHiJkL_mNoPqRsTuVwXyZ",
        "AKIAIOSFODNN7EXAMPLE",
        "xoxb-EXAMPLE-not-a-real-token",
        "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c",
        "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
        "Zm9vYmFyMTIzNDU2Nzg5MEFCQ0RFRkdISUpLTE1OT1A="
    ])
    func tokens(token: String) {
        #expect(found("value \(token) end") == ["secretToken:\(token)"])
    }

    @Test("Tokens: Authorization header covers only the credential")
    func bearer() {
        #expect(found("Authorization: Bearer abc123def456ghi789jkl012") == ["secretToken:abc123def456ghi789jkl012"])
    }

    @Test("Tokens: hashes, UUIDs, identifiers, paths and words are ignored", arguments: [
        "commit f264e47a9c1b2d3e4f5a6b7c8d9e0f1a2b3c4d5e",
        "sha256 e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "id 550e8400-e29b-41d4-a716-446655440000",
        "applicationDidFinishLaunchingWithOptions",
        "base64EncodedStringWithOptions2Data1",
        "Packages/LakeshotKit/Sources/MacSystemBridge/File2.swift",
        "feature/auto-redaction-of-sensitive-data-v2",
        "LakeshotFeatureVerificationTests2026",
        "task-management-system-design-document",
        "AKIA is an AWS prefix and sk- an OpenAI one",
        "Supercalifragilisticexpialidocious123"
    ])
    func notTokens(text: String) {
        #expect(found(text).isEmpty)
    }

    // MARK: password / api_key pairs

    @Test("Key-value secrets: only the value is covered", arguments: [
        ("password: hunter2", "password:hunter2"),
        ("Password = \"Tr0ub4dor&3\"", "password:Tr0ub4dor&3"),
        ("contraseña: MiClave123", "password:MiClave123"),
        ("Contrasena:abc123", "password:abc123"),
        ("DB_PASSWORD=p@ssw0rd!", "password:p@ssw0rd!"),
        ("pwd: qwerty", "password:qwerty"),
        ("clave: Segura2026", "password:Segura2026"),
        ("api_key=abcd1234efgh", "secretToken:abcd1234efgh"),
        ("\"apiKey\": \"Q1w2E3r4T5y6\"", "secretToken:Q1w2E3r4T5y6"),
        ("AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", "secretToken:wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"),
        ("client_secret: 9f8e7d6c5b4a3210", "secretToken:9f8e7d6c5b4a3210")
    ])
    func keyValueSecrets(text: String, expected: String) {
        #expect(found(text) == [expected])
    }

    @Test("Key-value secrets: prose, masked values, counters and code are ignored", arguments: [
        "Password: must contain 8 characters",
        "Password: ••••••••",
        "password: ********",
        "max_tokens=1024 total_tokens: 583",
        "token: expired",
        "api_key = os.getenv(\"KEY\")",
        "let token = getToken()",
        "API_KEY=${API_KEY}",
        "password: <your-password>",
        "palabra clave: marketing",
        "bypass: enabled",
        "Forgot password? Reset it"
    ])
    func notKeyValueSecrets(text: String) {
        #expect(found(text).isEmpty)
    }

    // MARK: Private keys

    @Test("PEM private key spanning several OCR lines becomes one region; certificates are ignored")
    func pemBlocks() {
        func line(_ text: String, _ row: Int) -> SensitiveTextFragment {
            SensitiveTextFragment(text: text, normalizedRect: CGRect(x: 0.1, y: 0.1 * CGFloat(row), width: 0.6, height: 0.05))
        }
        let regions = detector.detect(in: [
            line("Deploy key below", 1),
            line("-----BEGIN OPENSSH PRIVATE KEY-----", 2),
            line("b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW", 3),
            line("QyNTUxOQAAACDx8ZQk3mF0Yb1o5hQzJ2V7p9XcR4nT6uW8yA1bC3dE5g==", 4),
            line("-----END OPENSSH PRIVATE KEY-----", 5),
            line("Keep it safe", 6)
        ])
        #expect(regions.count == 1)
        #expect(regions.first?.category == .privateKey)
        let rect = regions[0].normalizedRect
        #expect(abs(rect.minY - 0.2) < 0.0001 && abs(rect.maxY - 0.55) < 0.0001)

        #expect(found("-----BEGIN RSA PRIVATE KEY----- MIIEow -----END RSA PRIVATE KEY-----").count == 1)
        #expect(found("-----BEGIN CERTIFICATE-----").isEmpty)
        #expect(found("-----BEGIN PUBLIC KEY-----").isEmpty)
    }

    // MARK: Composition

    @Test("Several findings on one line never overlap and keep reading order")
    func multipleMatchesPerLine() {
        let text = "maria@lakeshot.dev / +34 612 345 678 / 203.0.113.42 / password: hunter2"
        let matches = detector.matches(in: text)
        #expect(matches.map(\.category) == [.email, .phoneNumber, .ipAddress, .password])
        for (a, b) in zip(matches, matches.dropFirst()) {
            #expect(a.range.upperBound <= b.range.lowerBound)
        }
    }

    @Test("Regions use the resolver for the match range, or interpolate along the line without one")
    func regionRects() {
        let text = "mail: ab@cd.io ok" // 17 characters, match at offsets 6..<14
        let lineRect = CGRect(x: 0.1, y: 0.2, width: 0.34, height: 0.05)

        let interpolated = detector.detect(in: [SensitiveTextFragment(text: text, normalizedRect: lineRect)])
        #expect(interpolated.count == 1)
        #expect(abs(interpolated[0].normalizedRect.minX - 0.22) < 0.0001)
        #expect(abs(interpolated[0].normalizedRect.width - 0.16) < 0.0001)

        let tight = CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.02)
        let resolved = detector.detect(in: [
            SensitiveTextFragment(text: text, normalizedRect: lineRect) { range in
                text[range] == "ab@cd.io" ? tight : nil
            }
        ])
        #expect(resolved.map(\.normalizedRect) == [tight])
        #expect(resolved.map(\.matchedText) == ["ab@cd.io"])
    }

    @Test("Summary wording")
    func summary() {
        func region(_ category: SensitiveDataCategory) -> SensitiveRegion {
            SensitiveRegion(category: category, normalizedRect: .zero, matchedText: "")
        }
        #expect([SensitiveRegion]().redactionSummary == "Nothing sensitive found")
        #expect([region(.email), region(.secretToken), region(.email), region(.email)].redactionSummary == "Redacted 3 emails, 1 token")
        #expect([region(.ipAddress), region(.ipAddress), region(.creditCard)].redactionSummary == "Redacted 1 card number, 2 IP addresses")
    }

    @Test("Planner adds a margin, clamps to the image and skips regions that are already covered")
    func planner() {
        let region = SensitiveRegion(category: .email, normalizedRect: CGRect(x: 0.0, y: 0.5, width: 0.2, height: 0.05), matchedText: "a@b.co")
        let size = CGSize(width: 2000, height: 1000)
        let plan = AutoRedactionPlanner.plan(regions: [region], imageSize: size)
        #expect(plan.items.count == 1 && plan.covered == [region])
        let box = plan.items[0].boundingRect
        #expect(plan.items[0].tool == .redact)
        #expect(box.minX == 0 && box.maxX > 0.2 && box.minY < 0.5 && box.maxY > 0.55)
        #expect(box.contains(region.normalizedRect))

        let second = AutoRedactionPlanner.plan(regions: [region], imageSize: size, existingItems: plan.items)
        #expect(second.items.isEmpty)
        #expect(!AnnotationTool.toolbarCases.contains(.redact))
    }
}
