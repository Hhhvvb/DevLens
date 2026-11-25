import Foundation

@MainActor
final class SourceAttachmentsViewModel {
    private(set) var pendingFileURLs: [URL] = []

    func addFiles(_ urls: [URL]) {
        for url in urls {
            if !pendingFileURLs.contains(url) {
                pendingFileURLs.append(url)
            }
        }
    }
}
