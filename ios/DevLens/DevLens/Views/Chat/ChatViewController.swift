import UIKit
import SwiftUI
import UniformTypeIdentifiers

final class ChatViewController:
    UIViewController,
    UICollectionViewDataSource,
    UICollectionViewDelegate {
    private var conversation: Conversation
    private var messages: [ChatMessage] {
        get {
            conversation.messages
        }
        set {
            conversation.messages = newValue
        }
    }
    private let viewModel: GenerationViewModel
    private let membersViewModel: ConversationMembersViewModel
    private var isPreparingGeneration = false
    private var activeReplyID: UUID?
    private let collectionView: UICollectionView
    private let messageInputView = MessageInputView()
    private var renderTask: Task<Void, Never>?
    private var pendingStreamingState: GenerationViewState?
    private var shouldFollowLatest = true
    private var shouldResumeAfterScrolling = false
    private let latestButton = UIButton(type: .system)
    var onSaveConversation: ((Conversation) -> Task<Void, Error>)?
    var onInviteFriends: ((UUID) -> Void)?
    private var generationButton: UIBarButtonItem?
    private var lastSaveAt: Date?
    private var isPageVisible = false
    var conversationID: UUID { conversation.id }
    var onLoadServerConversation: (@MainActor (Conversation) async throws -> Conversation)?
    var onMarkConversationRead: (@MainActor (UUID, Int) async throws -> Void)?
    private var lastReportedReadSequence = 0
    private var isReportingReadPosition = false
    private var needsConversationSync = false
    private var isSyncingConversation = false
    private let currentUserID: UUID?
    private let sourceAttachmentsViewModel: SourceAttachmentsViewModel
    private let sourceService: any ConversationService & SourceSnapshotService
    private var sourceImportTask: Task<Void, Never>?
    private var sourceImportErrorMessage: String?
    private var pendingSearchMessageID: UUID?

    private lazy var messageRegistration = UICollectionView.CellRegistration<ChatMessageCell, ChatMessage> {
        [weak self] cell, _, message in

        let messageID = message.id
        let currentUserID = self?.currentUserID
        let isOwnMessage = message.role == .user && currentUserID != nil && message.authorID == currentUserID

        cell.configure(
            with: message,
            isOwnMessage: isOwnMessage,
            authorNickname: self?.membersViewModel.nickname(for: message.authorID),
            onShowSources: { [weak self] in
                self?.showSources(for: messageID)
            }
        )
    }

    init(
        conversation: Conversation = Conversation(),
        apiClient: any GenerationService & ConversationService & SourceSnapshotService,
        currentUserID: UUID? = nil
    ) {
        self.conversation = conversation
        self.sourceAttachmentsViewModel = SourceAttachmentsViewModel(
            importTasks: (conversation.sourceImports ?? []).filter {
                $0.conversationID == conversation.id
            }
        )
        self.currentUserID = currentUserID
        self.activeReplyID = conversation.activeGeneration?.answerMessageID
        self.viewModel = GenerationViewModel(apiClient: apiClient)
        self.membersViewModel = ConversationMembersViewModel(
            service: apiClient,
            conversationID: conversation.id
        )

        var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
        configuration.showsSeparators = false

        let layout = UICollectionViewCompositionalLayout.list(using: configuration)

        self.collectionView = UICollectionView(
            frame: .zero,
            collectionViewLayout: layout
        )

        self.sourceService = apiClient

        super.init(nibName: nil, bundle: nil)

        _ = messageRegistration
    }

    required init?(coder: NSCoder) {
        fatalError("请使用 init(messages:) 创建会话页面")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        title = "DevLens"

        view.backgroundColor = .systemBackground
        collectionView.backgroundColor = .systemBackground
        collectionView.allowsSelection = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.keyboardDismissMode = .onDrag
        collectionView.alwaysBounceVertical = true

        setupLayout()
        setupLatestButton()

        let dismissTap = UITapGestureRecognizer(
            target: self, action: #selector(dismissKeyboard)
        )

        dismissTap.cancelsTouchesInView = false
        collectionView.addGestureRecognizer(dismissTap)

        let generationButton = UIBarButtonItem(
            title: "停止",
            primaryAction: UIAction { [weak self] _ in
                guard let self else {
                    return
                }

                if self.shouldReconnectGeneration {
                    self.resumeActiveGeneration()
                } else {
                    self.viewModel.stop()
                }
            }
        )

        self.generationButton = generationButton
        let searchButton = UIBarButtonItem(
            image: UIImage(systemName: "magnifyingglass"),
            primaryAction: UIAction { [weak self] _ in
                self?.showMessageSearch()
            }
        )
        searchButton.accessibilityLabel = "搜索消息"

        if onInviteFriends != nil {
            let inviteButton = UIBarButtonItem(
                image: UIImage(systemName: "person.badge.plus"),
                primaryAction: UIAction { [weak self] _ in
                    guard let self else { return }
                    self.onInviteFriends?(self.conversation.id)
                }
            )
            inviteButton.accessibilityLabel = "邀请好友"

            navigationItem.rightBarButtonItems = [generationButton, searchButton ,inviteButton]
        } else {
            navigationItem.rightBarButtonItems = [generationButton, searchButton]
        }

        messageInputView.onSend = { [weak self] text in
            self?.appendUserMessage(text)
        }
        messageInputView.onAddFiles = { [weak self] in
            self?.showSourceFilePicker()
        }
        messageInputView.onAddGitHub = { [weak self] in
            self?.showGitHubImportPrompt()
        }
        messageInputView.onDismissFailedAttachment = { [weak self] cardID in
            self?.sourceAttachmentsViewModel.dismissFailedImport(cardID: cardID)
        }

        sourceAttachmentsViewModel.onChange = { [weak self] in
            self?.sourceAttachmentsDidChange()
        }

        renderSourceAttachments()

        viewModel.onStateChanged = { [weak self] state in
            self?.receiveState(state)
        }

        viewModel.onStopFailed = { [weak self] message in
            guard let self else {
                return
            }

            let alert = UIAlertController(
                title: "停止请求失败",
                message: message,
                preferredStyle: .alert
            )

            alert.addAction(
                UIAlertAction(title: "确定", style: .default)
            )

            self.present(alert, animated: true)
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        renderGenerationState(viewModel.state)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)

        isPageVisible = true
        scrollToSearchResultIfNeeded()
        loadMemberNamesIfNeeded()
        requestConversationSync()
        reportReadPositionIfNeeded()
        resumeSourceImportProgressIfNeeded()

        guard conversation.activeGeneration != nil,
              !viewModel.state.isLoading else {
            return
        }

        resumeActiveGeneration()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)

        isPageVisible = false
        pauseGenerationSubscription()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        followLatestIfNeeded()
        updateLatestButtonVisibility()
    }

    deinit {
        sourceImportTask?.cancel()
    }

    func collectionView(
        _ collectionView: UICollectionView,
        numberOfItemsInSection section: Int
    ) -> Int {
        messages.count
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        collectionView.dequeueConfiguredReusableCell(
            using: messageRegistration,
            for: indexPath,
            item: messages[indexPath.item]
        )
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              messages.indices.contains(indexPath.item) else {
            return nil
        }

        let text = messages[indexPath.item].text

        guard !text.isEmpty else {
            return nil
        }

        return UIContextMenuConfiguration(
            identifier: nil,
            previewProvider: nil
        ) { _ in
            let copyAction = UIAction(
                title: "复制消息",
                image: UIImage(systemName: "doc.on.doc")
            ) { _ in
                UIPasteboard.general.string = text
            }

            return UIMenu(children: [copyAction])
        }
    }

    private func setupLayout() {
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        messageInputView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(collectionView)
        view.addSubview(messageInputView)

        let safeArea = view.safeAreaLayoutGuide

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: safeArea.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: messageInputView.topAnchor),

            messageInputView.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
            messageInputView.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
            messageInputView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
    }

    private func appendUserMessage(_ rawText: String) {
        guard !isPreparingGeneration,
              !isSyncingConversation,
              !sourceImportBlocksSending,
              conversation.activeGeneration == nil else {
            return
        }

        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !text.isEmpty else {
            return
        }

        let history = messages
            .filter {
                $0.isExcludedFromContext != true
                && !$0.text.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ).isEmpty
            }
            .map { message in
                var content = message.text

                if message.role == .assistant,
                   let statusText = message.statusText {
                    content = """
                    [此问答带有状态提示：\(statusText)]
                    \(message.text)
                    """
                }

                return HistoryMessage(
                    role: message.role,
                    content: content
                )
            }

        let firstNewIndex = messages.count

        let attachments = sourceAttachmentsViewModel.readyAttachments(
            excluding: usedSourceImportIDs
        )

        let question = ChatMessage(
            role: .user,
            text: text,
            authorID: currentUserID,
            attachments: attachments
        )

        let reply = ChatMessage(
            role: .assistant,
            text: "",
            statusText: "正在保存任务..."
        )

        let request = CreateGenerationRequest(
            conversationID: conversation.id,
            requestID: UUID(),
            question: text,
            history: history,
            sourceImportIDs: attachments.isEmpty ? nil : attachments.map(\.importID)
        )

        conversation.activeGeneration = ActiveGeneration(
            request: request,
            questionMessageID: question.id,
            answerMessageID: reply.id
        )

        messages.append(question)
        messages.append(reply)

        activeReplyID = reply.id

        let questionPath = IndexPath(
            item: firstNewIndex,
            section: 0
        )
        let replyPath = IndexPath(
            item: firstNewIndex + 1,
            section: 0
        )

        shouldFollowLatest = true

        UIView.performWithoutAnimation {
            collectionView.insertItems(at: [questionPath, replyPath])
            renderSourceAttachments()
            collectionView.layoutIfNeeded()
            scrollToLatest()
        }

        resumeActiveGeneration()
    }

    @objc private func dismissKeyboard() {
        view.endEditing(true)
    }

    private func receiveState(_ state: GenerationViewState) {
        guard case .receiving = state else {
            renderTask?.cancel()
            renderTask = nil
            pendingStreamingState = nil

            renderGenerationState(state)
            return
        }

        pendingStreamingState = state

        guard renderTask == nil else {
            return
        }

        renderTask = Task{ [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                return
            }

            guard let self, !Task.isCancelled else {
                return
            }

            self.renderTask = nil

            guard let latesState = self.pendingStreamingState else {
                return
            }

            self.pendingStreamingState = nil
            self.renderGenerationState(latesState)
        }
    }

    private var isUserDragging: Bool {
        let state = collectionView.panGestureRecognizer.state
        return state == .began || state == .changed
    }

    private var bottomOffsetY: CGFloat {
        let inset = collectionView.adjustedContentInset

        return max(-inset.top, collectionView.contentSize.height - collectionView.bounds.height + inset.bottom)
    }

    private var isNearBottom: Bool {
        bottomOffsetY - collectionView.contentOffset.y <= 44
    }

    private func scrollToLatest() {
        guard !messages.isEmpty else {
            return
        }

        let target = CGPoint(
            x: collectionView.contentOffset.x,
            y: bottomOffsetY
        )

        guard abs(target.y - collectionView.contentOffset.y) > 0.5 else {
            return
        }

        collectionView.setContentOffset(target, animated: false)
    }

    private func followLatestIfNeeded() {
        guard shouldFollowLatest,
              !collectionView.isTracking,
              !isUserDragging,
              !collectionView.isDecelerating else {
            return
        }

        scrollToLatest()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        shouldFollowLatest = false
        shouldResumeAfterScrolling = false
    }

    func scrollViewDidEndDragging(
        _ scrollView: UIScrollView,
        willDecelerate decelerate: Bool
    ) {
        if decelerate {
            resumeFollowingIfNeeded()
        } else {
            finishUserScrolling()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        finishUserScrolling()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateLatestButtonVisibility()
        reportReadPositionIfNeeded()

        guard isUserDragging || scrollView.isDecelerating else {
            return
        }

        let velocityY = scrollView.panGestureRecognizer
            .velocity(in: scrollView).y

        if isUserDragging && velocityY > 0 {
            shouldResumeAfterScrolling = false
        } else if isNearBottom {
            shouldResumeAfterScrolling = true
        }

        resumeFollowingIfNeeded()
    }

    private func resumeFollowingIfNeeded() {
        guard viewModel.state.isLoading,
              !shouldFollowLatest,
              shouldResumeAfterScrolling,
              !collectionView.isTracking,
              !isUserDragging else {
            return
        }

        shouldFollowLatest = true

        if #available(iOS 17.4, *) {
            collectionView.stopScrollingAndZooming()
        }

        followLatestIfNeeded()
    }

    private func finishUserScrolling() {
        guard viewModel.state.isLoading else {
            shouldFollowLatest = false
            shouldResumeAfterScrolling = false
            return
        }

        shouldFollowLatest = shouldResumeAfterScrolling || isNearBottom
        followLatestIfNeeded()
    }

    private func setupLatestButton() {
        var configuration = UIButton.Configuration.filled()
        configuration.title = "回到最新"
        configuration.image = UIImage(systemName: "arrow.down")
        configuration.imagePadding = 6
        configuration.cornerStyle = .capsule

        latestButton.configuration = configuration
        latestButton.isHidden = true
        latestButton.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(latestButton)

        NSLayoutConstraint.activate([
            latestButton.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor,
                constant: -16
            ),
            latestButton.bottomAnchor.constraint(
                equalTo: messageInputView.topAnchor,
                constant: -12
            ),
            latestButton.heightAnchor.constraint(
                greaterThanOrEqualToConstant: 44
            )
        ])

        latestButton.addAction(
            UIAction { [weak self] _ in
                self?.jumpToLatest()
            },
            for: .touchUpInside
        )
    }

    private func jumpToLatest() {
        guard !messages.isEmpty else {
            return
        }

        shouldResumeAfterScrolling = false

        if #available(iOS 17.4, *) {
            collectionView.stopScrollingAndZooming()
        }

        shouldFollowLatest = viewModel.state.isLoading

        collectionView.layoutIfNeeded()
        scrollToLatest()
        updateLatestButtonVisibility()
    }

    private func updateLatestButtonVisibility() {
        latestButton.isHidden = messages.isEmpty || isNearBottom
    }

    private func showSources(for messageID: UUID) {
        guard let message = messages.first(
            where: { $0.id == messageID }
        ), message.role == .assistant, !message.sourceChunks.isEmpty else {
            return
        }

        view.endEditing(true)

        let sourceList = SourceListViewController(sources: message.sourceChunks)

        navigationController?.pushViewController(sourceList, animated: true)
    }

    private func showMessageSearch() {
        let searchViewModel = MessageSearchViewModel(messages: messages)
        let controller = MessageSearchViewController(viewModel: searchViewModel)
        controller.onSelectMessage = { [weak self] messageID in
            guard let self else { return }

            self.pendingSearchMessageID = messageID
            self.shouldFollowLatest = false
            self.shouldResumeAfterScrolling = false
        }
        navigationController?.pushViewController(controller, animated: true)
    }

    private func persistMessages(force: Bool) {
        let now = Date()

        if !force,
           let lastSaveAt,
           now.timeIntervalSince(lastSaveAt) < 1 {
            return
        }

        lastSaveAt = now

        let operation = saveCurrentConversation()

        Task { [weak self] in
            do {
                try await operation.value
            } catch {
                guard let self else {
                    return
                }

                let alert = UIAlertController(
                    title: "保存会话失败",
                    message: error.localizedDescription,
                    preferredStyle: .alert
                )

                alert.addAction(
                    UIAlertAction(title: "确定", style: .default)
                )

                let presenter = self.navigationController?.topViewController ?? self

                presenter.present(alert, animated: true)
            }
        }
    }

    private func saveCurrentConversation() -> Task<Void, Error> {
        conversation.updatedAt = Date()

        if let firstQuestion = messages.first(
            where: { $0.role == .user }
        ) {
            conversation.title = String(
                firstQuestion.text.prefix(20)
            )
        }

        guard let onSaveConversation else {
            return Task {
                throw ConversationStoreError.unavailable
            }
        }

        return onSaveConversation(conversation)
    }

    private func applyGenerationSnapshot(
        _ snapshot: GenerationSnapshot
    ) {
        guard var active = conversation.activeGeneration,
              snapshot.conversationID == conversation.id,
              snapshot.id == active.generationID,
              let questionIndex = messages.firstIndex(
                where: { $0.id == active.questionMessageID }
              ),
              let answerIndex = messages.firstIndex(
                where: { $0.id == active.answerMessageID }
              ) else {
            return
        }

        let question = messages[questionIndex]
        let answerSequence = messages[answerIndex].sequence

        messages[questionIndex] = ChatMessage(
            id: snapshot.questionMessageID,
            role: .user,
            text: question.text,
            authorID: question.authorID,
            attachments: question.attachments
        )
        messages[questionIndex].sequence = question.sequence

        let statusText: String?

        switch snapshot.state {
        case .queued:
            statusText = "正在排队..."

        case .running:
            statusText = snapshot.answer.isEmpty ? "正在思考..." : nil

        case .stopRequested:
            statusText = "正在停止..."

        case .completed:
            statusText = nil

        case .cancelled:
            statusText = "已停止生成。"

        case .failed:
            statusText = snapshot.errorMessage ?? "生成失败。"

        case .interrupted:
            statusText = snapshot.errorMessage ?? "生成已中断。"
        }

        messages[answerIndex] = ChatMessage(
            id: snapshot.answerMessageID,
            role: .assistant,
            text: snapshot.answer,
            sourceChunks: snapshot.sourceChunks,
            statusText: statusText
        )
        messages[answerIndex].sequence = answerSequence

        active.questionMessageID = snapshot.questionMessageID
        active.answerMessageID = snapshot.answerMessageID
        active.isConfirmed = true

        if snapshot.state.isTerminal {
            conversation.activeGeneration = nil
            activeReplyID = nil
        } else {
            conversation.activeGeneration = active
            activeReplyID = active.answerMessageID
        }

        UIView.performWithoutAnimation {
            collectionView.reconfigureItems(
                at: [
                    IndexPath(item: questionIndex, section: 0),
                    IndexPath(item: answerIndex, section: 0)
                ]
            )

            collectionView.layoutIfNeeded()
            followLatestIfNeeded()
            updateLatestButtonVisibility()
        }

        persistMessages(force: true)
    }

    private func updateReplyStatus(_ text: String) {
        guard let replyID = activeReplyID,
              let index = messages.firstIndex(
                where: { $0.id == replyID }
              ) else {
            return
        }

        messages[index].statusText = text

        UIView.performWithoutAnimation {
            collectionView.reconfigureItems(
                at: [
                    IndexPath(item: index, section: 0)
                ]
            )

            collectionView.layoutIfNeeded()
            followLatestIfNeeded()
            updateLatestButtonVisibility()
        }

        persistMessages(force: true)
    }

    private func renderGenerationState(
        _ state: GenerationViewState
    ) {
        defer {
            updateGenerationControls()
            syncConversationIfNeeded()
        }

        switch state {
        case .idle:
            return

        case .submitting:
            updateReplyStatus("正在提交任务...")

        case .connecting:
            updateReplyStatus("正在连接任务...")

        case .receiving(let snapshot):
            applyGenerationSnapshot(snapshot)

        case .finished(let snapshot):
            applyGenerationSnapshot(snapshot)

        case .submissionFailed(_, let message):
            updateReplyStatus("暂时无法确认任务是否创建成功。\n\(message)")

        case .connectionFailed(_, let message):
            updateReplyStatus("接收连接已断开，任务状态需要重新连接确认。\n\(message)")

        case .submissionRejected(let message):
            if let active = conversation.activeGeneration {
                let rejectedIDs = [
                    active.questionMessageID,
                    active.answerMessageID
                ]

                for index in messages.indices {
                    if rejectedIDs.contains(messages[index].id) {
                        messages[index].isExcludedFromContext = true
                    }
                }

                if let questionIndex = messages.firstIndex(
                    where: { $0.id == active.questionMessageID }
                ) {
                    messages[questionIndex].attachments = nil
                    collectionView.reconfigureItems(
                        at: [IndexPath(item: questionIndex, section: 0)]
                    )
                }
            }

            conversation.activeGeneration = nil

            updateReplyStatus(
                "请求未提交成功。\n\(message)"
            )

            activeReplyID = nil
        }
    }

    private var shouldReconnectGeneration: Bool {
        guard conversation.activeGeneration != nil,
              !isPreparingGeneration else {
            return false
        }

        switch viewModel.state {
        case .idle, .submissionFailed, .connectionFailed:
            return true

        default:
            return false
        }
    }

    private func updateGenerationControls() {
        let hasActiveGeneration = conversation.activeGeneration != nil

        messageInputView.setSending(isSyncingConversation || isPreparingGeneration || hasActiveGeneration || sourceImportBlocksSending)

        messageInputView.setAddingFilesEnabled(sourceImportTask == nil)

        let button = generationButton

        if shouldReconnectGeneration {
            button?.title = "重连"
            button?.isEnabled = true
        } else {
            button?.title = viewModel.isStopping ? "正在停止" : "停止"
            button?.isEnabled = !isPreparingGeneration && viewModel.canStop
        }
    }

    private func resumeActiveGeneration() {
        guard isPageVisible,
              UIApplication.shared.applicationState == .active,
              let active = conversation.activeGeneration,
              !isPreparingGeneration else {
            return
        }

        if active.isConfirmed {
            viewModel.subscribe(to: active.generationID)
            return
        }

        isPreparingGeneration = true
        updateGenerationControls()

        let operation = saveCurrentConversation()
        let request = active.request

        Task { [weak self] in
            do {
                try await operation.value

                guard let self,
                      self.conversation.activeGeneration?.generationID == request.requestID else {
                    return
                }

                self.isPreparingGeneration = false

                guard self.isPageVisible,
                      UIApplication.shared.applicationState == .active else {
                    return
                }

                self.viewModel.submit(request)
                self.updateGenerationControls()
            } catch {
                guard let self else {
                    return
                }

                self.isPreparingGeneration = false

                guard self.isPageVisible,
                      UIApplication.shared.applicationState == .active else {
                    return
                }

                self.updateReplyStatus("任务信息保存失败，尚未提交本次请求。\n" + error.localizedDescription)
                self.updateGenerationControls()
            }
        }
    }

    private func pauseGenerationSubscription() {
        renderTask?.cancel()
        renderTask = nil

        if let pendingState = pendingStreamingState {
            pendingStreamingState = nil
            renderGenerationState(pendingState)
        } else if !messages.isEmpty {
            persistMessages(force: true)
        }

        viewModel.disconnect()
    }

    @objc private func appDidEnterBackground() {
        guard isPageVisible else {
            return
        }

        pauseGenerationSubscription()
    }

    @objc private func appDidBecomeActive() {
        if isPageVisible {
            requestConversationSync()
            resumeSourceImportProgressIfNeeded()
        }

        guard isPageVisible,
              conversation.activeGeneration != nil,
              !viewModel.state.isLoading else {
            return
        }

        resumeActiveGeneration()
    }

    func requestConversationSync() {
        guard onLoadServerConversation != nil else { return }

        needsConversationSync = true
        syncConversationIfNeeded()
    }

    private func syncConversationIfNeeded() {
        guard needsConversationSync,
              isPageVisible,
              UIApplication.shared.applicationState == .active,
              !isSyncingConversation,
              !isPreparingGeneration,
              conversation.activeGeneration == nil,
              let load = onLoadServerConversation else {
            return
        }

        needsConversationSync = false
        isSyncingConversation = true
        updateGenerationControls()

        Task { [weak self] in
            guard let self else { return }

            defer {
                isSyncingConversation = false
                updateGenerationControls()
                syncConversationIfNeeded()
            }

            do {
                let restored = try await load(conversation)

                guard isPageVisible,
                      UIApplication.shared.applicationState == .active else {
                    return
                }

                let serverIDs = Set(restored.messages.map { $0.id })
                let localFailures = messages.filter {
                    $0.isExcludedFromContext == true && !serverIDs.contains($0.id)
                }
                let latestMessages = restored.messages + localFailures

                conversation.activeGeneration = restored.activeGeneration
                activeReplyID = restored.activeGeneration?.answerMessageID

                if messages != latestMessages {
                    messages = latestMessages
                    renderSourceAttachments()
                    collectionView.reloadData()
                    collectionView.layoutIfNeeded()
                    followLatestIfNeeded()
                    updateLatestButtonVisibility()
                }

                loadMemberNamesIfNeeded()
                reportReadPositionIfNeeded()
                resumeActiveGeneration()
            } catch {
                #if DEBUG
                print("会话同步失败：\(error.localizedDescription)")
                #endif
            }
        }
    }

    private func loadMemberNamesIfNeeded() {
        let authorIDs = Set(messages.compactMap { message -> UUID? in
            guard message.role == .user,
                  let authorID = message.authorID,
                  authorID != currentUserID else {
                return nil
            }

            return authorID
        })

        guard !authorIDs.isEmpty else { return }

        Task { [weak self, membersViewModel] in
            do {
                let loaded = try await membersViewModel.loadIfNeeded(for: authorIDs)
                guard loaded, let self else { return }

                let paths = self.messages.enumerated().compactMap { index, message -> IndexPath? in
                    guard message.role == .user,
                          let authorID = message.authorID,
                          authorID != self.currentUserID,
                          membersViewModel.nickname(for: authorID) != nil else {
                        return nil
                    }

                    return IndexPath(item: index, section: 0)
                }

                if !paths.isEmpty {
                    UIView.performWithoutAnimation {
                        self.collectionView.reconfigureItems(at: paths)
                    }
                }

                self.loadMemberNamesIfNeeded()
            } catch {
                #if DEBUG
                print("读取成员昵称失败：\(error.localizedDescription)")
                #endif
            }
        }
    }

    private func reportReadPositionIfNeeded() {
        guard isPageVisible,
              UIApplication.shared.applicationState == .active,
              !isReportingReadPosition,
              isNearBottom,
              let sequence = messages.compactMap({ $0.sequence }).max(),
              sequence > lastReportedReadSequence,
              let onMarkConversationRead else {
            return
        }

        isReportingReadPosition = true

        Task { [weak self] in
            guard let self else { return }

            do {
                try await onMarkConversationRead(conversationID, sequence)
                lastReportedReadSequence = sequence
                isReportingReadPosition = false
                reportReadPositionIfNeeded()
            } catch {
                isReportingReadPosition = false
                #if DEBUG
                print("上报已读位置失败：\(error.localizedDescription)")
                #endif
            }
        }
    }

    private func showGitHubImportPrompt() {
        guard sourceImportTask == nil,
              sourceAttachmentsViewModel.pendingGitHubImport == nil else {
            return
        }

        view.endEditing(true)
        let alert = UIAlertController(
            title: "导入 GitHub 仓库",
            message: "粘贴公开仓库的首页地址。",
            preferredStyle: .alert
        )

        alert.addTextField { field in
            field.placeholder = "https://github.com/owner/repo"
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(
            UIAlertAction(title: "导入", style: .default) { [weak self, weak alert] _ in
                guard let self, let text = alert?.textFields?.first?.text else { return }

                self.sourceAttachmentsViewModel.addGitHubLink(text)
                self.startSourceImports()
            }
        )
        present(alert, animated: true)
    }

    private func showSourceFilePicker() {
        guard sourceImportTask == nil else {
            return
        }

        view.endEditing(true)

        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.data],
            asCopy: true
        )

        picker.allowsMultipleSelection = true
        picker.delegate = self

        present(picker, animated: true)
    }

    private var usedSourceImportIDs: Set<UUID> {
        Set(messages.flatMap { message in
            (message.attachments ?? []).map(\.importID)
        })
    }

    private func renderSourceAttachments() {
        messageInputView.displayAttachments(
            sourceAttachmentsViewModel.displayItems(excluding: usedSourceImportIDs)
        )

        messageInputView.displaySelectedFileCount(
            sourceAttachmentsViewModel.pendingFileURLs.count
        )

        updateGenerationControls()
    }

    private var sourceImportBlocksSending: Bool {
        sourceImportTask != nil
        || sourceAttachmentsViewModel.isUploading
        || sourceAttachmentsViewModel.hasPendingSources
        || sourceAttachmentsViewModel.hasUnfinishedImports
    }

    private func startSourceImports(uploadPending: Bool = true) {
        guard sourceImportTask == nil else {
            return
        }

        let attachments = sourceAttachmentsViewModel
        let hasPendingSources = uploadPending && attachments.hasPendingSources

        guard hasPendingSources || attachments.hasUnfinishedImports else {
            return
        }

        let service = sourceService
        let currentConversation = conversation
        sourceImportErrorMessage = nil

        sourceImportTask = Task { [weak self] in
            defer {
                self?.sourceImportTask = nil
                self?.updateGenerationControls()
            }

            do {
                if hasPendingSources {
                    try await attachments.submitPendingSources(
                        conversation: currentConversation,
                        service: service
                    )
                }

                try await attachments.waitForImports(service: service)
            } catch is CancellationError {
                return
            } catch {
                self?.sourceImportErrorMessage = error.localizedDescription
                self?.presentSourceImportErrorIfNeeded()
            }
        }

        updateGenerationControls()
    }

    private func resumeSourceImportProgressIfNeeded() {
        if sourceImportErrorMessage != nil {
            presentSourceImportErrorIfNeeded()
        } else {
            startSourceImports(uploadPending: false)
        }
    }

    private func presentSourceImportErrorIfNeeded() {
        guard let message = sourceImportErrorMessage,
              isPageVisible,
              UIApplication.shared.applicationState == .active,
              presentedViewController == nil else {
            return
        }

        sourceImportErrorMessage = nil

        let hasPendingSources = sourceAttachmentsViewModel.hasPendingSources

        let alert = UIAlertController(
            title: "文件处理未完成",
            message: message,
            preferredStyle: .alert
        )

        alert.addAction(
            UIAlertAction(
                title: hasPendingSources ? "重试提交" : "重新连接",
                style: .default
            ) { [weak self] _ in
                self?.startSourceImports()
            }
        )

        if hasPendingSources {
            alert.addAction(
                UIAlertAction(
                    title: "移除待提交项",
                    style: .destructive
                ) { [weak self] _ in
                    self?.sourceAttachmentsViewModel.discardPendingSources()
                    self?.startSourceImports(uploadPending: false)
                }
            )
        }

        alert.addAction(
            UIAlertAction(title: "稍后", style: .cancel) { [weak self] _ in
                self?.sourceImportErrorMessage = message
            }
        )

        present(alert, animated: true)
    }

    private func sourceAttachmentsDidChange() {
        renderSourceAttachments()

        let snapshots = sourceAttachmentsViewModel.importTasks

        guard (conversation.sourceImports ?? []) != snapshots else {
            return
        }

        conversation.sourceImports = snapshots
        persistMessages(force: true)
    }

    private func scrollToSearchResultIfNeeded() {
        guard let messageID = pendingSearchMessageID else { return }
        pendingSearchMessageID = nil

        guard let index = messages.firstIndex(where: { $0.id == messageID }) else {
            return
        }

        collectionView.layoutIfNeeded()
        collectionView.scrollToItem(
            at: IndexPath(item: index, section: 0),
            at: .top,
            animated: false
        )
        updateLatestButtonVisibility()
    }
}

extension ChatViewController: UIDocumentPickerDelegate {
    func documentPicker(
        _ controller: UIDocumentPickerViewController,
        didPickDocumentsAt urls: [URL]
    ) {
        sourceAttachmentsViewModel.addFiles(urls)

        controller.dismiss(animated: true) { [weak self] in
            self?.startSourceImports()
        }
    }
}


#Preview("会话列表") {
    UINavigationController(
        rootViewController: ChatViewController(
            conversation: Conversation(
                messages: [
                    ChatMessage(
                        role: .user,
                        text: "为什么取消后还要检查状态？"
                    ),
                    ChatMessage(
                        role: .assistant,
                        text: "取消是协作式的，需要主动检查状态。"
                    )
                ]
            ),
            apiClient: APIClient()
        )
    )
}
