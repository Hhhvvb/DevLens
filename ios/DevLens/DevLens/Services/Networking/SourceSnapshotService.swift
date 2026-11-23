import Foundation

@MainActor
protocol SourceSnapshotService {
    func listSourceSnapshots() async throws -> [SourceSnapshotSummary]
}
