import Foundation

@MainActor
struct SourceChunkViewModel {
    private let source: SourceChunk

    init(source: SourceChunk) {
        self.source = source
    }

    var path: String {
        source.path
    }

    var isDocument: Bool {
        source.sourceKind == "document" || source.pageNumber != nil
    }

    var title: String {
        isDocument ? "文档片段" : "源码片段"
    }

    var locationText: String {
        if isDocument {
            if let pageNumber = source.pageNumber {
                return "第 \(pageNumber) 页"
            }

            return "文档摘录"
        }

        return "第 \(source.startLine)–\(source.endLine) 行"
    }

    var contentText: String {
        if isDocument {
            return source.content
        }

        let lines = source.content.components(separatedBy: "\n")
        var numberedLines: [String] = []

        for (offset, line) in lines.enumerated() {
            let lineNumber = source.startLine + offset
            numberedLines.append("\(lineNumber) \(line)")
        }

        return numberedLines.joined(separator: "\n")
    }
}
