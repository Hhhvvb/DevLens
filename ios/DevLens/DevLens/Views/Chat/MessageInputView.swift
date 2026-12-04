import UIKit
import SwiftUI

final class MessageInputView: UIView {
    private let textField = UITextField()
    private let sendButton = UIButton(type: .system)
    private let addButton = UIButton(type: .system)
    private let sourceAttachmentsView = SourceAttachmentsView()
    private var isSending = false

    var onSend: ((String) -> Void)?
    var onAddFiles: (() -> Void)?
    var onAddGitHub: (() -> Void)?
    var onDismissFailedAttachment: ((String) -> Void)? {
        didSet {
            sourceAttachmentsView.onDismissFailedAttachment = onDismissFailedAttachment
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)

        setupViews()

        textField.addAction(
            UIAction { [weak self] _ in self?.updateSendButton() },
            for: .editingChanged
        )
        updateSendButton()

        sendButton.addAction(
            UIAction { [weak self] _ in
                self?.send()
            },
            for: .touchUpInside
        )
        addButton.menu = UIMenu(children: [
            UIAction(title: "上传文件", image: UIImage(systemName: "doc")) { [weak self] _ in
                self?.onAddFiles?()
            },
            UIAction(title: "导入 GitHub 仓库", image: UIImage(systemName: "link")) { [weak self] _ in
                self?.onAddGitHub?()
            }
        ])
        addButton.showsMenuAsPrimaryAction = true
    }

    required init?(coder: NSCoder) {
        fatalError("请使用代码创建 MessageInputView")
    }

    private func setupViews() {
        backgroundColor = .systemBackground

        var addStyle = UIButton.Configuration.tinted()
        addStyle.image = UIImage(systemName: "plus")
        addStyle.cornerStyle = .capsule
        addStyle.baseForegroundColor = .systemIndigo
        addStyle.baseBackgroundColor = .systemIndigo
        addButton.configuration = addStyle
        addButton.accessibilityLabel = "添加资源"

        textField.placeholder = "问问 Devlens"
        textField.borderStyle = .none
        textField.font = .preferredFont(forTextStyle: .body)
        textField.adjustsFontForContentSizeCategory = true
        textField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var sendStyle = UIButton.Configuration.filled()
        sendStyle.image = UIImage(systemName: "arrow.up")
        sendStyle.cornerStyle = .capsule
        sendStyle.baseBackgroundColor = .systemIndigo
        sendStyle.baseForegroundColor = .white
        sendButton.configuration = sendStyle
        sendButton.accessibilityLabel = "发送消息"

        let row = UIStackView(arrangedSubviews: [addButton, textField, sendButton])
        row.alignment = .center
        row.spacing = 8
        row.backgroundColor = .secondarySystemBackground
        row.layer.cornerRadius = 28
        row.layer.cornerCurve = .continuous
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: 6, leading: 6, bottom: 6, trailing: 6
        )

        let contentStack = UIStackView(
            arrangedSubviews: [sourceAttachmentsView, row]
        )
        contentStack.axis = .vertical
        contentStack.spacing = 8
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(contentStack)

        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(
                equalTo: leadingAnchor,
                constant: 16
            ),
            contentStack.trailingAnchor.constraint(
                equalTo: trailingAnchor,
                constant: -16
            ),
            contentStack.topAnchor.constraint(
                equalTo: topAnchor,
                constant: 10
            ),
            contentStack.bottomAnchor.constraint(
                equalTo: bottomAnchor,
                constant: -10
            ),
            addButton.widthAnchor.constraint(
                equalToConstant: 44
            ),
            addButton.heightAnchor.constraint(
                equalToConstant: 44
            ),
            sendButton.widthAnchor.constraint(equalToConstant: 44),
            sendButton.heightAnchor.constraint(
                equalToConstant: 44
            ),
            textField.heightAnchor.constraint(
                greaterThanOrEqualToConstant: 44
            )
        ])
    }

    private func send() {
        let text = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        guard !text.isEmpty, let onSend else {
            return
        }

        onSend(text)
        textField.text = ""
        updateSendButton()
    }

    func setSending(_ isSending: Bool) {
        self.isSending = isSending
        updateSendButton()
    }

    private func updateSendButton() {
        let text = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        sendButton.isEnabled = !isSending && !text.isEmpty
    }

    func displaySelectedFileCount(_ count: Int) {
        addButton.accessibilityValue = count > 0 ? "\(count) 个待上传文件" : nil
    }

    func displayAttachments(_ items: [SourceAttachmentItem]) {
        sourceAttachmentsView.display(items)
    }

    func setAddingFilesEnabled(_ isEnabled: Bool) {
        addButton.isEnabled = isEnabled
    }
}

#Preview("消息输入区") {
    let controller = UIViewController()
    controller.view.backgroundColor = .systemBackground

    let inputView = MessageInputView()
    inputView.translatesAutoresizingMaskIntoConstraints = false

    inputView.onSend = { text in
        print("待发送：\(text)")
    }

    controller.view.addSubview(inputView)

    NSLayoutConstraint.activate([
        inputView.leadingAnchor.constraint(
            equalTo: controller.view.safeAreaLayoutGuide.leadingAnchor,
            constant: 16
        ),
        inputView.trailingAnchor.constraint(
            equalTo: controller.view.safeAreaLayoutGuide.trailingAnchor,
            constant: -16
        ),
        inputView.centerYAnchor.constraint(
            equalTo: controller.view.centerYAnchor
        ),
    ])

    return controller
}
