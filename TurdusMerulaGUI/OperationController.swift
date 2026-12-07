import Combine
import Foundation

final class OperationController: ObservableObject {
    static let shared = OperationController()

    @Published private(set) var isRunning = false
    @Published private(set) var progress: Double?
    @Published private(set) var statusText = "尚未运行"

    private var process: Process?
    private var runID: UUID?
    private var handledBootRunID: UUID?

    private static let percentageRegex = try! NSRegularExpression(
        pattern: "([0-9]{1,3}(?:\\.[0-9]+)?)\\s*%"
    )

    @discardableResult
    func start(
        scriptURL: URL,
        title: String,
        removeScriptOnCompletion: Bool = false
    ) -> Bool {
        guard process == nil else {
            statusText = "已有操作正在运行"
            return false
        }

        let task = Process()
        let output = Pipe()
        let input = Pipe()
        let currentRunID = UUID()

        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = [scriptURL.path]
        task.standardOutput = output
        task.standardError = output
        task.standardInput = input
        input.fileHandleForWriting.closeFile()

        process = task
        runID = currentRunID
        handledBootRunID = nil
        isRunning = true
        progress = nil
        statusText = "正在执行: \(title)"

        var pendingOutput = Data()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let normalizedData = Data(data.map { $0 == 0x0d ? 0x0a : $0 })
            pendingOutput.append(normalizedData)

            while let newline = pendingOutput.firstIndex(of: 0x0a) {
                let lineData = pendingOutput.prefix(upTo: newline)
                let count = pendingOutput.distance(from: pendingOutput.startIndex, to: newline) + 1
                pendingOutput.removeFirst(count)
                let line = String(decoding: lineData, as: UTF8.self)
                self?.parse(line: line, runID: currentRunID)
            }
        }

        task.terminationHandler = { [weak self] finished in
            output.fileHandleForReading.readabilityHandler = nil
            let status = finished.terminationStatus

            if removeScriptOnCompletion {
                try? FileManager.default.removeItem(at: scriptURL)
            }

            DispatchQueue.main.async {
                guard let self = self, self.runID == currentRunID else { return }
                self.process = nil
                self.runID = nil
                self.isRunning = false

                if status == 0 {
                    self.progress = 1
                    self.statusText = "\(title)完成"
                } else {
                    self.statusText = "\(title)失败，退出码: \(status)"
                }
            }
        }

        do {
            try task.run()
            return true
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            process = nil
            runID = nil
            isRunning = false
            statusText = "无法启动: \(error.localizedDescription)"
            return false
        }
    }

    private func handleBootUpdated(runID: UUID) {
        guard self.runID == runID, handledBootRunID != runID else { return }
        handledBootRunID = runID

        do {
            _ = try createDesktopAlias()
            let message = "刷机完成！引导文件在用户目录下名为boot.command，并在桌面创建了快捷方式，自行引导启动！"
            LogStore.shared.append(message)
            statusText = message
        } catch {
            let message = "刷机完成，但桌面替身创建失败: \(error.localizedDescription)"
            LogStore.shared.append(message)
            statusText = message
        }
    }

    private func createDesktopAlias() throws -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let bootURL = home.appendingPathComponent("Boot.command")
        let desktop = home.appendingPathComponent("Desktop", isDirectory: true)
        var aliasURL = desktop.appendingPathComponent("Boot.command 替身")

        try FileManager.default.createDirectory(
            at: desktop,
            withIntermediateDirectories: true,
            attributes: nil
        )

        if FileManager.default.fileExists(atPath: aliasURL.path) {
            let values = try? aliasURL.resourceValues(
                forKeys: [.isAliasFileKey, .isSymbolicLinkKey]
            )
            if values?.isAliasFile == true || values?.isSymbolicLink == true {
                try FileManager.default.removeItem(at: aliasURL)
            } else {
                var index = 2
                repeat {
                    aliasURL = desktop.appendingPathComponent("Boot.command 替身 \(index)")
                    index += 1
                } while FileManager.default.fileExists(atPath: aliasURL.path)
            }
        }

        let bookmark = try bootURL.bookmarkData(
            options: .suitableForBookmarkFile,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        try URL.writeBookmarkData(bookmark, to: aliasURL)
        return aliasURL
    }

    private func parse(line: String, runID: UUID) {
        let cleanLine = line
            .replacingOccurrences(of: "\r", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanLine.isEmpty else { return }

        if cleanLine == "__TURDUS_BOOT_UPDATED__" {
            DispatchQueue.main.async {
                self.handleBootUpdated(runID: runID)
            }
            return
        }

        let range = NSRange(cleanLine.startIndex..., in: cleanLine)
        let match = Self.percentageRegex.firstMatch(in: cleanLine, range: range)
        var parsedProgress: Double?

        if let match = match,
           let valueRange = Range(match.range(at: 1), in: cleanLine),
           let value = Double(cleanLine[valueRange]) {
            parsedProgress = min(max(value / 100, 0), 1)
        }

        DispatchQueue.main.async {
            guard self.runID == runID else { return }
            if let parsedProgress = parsedProgress {
                self.progress = parsedProgress
            } else {
                self.statusText = cleanLine
            }
        }
    }
}
