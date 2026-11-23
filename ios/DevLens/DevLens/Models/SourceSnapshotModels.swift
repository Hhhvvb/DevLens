import Foundation

nonisolated struct SourceSnapshotSummary: Decodable, Identifiable {
    let id: UUID
    let name: String
}
