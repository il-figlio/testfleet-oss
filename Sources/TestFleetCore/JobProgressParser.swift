import Foundation

public struct JobProgressUpdate: Sendable, Equatable {
    public let current: Int
    public let total: Int?
    public let message: String?

    public init(current: Int, total: Int?, message: String? = nil) {
        self.current = current
        self.total = total
        self.message = message
    }
}

/// Pure line parser for `testfleet job run` progress tracking.
public enum JobProgressParser {
    private static let explicitRegex = try! NSRegularExpression(
        pattern: #"^\s*PROGRESS\s+(\d+)\s*/\s*(\d+)(?:\s+(.*))?$"#,
        options: [.caseInsensitive]
    )
    private static let ratioRegex = try! NSRegularExpression(
        pattern: #"(?:\[|\b)(\d+)\s*/\s*(\d+)(?:\]|\b)"#,
        options: []
    )
    private static let xcodeTestRegex = try! NSRegularExpression(
        pattern: #"Test Case '.*' (?:passed|failed)"#,
        options: []
    )
    private static let swiftTestingRegex = try! NSRegularExpression(
        pattern: #"[✔✘]\s+Test\s+.*\s+(?:passed|failed)"#,
        options: []
    )

    public static func parse(
        line: String,
        existingCurrent: Int?,
        existingTotal: Int?
    ) -> JobProgressUpdate? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let ns = trimmed as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        // 1. Explicit protocol: `PROGRESS <current>/<total>[ <message>]`
        if let match = explicitRegex.firstMatch(in: trimmed, range: fullRange),
           let cur = Int(ns.substring(with: match.range(at: 1))),
           let tot = Int(ns.substring(with: match.range(at: 2))),
           tot > 0
        {
            var msg: String? = nil
            let msgRange = match.range(at: 3)
            if msgRange.location != NSNotFound {
                let raw = ns.substring(with: msgRange).trimmingCharacters(in: .whitespaces)
                if !raw.isEmpty { msg = raw }
            }
            return JobProgressUpdate(current: cur, total: tot, message: msg)
        }

        // 2. Ratio fallback strictly when `existingTotal` is already known and matches denominator.
        if let expectedTotal = existingTotal, expectedTotal > 0 {
            let matches = ratioRegex.matches(in: trimmed, range: fullRange)
            for match in matches {
                if let cur = Int(ns.substring(with: match.range(at: 1))),
                   let tot = Int(ns.substring(with: match.range(at: 2))),
                   tot == expectedTotal,
                   cur >= 0, cur <= tot
                {
                    return JobProgressUpdate(current: cur, total: tot, message: trimmed)
                }
            }
        }

        // 3. Xcode / Swift Testing per-test increments (both passed and failed advance the count).
        if xcodeTestRegex.firstMatch(in: trimmed, range: fullRange) != nil
            || swiftTestingRegex.firstMatch(in: trimmed, range: fullRange) != nil
        {
            return JobProgressUpdate(
                current: (existingCurrent ?? 0) + 1,
                total: existingTotal,
                message: trimmed
            )
        }

        return nil
    }
}
