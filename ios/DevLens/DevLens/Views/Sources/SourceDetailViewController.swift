import UIKit
import SwiftUI

final class SourceDetailViewController: UIViewController {
    private let viewModel: SourceChunkViewModel
    private let sourceView = SourceDetailView()

    init(source: SourceChunk) {
        self.viewModel = SourceChunkViewModel(source: source)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("请使用 init(source:) 创建源码详情")
    }

    override func loadView() {
        view = sourceView
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        title = viewModel.title

        sourceView.display(
            path: viewModel.path,
            locationText: viewModel.locationText,
            contentText: viewModel.contentText,
            isDocument: viewModel.isDocument
        )
    }
}

#Preview("源码详情") {
    UINavigationController(
        rootViewController: SourceDetailViewController(
            source: SourceChunk(
                path: "示例目录/Example.swift",
                startLine: 10,
                endLine: 14,
                content: """
                    func greet() {
                        let message = "Hello"

                        print(message)
                    }
                """
            )
        )
    )
}
