import Foundation

@MainActor
final class SourceSnapshotListViewModel {
    private let service: any SourceSnapshotService

    private(set) var snapshots: [SourceSnapshotSummary] = []

    init(service: any SourceSnapshotService) {
        self.service = service
    }

    func load() async throws {
        let snapshots = try await service.listSourceSnapshots()

        try Task.checkCancellation()

        self.snapshots = snapshots
    }
}
