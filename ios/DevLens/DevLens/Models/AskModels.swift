import Foundation

nonisolated struct HistoryMessage: Codable {
    let role: ChatRole
    let content: String
}

nonisolated struct AskRequest: Encodable {
    let question: String
    let history: [HistoryMessage]

    init(
        question: String,
        history: [HistoryMessage] = []
    ) {
        self.question = question
        self.history = history
    }
}

nonisolated struct AskResponse: Decodable {
    let question: String
    let answer: String
    let sources: [String]
    let sourceChunks: [SourceChunk]
}

nonisolated struct StreamDelta: Decodable {
    let text: String
}

nonisolated struct StreamFailture: Decodable {
    let message: String
}

nonisolated struct StreamDone: Decodable {
    let sources: [String]
    let sourceChunks: [SourceChunk]

    enum CodingKeys: String, CodingKey {
        case sources
        case sourceChunks = "source_chunks"
    }
}

nonisolated struct SourceChunk: Codable, Equatable {
    let path: String
    let startLine: Int
    let endLine: Int
    let content: String
    let pageNumber: Int?
    let sourceKind: String?

    init(
        path: String,
        startLine: Int,
        endLine: Int,
        content: String,
        pageNumber: Int? = nil,
        sourceKind: String? = nil
    ) {
        self.path = path
        self.startLine = startLine
        self.endLine = endLine
        self.content = content
        self.pageNumber = pageNumber
        self.sourceKind = sourceKind
    }

    enum CodingKeys: String, CodingKey {
        case path
        case startLine = "start_line"
        case endLine = "end_line"
        case content
        case pageNumber = "page_number"
        case sourceKind = "source_kind"
    }
}
