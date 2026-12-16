import Foundation

@Observable
final class SSHConfigStore {
    private(set) var entries: [SSHConfigEntry] = []
    private(set) var configFiles: [URL] = []
    /// 마지막으로 읽거나 쓴 시점의 파일 수정 시각. 앱 밖에서 파일이 바뀌었는지 볼 때 씁니다.
    @ObservationIgnored private var fileStamps: [URL: Date] = [:]

    init() {
        load()
    }

    func load() {
        entries = SSHConfigParser.parseAll()
        configFiles = SSHConfigParser.configFiles()
        fileStamps = Self.stamps(for: configFiles)
    }

    /// 설정 파일이 앱 밖에서 바뀌었으면 다시 읽습니다.
    /// 앱을 켠 뒤 다른 곳에서 고친 내용을 메모리의 옛 내용으로 덮어쓰지 않도록, 저장 전과 항목을 열 때 부릅니다.
    /// 파일과 Host 가 같은 항목은 id 를 그대로 두어 목록 선택이 풀리지 않게 합니다.
    func reloadIfChangedOnDisk() {
        let files = SSHConfigParser.configFiles()
        guard files != configFiles || Self.stamps(for: files) != fileStamps else { return }

        var previous = entries
        entries = SSHConfigParser.parseAll().map { fresh in
            guard let index = previous.firstIndex(where: { $0.sourceFile == fresh.sourceFile && $0.host == fresh.host }) else {
                return fresh
            }
            let old = previous.remove(at: index)
            return SSHConfigEntry(id: old.id, host: fresh.host, directives: fresh.directives,
                                  sourceFile: fresh.sourceFile, comment: fresh.comment, commented: fresh.commented)
        }
        configFiles = files
        fileStamps = Self.stamps(for: files)
    }

    func update(_ entry: SSHConfigEntry) {
        reloadIfChangedOnDisk()
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        let oldFile = entries[index].sourceFile
        entries[index] = entry
        saveFile(for: entry.sourceFile)
        if oldFile != entry.sourceFile {
            saveFile(for: oldFile)
        }
    }

    func add(_ entry: SSHConfigEntry) {
        reloadIfChangedOnDisk()
        entries.append(entry)
        saveFile(for: entry.sourceFile)
    }

    func delete(_ id: UUID) {
        reloadIfChangedOnDisk()
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        let file = entry.sourceFile
        entries.removeAll { $0.id == id }
        saveFile(for: file)
    }

    func toggleComment(_ id: UUID) {
        reloadIfChangedOnDisk()
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].commented.toggle()
        saveFile(for: entries[index].sourceFile)
    }

    func moveEntry(_ id: UUID, direction: Int) {
        reloadIfChangedOnDisk()
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let file = entries[index].sourceFile
        // Find entries in the same file to determine file-local ordering
        let fileIndices = entries.indices.filter { entries[$0].sourceFile == file }
        guard let localPos = fileIndices.firstIndex(of: index) else { return }
        let targetLocalPos = localPos + direction
        guard fileIndices.indices.contains(targetLocalPos) else { return }
        let targetIndex = fileIndices[targetLocalPos]
        entries.swapAt(index, targetIndex)
        saveFile(for: file)
    }

    func moveEntries(_ ids: Set<UUID>, to targetFile: URL) {
        reloadIfChangedOnDisk()
        var affectedFiles: Set<URL> = [targetFile]
        for id in ids {
            guard let index = entries.firstIndex(where: { $0.id == id }) else { continue }
            affectedFiles.insert(entries[index].sourceFile)
            entries[index].sourceFile = targetFile
        }
        for file in affectedFiles {
            saveFile(for: file)
        }
    }

    private func saveFile(for fileURL: URL) {
        let fileEntries = entries.filter { $0.sourceFile == fileURL }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let mainConfig = home.appendingPathComponent(".ssh/config")

        if fileURL == mainConfig {
            let header = preserveMainConfigHeader(fileURL)
            let body = SSHConfigParser.serialize(fileEntries)
            try? (header + body).write(to: fileURL, atomically: true, encoding: .utf8)
        } else {
            let content = SSHConfigParser.serialize(fileEntries)
            try? content.write(to: fileURL, atomically: true, encoding: .utf8)
        }
        fileStamps[fileURL] = Self.stamps(for: [fileURL])[fileURL]
    }

    private static func stamps(for files: [URL]) -> [URL: Date] {
        var result: [URL: Date] = [:]
        for file in files {
            let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
            result[file] = attributes?[.modificationDate] as? Date
        }
        return result
    }

    private func preserveMainConfigHeader(_ fileURL: URL) -> String {
        guard let existing = try? String(contentsOf: fileURL, encoding: .utf8) else { return "" }
        var headerLines: [String] = []
        for line in existing.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("host ") { break }
            headerLines.append(line)
        }
        if !headerLines.isEmpty && !(headerLines.last?.isEmpty ?? true) {
            headerLines.append("")
        }
        return headerLines.joined(separator: "\n")
    }
}
