import UIKit

final class SourceDetailView: UIView {
    private let pathLabel = UILabel()
    private let contentTextView = UITextView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
        setupLayout()
    }

    required init?(coder: NSCoder) {
        fatalError("请使用代码创建 SourceDetailView")
    }

    func display(
        path: String,
        locationText: String,
        contentText: String,
        isDocument: Bool
    ) {
        pathLabel.text = "\(path)\n\(locationText)"
        contentTextView.text = contentText

        if isDocument {
            contentTextView.font = .preferredFont(forTextStyle: .body)
        } else {
            let font = UIFont.monospacedSystemFont(
                ofSize: 14,
                weight: .regular
            )
            contentTextView.font = UIFontMetrics(
                forTextStyle: .body
            ).scaledFont(for: font)
        }
    }

    private func setupViews() {
        backgroundColor = .systemBackground

        pathLabel.numberOfLines = 0
        pathLabel.font = .preferredFont(forTextStyle: .subheadline)
        pathLabel.textColor = .secondaryLabel
        pathLabel.adjustsFontForContentSizeCategory = true

        contentTextView.isEditable = false
        contentTextView.isSelectable = true
        contentTextView.backgroundColor = .secondarySystemBackground
        contentTextView.textColor = .label
        contentTextView.adjustsFontForContentSizeCategory = true
        contentTextView.textContainerInset = UIEdgeInsets(
            top: 12,
            left: 8,
            bottom: 12,
            right: 8
        )
    }

    private func setupLayout() {
        pathLabel.translatesAutoresizingMaskIntoConstraints = false
        contentTextView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(pathLabel)
        addSubview(contentTextView)

        let safeArea = safeAreaLayoutGuide

        NSLayoutConstraint.activate([
            pathLabel.topAnchor.constraint(
                equalTo: safeArea.topAnchor,
                constant: 12
            ),
            pathLabel.leadingAnchor.constraint(
                equalTo: safeArea.leadingAnchor,
                constant: 16
            ),
            pathLabel.trailingAnchor.constraint(
                equalTo: safeArea.trailingAnchor,
                constant: -16
            ),
            contentTextView.topAnchor.constraint(
                equalTo: pathLabel.bottomAnchor,
                constant: 12
            ),
            contentTextView.leadingAnchor.constraint(
                equalTo: safeArea.leadingAnchor,
                constant: 16
            ),
            contentTextView.trailingAnchor.constraint(
                equalTo: safeArea.trailingAnchor,
                constant: -16
            ),
            contentTextView.bottomAnchor.constraint(
                equalTo: safeArea.bottomAnchor,
                constant: -12
            )
        ])
    }
}
