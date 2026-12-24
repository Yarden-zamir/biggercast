import Foundation

/// What a backup leaves out on purpose, listed so no feature looks forgotten.
enum BackupExclusion: CaseIterable, Sendable {
    case extensions, credentials

    var title: String {
        switch self {
        case .extensions: String(localized: "Extensions")
        case .credentials: String(localized: "Passwords & API Keys")
        }
    }

    var symbol: String {
        switch self {
        case .extensions: "puzzlepiece.extension.fill"
        case .credentials: "key.fill"
        }
    }

    var tint: IconTint {
        switch self {
        case .extensions: .green
        case .credentials: .gray
        }
    }

    var detail: String {
        switch self {
        case .extensions:
            String(localized: "Extensions are third-party code, so they and their data stay on this Mac.")
        case .credentials: String(localized: "Kept in this Mac's Keychain and never written to a file.")
        }
    }
}
