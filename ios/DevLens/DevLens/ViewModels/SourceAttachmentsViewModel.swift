import Foundation

@MainActor
final class SourceAttachmentsViewModel {
    private(set) var pendingFileURLs: [URL] = []
    private(set) var importTasks: [SourceImportSnapshot] = []
    private(set) var isUploading = false
    private(set) var uploadingFileURL: URL?
    private var uploadRequestIDs: [URL: UUID] = [:]
    private(set) var pendingGitHubImport: CreateGitHubImportRequest?

    var hasPendingSources: Bool {
        !pendingFileURLs.isEmpty || pendingGitHubImport != nil
    }

    var uploadingFileName: String? {
        uploadingFileURL?.lastPathComponent
    }

    private var isWaitingForImports = false

    var onChange: (() -> Void)?

    var hasUnfinishedImports: Bool {
        importTasks.contains { !$0.state.isTerminal }
    }

    init(importTasks: [SourceImportSnapshot] = []) {
        self.importTasks = importTasks
    }

    func addFiles(_ urls: [URL]) {
        for url in urls {
            if !pendingFileURLs.contains(url) {
                pendingFileURLs.append(url)
            }
        }

        onChange?()
    }

    func addGitHubLink(_ rawURL: String) {
        let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, pendingGitHubImport == nil else { return }

        pendingGitHubImport = CreateGitHubImportRequest(url: url, requestID: UUID())
        onChange?()
    }

    func submitPendingSources(
        conversation: Conversation,
        service: any SourceSnapshotService & ConversationService
    ) async throws {
        guard !isUploading, hasPendingSources else {
            return
        }

        isUploading = true
        onChange?()

        defer {
            isUploading = false
            uploadingFileURL = nil
            onChange?()
        }

        let summary = try await service.createConversation(
            CreateConversationRequest(
                id: conversation.id,
                title: conversation.title,
                sourceSnapshotID: conversation.sourceSnapshotID
            )
        )

        guard summary.id == conversation.id,
              summary.sourceSnapshotID == conversation.sourceSnapshotID else {
            throw APIError.invalidResponse
        }

        try Task.checkCancellation()

        if let request = pendingGitHubImport {
            let snapshot = try await service.createGitHubImport(
                conversationID: conversation.id,
                request: request
            )
            guard snapshot.id == request.requestID,
                  snapshot.conversationID == conversation.id else {
                throw APIError.invalidResponse
            }

            importTasks.append(snapshot)
            pendingGitHubImport = nil
            onChange?()
        }

        let files = pendingFileURLs

        for fileURL in files {
            try Task.checkCancellation()

            uploadingFileURL = fileURL
            onChange?()

            let requestID = uploadRequestIDs[fileURL] ?? UUID()
            uploadRequestIDs[fileURL] = requestID

            let snapshot = try await service.uploadSourceFile(
                conversationID: conversation.id,
                requestID: requestID,
                fileURL: fileURL
            )

            guard snapshot.id == requestID,
                  snapshot.conversationID == conversation.id else {
                throw APIError.invalidResponse
            }

            importTasks.append(snapshot)
            pendingFileURLs.removeAll { $0 == fileURL }
            uploadRequestIDs.removeValue(forKey: fileURL)
            onChange?()
        }
    }

    func waitForImports(
        service: any SourceSnapshotService
    ) async throws {
        guard !isWaitingForImports else {
            return
        }

        isWaitingForImports = true
        defer { isWaitingForImports = false }

        while hasUnfinishedImports {
            try Task.checkCancellation()
            try await refreshImports(service: service)

            if hasUnfinishedImports {
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func refreshImports(
        service: any SourceSnapshotService
    ) async throws {
        let unfinishedTasks = importTasks.filter {
            !$0.state.isTerminal
        }

        for task in unfinishedTasks {
            try Task.checkCancellation()

            let snapshot = try await service.getSourceImport(
                id: task.id
            )

            guard snapshot.id == task.id,
                  snapshot.conversationID == task.conversationID else {
                throw APIError.invalidResponse
            }

            guard let index = importTasks.firstIndex(
                where: { $0.id == task.id }
            ) else {
                continue
            }

            importTasks[index] = snapshot
            onChange?()
        }
    }

    func readyAttachments(excluding usedIDs: Set<UUID>) -> [MessageAttachment] {
        importTasks.filter {
            $0.state == .ready && !usedIDs.contains($0.id)
        }.map {
            MessageAttachment(importID: $0.id, fileName: $0.fileName)
        }
    }

    func displayItems(excluding userIDs: Set<UUID>) -> [SourceAttachmentItem] {
        let pendingItems = pendingFileURLs.map { url in
            let isCurrentUpload = uploadingFileURL == url

            return SourceAttachmentItem(
                id: "local:\(url.absoluteString)",
                fileName: url.lastPathComponent,
                statusText: isCurrentUpload ? "正在上传..." : "待上传",
                style: isCurrentUpload ? .working : .pending
            )
        }

        let visibleTasks = importTasks.filter { !userIDs.contains($0.id) }
        let taskItems = visibleTasks.map { task in
            let statusText: String
            let style: SourceAttachmentItem.Style

            switch task.state {
            case .queued:
                statusText = "等待处理"
                style = .working
            case .parsing:
                statusText = "正在解析…"
                style = .working
            case .indexing:
                statusText = "正在准备资料…"
                style = .working
            case .ready:
                statusText = "已加入会话"
                style = .ready
            case .failed:
                statusText = task.errorMessage ?? "导入失败"
                style = .failed
            }

            return SourceAttachmentItem(
                id: "import:\(task.id.uuidString)",
                fileName: task.fileName,
                statusText: statusText,
                style: style
            )
        }

        let linkItems: [SourceAttachmentItem]
        if let request = pendingGitHubImport {
            linkItems = [
                SourceAttachmentItem(
                    id: request.requestID.uuidString,
                    fileName: request.url,
                    statusText: isUploading ? "正在提交..." : "待提交",
                    style: isUploading ? .working : .pending
                )
            ]
        } else {
            linkItems = []
        }

        return pendingItems + taskItems + linkItems
    }

    func dismissFailedImport(cardID: String) {
        guard let index = importTasks.firstIndex(where: {
            $0.state == .failed && "import:\($0.id.uuidString)" == cardID
        }) else { return }

        importTasks.remove(at: index)
        onChange?()
    }

    func discardPendingSources() {
        guard !isUploading else {
            return
        }

        pendingFileURLs.removeAll()
        uploadRequestIDs.removeAll()
        pendingGitHubImport = nil
        onChange?()
    }
}
