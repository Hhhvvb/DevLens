import Foundation

nonisolated enum SourceImportState: String, Codable {
    case queued
    case parsing
    case indexing
    case ready
    case failed

    var isTerminal: Bool {
        self == .ready || self == .failed
    }
}

nonisolated struct SourceImportSnapshot: Codable, Identifiable, Equatable {
    let id: UUID
    let conversationID: UUID
    let fileName: String
    let state: SourceImportState
    let sourceSnapshotID: UUID?
    let errorMessage: String?

    enum CodingKeys: String, CodingKey {
        case id
        case conversationID = "conversation_id"
        case fileName = "file_name"
        case state
        case sourceSnapshotID = "source_snapshot_id"
        case errorMessage = "error_message"
    }
}

nonisolated struct CreateGitHubImportRequest: Encodable {
    let url: String
    let requestID: UUID

    enum CodingKeys: String, CodingKey {
        case url
        case requestID = "request_id"
    }
}
