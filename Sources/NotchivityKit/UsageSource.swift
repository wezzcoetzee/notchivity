import Foundation

/// Which coding subscription a reading came from.
public enum UsageProvider: String, CaseIterable, Sendable {
    case claude, codex, grok, antigravity

    public var name: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .grok: return "Grok Build"
        case .antigravity: return "Antigravity"
        }
    }

    /// The CLI that signs in to this provider.
    public var command: String { self == .antigravity ? "agy" : rawValue }
}

/// One place to read usage from. A source returns no readings at all when its tool is not
/// installed or signed in, so the dashboard only shows providers the user actually uses.
public protocol UsageSource: Sendable {
    /// `previous` lets a source keep its last good reading when this poll fails.
    func fetch(previous: [AccountUsage]) async -> [AccountUsage]
}
