import Foundation
import CoreTransferable
import UniformTypeIdentifiers

struct PaperDrag: Codable, Transferable {
    let ids: Set<UUID>

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "com.lljjcc426.ai4paper.paper-selection"))
            .visibility(.ownProcess)
    }
}

enum LibraryRemoval {
    case folder(Folder), trash(Set<UUID>), purge(Set<UUID>)

    var title: String {
        switch self {
        case .folder(let folder): return "删除文件夹「\(folder.name)」？"
        case .trash(let ids): return "将 \(ids.count) 篇论文移到回收站？"
        case .purge(let ids): return "从书库彻底移除 \(ids.count) 篇论文？"
        }
    }

    var detail: String {
        switch self {
        case .folder: return "保留所有论文，子文件夹会移到上一层。没有其他所属文件夹的论文可在「未分类」中找到。"
        case .trash: return "可以从回收站恢复论文、译文和标记。将移除待发送的相关附件和引文，保留对话记录、草稿文字和导入前的原文件。"
        case .purge: return "应用内的 PDF 副本、索引和译文将移到 Mac 废纸篓，阅读标记和文件夹关联将清除。保留历史对话和导入前的原文件。此操作无法在应用内撤销。"
        }
    }

    var action: String {
        switch self {
        case .folder: return "删除文件夹"
        case .trash: return "移到回收站"
        case .purge: return "彻底移除"
        }
    }
}

extension Shelf {
    func contains(_ paper: Paper) -> Bool {
        switch self {
        case .all: return paper.inLibrary
        case .starred: return paper.inLibrary && paper.starred
        case .unfiled: return paper.inLibrary && paper.folder == nil
        case .folder(let id): return paper.inLibrary && paper.folderIDs.contains(id)
        case .archived: return paper.trashedAt == nil && paper.archived
        case .trash: return paper.trashedAt != nil
        }
    }

    var folderID: UUID? {
        if case .folder(let id) = self { return id }
        return nil
    }
}

extension Library {
    struct FolderRow: Identifiable {
        let folder: Folder
        let path: String
        let depth: Int
        let hasChildren: Bool
        var id: UUID { folder.id }
    }

    func folderRows(collapsed: Set<UUID> = []) -> [FolderRow] {
        let children = Dictionary(grouping: folders, by: \.parent)
        var rows = [FolderRow]()
        func append(_ parent: UUID?, path: String, depth: Int) {
            for child in children[parent] ?? [] {
                let name = path + child.name
                rows.append(FolderRow(folder: child, path: name, depth: depth, hasChildren: children[child.id] != nil))
                if !collapsed.contains(child.id) { append(child.id, path: name + " / ", depth: depth+1) }
            }
        }
        append(nil, path: "", depth: 0)
        return rows
    }

    mutating func removeFolder(_ folder: Folder) {
        for i in papers.indices where papers[i].folderIDs.contains(folder.id) {
            papers[i].folderIDs.removeAll { $0 == folder.id }
        }
        for i in folders.indices where folders[i].parent == folder.id { folders[i].parent = folder.parent }
        folders.removeAll { $0.id == folder.id }
    }

    mutating func moveToTrash(_ ids: Set<UUID>) {
        for i in papers.indices where ids.contains(papers[i].id) { papers[i].trashedAt = Date() }
        // Leave sent messages and project links intact for restoration.
        func detach(_ chat: inout Conversation) {
            if let id = chat.reader, ids.contains(id) { chat.reader = nil }
            chat.attachments.removeAll { ids.contains($0) }
            chat.quotes.removeAll { ids.contains($0.paperID) }
        }
        for i in chats.indices { detach(&chats[i]) }
        if browsing != nil { detach(&browsing!) }
    }
}

extension Workspace {
    func editPapers(_ ids: Set<UUID>, _ edit: (inout Paper) -> Void) {
        var data = library
        for i in data.papers.indices where ids.contains(data.papers[i].id) { edit(&data.papers[i]) }
        library = data
        save()
    }

    func file(_ ids: Set<UUID>, in folder: UUID) {
        editPapers(ids) { paper in
            if !paper.folderIDs.contains(folder) { paper.folderIDs.append(folder) }
            paper.archived = false
        }
    }

    func remove(_ request: LibraryRemoval) {
        switch request {
        case .folder(let folder):
            library.removeFolder(folder)
            if shelf == .folder(folder.id) { shelf = folder.parent.map(Shelf.folder) ?? .all }
        case .trash(let ids):
            guard !ids.contains(where: { layoutProgress[$0] != nil || translating == $0 }) else {
                error = "论文正在重排或翻译，请结束任务后再删除。"
                return
            }
            library.moveToTrash(ids)
        case .purge(let ids):
            let manager = FileManager.default
            do {
                for paper in library.papers where paper.trashedAt != nil && ids.contains(paper.id) {
                    let id = paper.id
                    // Only app-owned copies. Never derive a path from the imported filename.
                    for type in ["previous.reflow.json", "reflow.json", "json", "pdf"] {
                        let url = files.url(id, type: type)
                        if manager.fileExists(atPath: url.path) { try manager.trashItem(at: url, resultingItemURL: nil) }
                    }
                    library.papers.removeAll { $0.id == id }
                    library.highlights?[id] = nil
                    library.projectOrder?.removeAll { $0 == id }
                    for i in library.chats.indices where library.chats[i].projectID == id { library.chats[i].projectID = nil }
                    if library.browsing?.projectID == id { library.browsing?.projectID = nil }
                }
            } catch { self.error = "移到系统废纸篓失败。\(error.localizedDescription)" }
        }
        save()
        if case .trash(let ids) = request, let id = reader.paperID, ids.contains(id) { restoreReader() }
    }
}
