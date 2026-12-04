import Foundation

nonisolated struct SourceAttachmentItem: Identifiable, Equatable {
    enum Style: Equatable {
        case pending
        case working
        case ready
        case failed
    }

    let id: String
    let fileName: String
    let statusText: String
    let style: Style
}
