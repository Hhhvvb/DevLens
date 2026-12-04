import UIKit

final class SourceAttachmentsView: UIView {
    private let scrollView = UIScrollView()
    private let cards = UIStackView()
    private var items: [SourceAttachmentItem] = []
    var onDismissFailedAttachment: ((String) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)

        isHidden = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.scrollsToTop = false

        cards.axis = .horizontal
        cards.spacing = 8

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        cards.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        scrollView.addSubview(cards)

        let content = scrollView.contentLayoutGuide
        let frameGuide = scrollView.frameLayoutGuide

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            cards.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            cards.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            cards.topAnchor.constraint(equalTo: content.topAnchor),
            cards.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            cards.heightAnchor.constraint(equalTo: frameGuide.heightAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("请使用代码创建附件视图")
    }

    func display(_ items: [SourceAttachmentItem]) {
        guard self.items != items else { return }
        self.items = items

        for card in cards.arrangedSubviews {
            card.removeFromSuperview()
        }

        for item in items {
            let card = SourceAttachmentCardView(item: item) { [weak self] in
                self?.onDismissFailedAttachment?(item.id)
            }
            cards.addArrangedSubview(card)
            let width: CGFloat = item.style == .failed ? 232: 200
            card.widthAnchor.constraint(equalToConstant: width).isActive = true
        }

        isHidden = items.isEmpty
    }
}

final class SourceAttachmentCardView: UIView {
    init(item: SourceAttachmentItem, onDismiss: (() -> Void)? = nil) {
        super.init(frame: .zero)

        let symbol: String
        switch item.style {
        case .pending: symbol = "doc"
        case .working: symbol = "arrow.triangle.2.circlepath"
        case .ready: symbol = "checkmark.circle.fill"
        case .failed: symbol = "exclamationmark.circle.fill"
        }

        let accent: UIColor = item.style == .failed ? .systemRed : .systemIndigo
        backgroundColor = accent.withAlphaComponent(0.10)
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: 8, leading: 10, bottom: 8, trailing: 10
        )

        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.tintColor = accent
        icon.contentMode = .scaleAspectFit

        let name = UILabel()
        name.text = item.fileName
        name.textColor = .label
        name.font = .preferredFont(forTextStyle: .subheadline)
        name.adjustsFontForContentSizeCategory = true
        name.lineBreakMode = .byTruncatingMiddle

        let status = UILabel()
        status.text = item.statusText
        status.textColor = .secondaryLabel
        status.font = .preferredFont(forTextStyle: .caption1)
        status.adjustsFontForContentSizeCategory = true
        status.numberOfLines = 2

        let labels = UIStackView(arrangedSubviews: [name, status])
        labels.axis = .vertical
        labels.spacing = 2

        let row = UIStackView(arrangedSubviews: [icon, labels])
        row.alignment = .center
        row.spacing = 8

        if item.style == .failed, let onDismiss {
            let closeButton = UIButton(type: .system)
            var configuration = UIButton.Configuration.plain()
            configuration.image = UIImage(systemName: "xmark")
            configuration.baseForegroundColor = .secondaryLabel
            closeButton.configuration = configuration
            closeButton.accessibilityLabel = "关闭 \(item.fileName) 的失败提示"

            closeButton.addAction(
                UIAction { _ in onDismiss() },
                for: .touchUpInside
            )
            row.addArrangedSubview(closeButton)

            NSLayoutConstraint.activate([
                closeButton.widthAnchor.constraint(equalToConstant: 44),
                closeButton.heightAnchor.constraint(equalToConstant: 44)
            ])
        }

        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        let margins = layoutMarginsGuide
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            row.topAnchor.constraint(equalTo: margins.topAnchor),
            row.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("请使用代码创建附件卡片")
    }
}
