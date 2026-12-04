import Foundation

nonisolated enum ChatRole: String, Codable {
    case user
    case assistant
}

nonisolated struct MessageAttachment: Codable, Equatable {
    let importID: UUID
    let fileName: String

    enum CodingKeys: String, CodingKey {
        case importID = "import_id"
        case fileName = "file_name"
    }
}

nonisolated struct ChatMessage: Identifiable, Codable, Equatable {
    let id: UUID
    let role: ChatRole
    let authorID: UUID?
    var text: String
    var sourceChunks: [SourceChunk]
    var statusText: String?
    var isExcludedFromContext: Bool?
    var sequence: Int?
    var attachments: [MessageAttachment]?

    init(
        id: UUID = UUID(),
        role: ChatRole,
        text: String,
        sourceChunks: [SourceChunk] = [],
        statusText: String? = nil,
        authorID: UUID? = nil,
        attachments: [MessageAttachment]? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.sourceChunks = sourceChunks
        self.statusText = statusText
        self.authorID = authorID
        self.attachments = attachments
    }
}
