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

    func uploadSourceFile(
        conversationID: UUID,
        requestID: UUID,
        fileURL: URL
    ) async throws -> SourceImportSnapshot

    func getSourceImport(
        id: UUID
    ) async throws -> SourceImportSnapshot

    func createGitHubImport(
        conversationID: UUID,
        request: CreateGitHubImportRequest
    ) async throws -> SourceImportSnapshot
}
