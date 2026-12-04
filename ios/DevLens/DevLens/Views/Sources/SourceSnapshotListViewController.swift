import UIKit

final class SourceSnapshotListViewController: UITableViewController {
    private let viewModel: SourceSnapshotListViewModel
    private var loadTask: Task<Void, Never>?

    var onSelect: ((SourceSnapshotSummary) -> Void)?

    init(viewModel: SourceSnapshotListViewModel) {
        self.viewModel = viewModel
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("请使用 init(viewModel:) 创建源码列表")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        title = "选择源码"

        tableView.register(
            UITableViewCell.self,
            forCellReuseIdentifier: "SourceSnapshotCell"
        )

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "刷新",
            primaryAction: UIAction { [weak self] _ in
                self?.reloadSources()
            }
        )
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadSources()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        loadTask?.cancel()
    }

    override func tableView(
        _ tableView: UITableView,
        numberOfRowsInSection section: Int
    ) -> Int {
        viewModel.snapshots.count
    }

    override func tableView(
        _ tableView: UITableView,
        cellForRowAt indexPath: IndexPath
    ) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(
            withIdentifier: "SourceSnapshotCell",
            for: indexPath
        )

        let snapshot = viewModel.snapshots[indexPath.row]

        var content = cell.defaultContentConfiguration()
        content.text = snapshot.name
        content.image = UIImage(systemName: "doc.text")
        content.imageProperties.tintColor = .systemIndigo

        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator

        return cell
    }

    override func tableView(
        _ tableView: UITableView,
        didSelectRowAt indexPath: IndexPath
    ) {
        tableView.deselectRow(
            at: indexPath,
            animated: true
        )

        let snapshot = viewModel.snapshots[indexPath.row]
        onSelect?(snapshot)
    }

    private func reloadSources() {
        loadTask?.cancel()

        loadTask = Task { [weak self] in
            await self?.loadSources()
        }
    }

    private func loadSources() async {
        tableView.allowsSelection = false
        contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading()

        do {
            try await viewModel.load()
            try Task.checkCancellation()

            tableView.reloadData()

            if viewModel.snapshots.isEmpty {
                var configuration = UIContentUnavailableConfiguration.empty()

                configuration.text = "还没有导入源码"
                configuration.secondaryText = "导入源码后，可以在这里选择并创建会话。"

                contentUnavailableConfiguration = configuration
            } else {
                contentUnavailableConfiguration = nil
            }

            tableView.allowsSelection = true
        } catch is CancellationError {
            return
        } catch {
            var configuration = UIContentUnavailableConfiguration.empty()

            configuration.text = "无法加载源码"
            configuration.secondaryText = error.localizedDescription

            contentUnavailableConfiguration = configuration
        }
    }
}
