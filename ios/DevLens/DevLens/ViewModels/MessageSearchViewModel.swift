import Foundation

struct MessageSearchViewModel {
    struct Result {
        let id: UUID
        let role: ChatRole
        let preview: String
    }

    private let messages: [ChatMessage]
    private(set) var results: [Result] = []

    init(messages: [ChatMessage]) {
        self.messages = messages
    }

    mutating func search(_ text: String) {
        let keyword = text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !keyword.isEmpty else {
            results = []
            return
        }

        results = messages.reversed().compactMap { message in
            guard let match = message.text.localizedStandardRange(of: keyword) else {
                return nil
            }

            let preview = String(message.text[match.lowerBound...].prefix(120))
            return Result(id: message.id, role: message.role, preview: preview)
        }
    }
}
