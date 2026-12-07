import UIKit

final class MessageSearchViewController: UITableViewController, UISearchResultsUpdating, UISearchControllerDelegate {
    private var viewModel: MessageSearchViewModel
    private let searchController = UISearchController(searchResultsController: nil)
    var onSelectMessage: ((UUID) -> Void)?
    private var selectedMessageID: UUID?

    init(viewModel: MessageSearchViewModel) {
        self.viewModel = viewModel
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("请使用 init(viewModel:) 创建消息搜索页")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        title = "搜索消息"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "MessageSearchCell")
        tableView.allowsSelection = true

        searchController.searchBar.placeholder = "输入消息关键词"
        searchController.searchResultsUpdater = self
        searchController.delegate = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.hidesNavigationBarDuringPresentation = false
        definesPresentationContext = true
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false

        updateSearchResults(for: searchController)
    }

    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        viewModel.search(text)

        if viewModel.results.isEmpty {
            var configuration = UIContentUnavailableConfiguration.empty()
            configuration.text = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "输入关键词搜索" : "没有找到匹配的消息"
            contentUnavailableConfiguration = configuration
        } else {
            contentUnavailableConfiguration = nil
        }

        tableView.reloadData()
    }

    override func tableView(
        _ tableView: UITableView,
        numberOfRowsInSection section: Int
    ) -> Int {
        viewModel.results.count
    }

    override func tableView(
        _ tableView: UITableView,
        cellForRowAt indexPath: IndexPath
    ) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(
            withIdentifier: "MessageSearchCell", for: indexPath
        )
        let result = viewModel.results[indexPath.row]

        var content = UIListContentConfiguration.subtitleCell()
        content.text = result.role == .assistant ? "DevLens" : "用户消息"
        content.secondaryText = result.preview
        content.secondaryTextProperties.numberOfLines = 3
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator

        return cell
    }

    override func tableView(
        _ tableView: UITableView,
        didSelectRowAt indexPath: IndexPath
    ) {
        guard selectedMessageID == nil, viewModel.results.indices.contains(indexPath.row) else {
            return
        }

        selectedMessageID = viewModel.results[indexPath.row].id

        if searchController.isActive {
            searchController.isActive = false
        } else {
            returnToChat()
        }
    }

    func didDismissSearchController(_ searchController: UISearchController) {
        returnToChat()
    }

    private func returnToChat() {
        guard let messageID = selectedMessageID,
              let navigationController,
              navigationController.topViewController === self else {
            return
        }

        selectedMessageID = nil
        onSelectMessage?(messageID)
        navigationController.popViewController(animated: true)
    }
}
