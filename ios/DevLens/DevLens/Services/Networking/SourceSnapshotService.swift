import Foundation

@MainActor
protocol SourceSnapshotService {
    func listSourceSnapshots() async throws -> [SourceSnapshotSummary]

    func listConversationSources(
        conversationID: UUID
    ) async throws -> [SourceSnapshotSummary]

    func addConversationSource(
        conversationID: UUID,
        sourceSnapshotID: UUID
    ) async throws
}
