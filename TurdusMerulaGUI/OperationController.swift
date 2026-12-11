import AppKit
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

    // 状态更新节流，避免刷机输出密集时每行都触发一次 SwiftUI 重绘
    private var pendingStatus: String?
    private var pendingProgress: Double?
    private var updateScheduled = false

    // 保留最近若干行日志，用于失败后归因分析
    private let recentLinesLock = NSLock()
    private var recentLines: [String] = []
    private static let maxRecentLines = 300

    private static let percentageRegex = try! NSRegularExpression(
        pattern: "([0-9]{1,3}(?:\\.[0-9]+)?)\\s*%"
    )

    @discardableResult
    func start(
        scriptURL: URL,
        title: String,
        removeScriptOnCompletion: Bool = false,
        onSuccess: (() -> Void)? = nil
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
        pendingStatus = nil
        pendingProgress = nil
        recentLinesLock.lock()
        recentLines.removeAll()
        recentLinesLock.unlock()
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
                    onSuccess?()
                } else {
                    let analysis = FailureAnalyzer.analyze(
                        exitCode: status,
                        lines: self.snapshotRecentLines()
                    )
                    self.statusText = "\(title)失败：\(analysis.summary)"
                    self.showFailureAlert(title: title, analysis: analysis)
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

        recentLinesLock.lock()
        recentLines.append(cleanLine)
        if recentLines.count > Self.maxRecentLines {
            recentLines.removeFirst(recentLines.count - Self.maxRecentLines)
        }
        recentLinesLock.unlock()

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
                self.scheduleUpdate(status: nil, progress: parsedProgress)
            } else {
                self.scheduleUpdate(status: Self.friendlyStatus(for: cleanLine), progress: nil)
            }
        }
    }

    /// 把工具的原始英文日志行映射成给用户看的中文状态提示；
    /// 没有命中映射的行保持原样显示。
    private static func friendlyStatus(for line: String) -> String {
        if line.hasPrefix("Downloading ") {
            return "解压固件中....."
        }
        if line.contains("iBSS") {
            return "正在发送iBSS"
        }
        if line.contains("iBEC") {
            return "正在发送iBEC"
        }
        if line.contains("Cryptex") {
            return "正在发送系统镜像（Cryptex）..."
        }
        // Sending RestoreRamDisk (123738893 bytes)... → 正在发送 RestoreRamDisk...
        if line.hasPrefix("Sending ") {
            var name = String(line.dropFirst("Sending ".count))
            if let idx = name.firstIndex(of: " ") {
                name = String(name[..<idx])
            }
            return "正在发送 \(name)..."
        }
        return line
    }

    /// 把高频状态更新合并到每 0.1 秒最多一次
    private func scheduleUpdate(status: String?, progress: Double?) {
        if let status = status {
            pendingStatus = status
        }
        if let progress = progress {
            pendingProgress = progress
        }

        guard !updateScheduled else { return }
        updateScheduled = true

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self = self else { return }
            self.updateScheduled = false

            if let status = self.pendingStatus {
                self.statusText = status
                self.pendingStatus = nil
            }
            if let progress = self.pendingProgress {
                self.progress = progress
                self.pendingProgress = nil
            }
        }
    }

    private func snapshotRecentLines() -> [String] {
        recentLinesLock.lock()
        defer { recentLinesLock.unlock() }
        return recentLines
    }

    private func showFailureAlert(title: String, analysis: FailureAnalyzer.Analysis) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(title)失败"
        alert.informativeText = analysis.detail
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}

/// 根据退出码和日志关键字推断失败原因。
/// 说明：内置工具基于 idevicerestore，失败时统一 `return -1`，
/// 在 shell 里表现为退出码 255，因此退出码本身无法区分原因，
/// 必须结合日志内容判断。
enum FailureAnalyzer {
    struct Analysis {
        let summary: String
        let detail: String
    }

    static func analyze(exitCode: Int32, lines: [String]) -> Analysis {
        let text = lines.joined(separator: "\n")

        func matches(_ keywords: [String]) -> Bool {
            keywords.contains { text.localizedCaseInsensitiveContains($0) }
        }

        // 1) 优先识别 turdusra1n 输出的明确错误码：
        //    "ERROR_CODE: 27 (PWN_STAGE_SETUP_FAILED)"
        //    这类错误来自 checkm8 漏洞利用阶段，原因最明确。
        if let err = extractErrorInfo(from: text) {
            let stage = pwnStageName(err.name)
            let reasonPart = err.reason.map { "（\($0)）" } ?? ""
            return Analysis(
                summary: "\(stage)失败\(reasonPart)",
                detail: "checkm8 漏洞利用在「\(stage)」阶段失败\(reasonPart)。设备响应异常，常见原因：\n\n" +
                    "1. 设备未真正进入 DFU 模式——请确认屏幕全黑，且被识别为 DFU 设备；\n" +
                    "2. 设备型号不在 checkm8 支持范围——仅支持 A7–A11（iPhone 5s ~ iPhone X），A12 及以上（XR/XS/11 及之后）无法利用；\n" +
                    "3. USB 连接不稳定，更换数据线或 USB 接口后重试。\n\n" +
                    "请手动重新进入 DFU 模式后再试。\n\n" +
                    "错误码: \(err.code) (\(err.name))\n退出码: \(exitCode)"
            )
        }

        // 2) 精确匹配的错误文案，优先级高于通用关键字匹配
        if matches(["Could not make sure this firmware is suitable for the current device. Refusing to continue"]) {
            return Analysis(
                summary: "固件与当前机型不匹配",
                detail: "固件与当前机型不匹配"
            )
        }

        if matches(["ipsw cannot be opened"]) {
            return Analysis(
                summary: "固件损坏",
                detail: "固件已损坏，请重新下载"
            )
        }

        if matches(["You need to put your device into pwned DFU mode to use downgrade mode."]) {
            return Analysis(
                summary: "请将设备进入 pwnDFU 模式",
                detail: "请将你的设备进入 pwnDFU 模式"
            )
        }

        // 按“原因最明确”到“最笼统”的顺序匹配
        if matches(["might be corrupt", "Unable to extract", "checksum", "Invalid IPSW"]) {
            return Analysis(
                summary: "IPSW 文件可能损坏",
                detail: "工具无法从 IPSW 中解析所需组件。请确认文件完整、未中断下载，建议重新下载对应型号和版本的 IPSW 后重试。\n\n退出码: \(exitCode)"
            )
        }

        if matches(["personalization failed", "Could not personalize", "Unable to personalize", "IMG4"]) {
            return Analysis(
                summary: "镜像签名失败，设备可能未真正进入 pwnDFU",
                detail: "设备拒绝了签名后的镜像。常见原因：设备未处于 pwnDFU（只是普通 DFU）、设备型号不受 checkm8 支持（A12 及以上，如 iPhone XR/XS/11 系列）、或该固件版本无法在当前设备上降级。\n\n请确认屏幕全黑并被识别为 DFU，且设备为 A7–A11。\n\n退出码: \(exitCode)"
            )
        }

        if matches(["local shsh not selected", "SHSH", "shsh2", "blob"]) {
            return Analysis(
                summary: "SHSH 缺失或不匹配",
                detail: "未能加载与目标固件匹配的 SHSH/SHSH2。请确认选择的 SHSH 与设备 ECID、目标固件版本完全对应。\n\n退出码: \(exitCode)"
            )
        }

        if matches(["Unable to discover device mode", "make sure a device is attached", "Could not open device", "device disconnected", "Unable to discover device type"]) {
            return Analysis(
                summary: "未检测到设备或连接中断",
                detail: "工具在关键阶段找不到设备。请检查数据线、USB 接口，确认设备处于正确模式后重试。\n\n退出码: \(exitCode)"
            )
        }

        if matches(["Could not fetch list of signed firmwares", "not signed", "no longer being signed"]) {
            return Analysis(
                summary: "目标固件已停止签名",
                detail: "苹果已关闭该版本的签名。使用证书降级需要有效的 SHSH；无证书降级只能用于 A7–A11 设备。\n\n退出码: \(exitCode)"
            )
        }

        switch exitCode {
        case 137:
            return Analysis(
                summary: "进程被系统强制结束",
                detail: "进程收到 SIGKILL，通常是内存不足或被手动终止。建议关闭其他程序后重试。\n\n退出码: 137"
            )
        case 1:
            return Analysis(
                summary: "参数错误",
                detail: "工具收到的参数不正确，请确认 IPSW / SHSH 选择无误。\n\n退出码: 1"
            )
        default:
            return Analysis(
                summary: "执行失败（退出码 \(exitCode)）",
                detail: "工具返回了通用失败码，无法从退出码本身判断具体原因。请打开日志窗口查看最后几行输出定位问题。\n\n退出码: \(exitCode)"
            )
        }
    }

    // 解析 "ERROR_CODE: 27 (PWN_STAGE_SETUP_FAILED)"，并尝试提取同行的 "reason: xxx"
    private static func extractErrorInfo(from text: String) -> (code: Int, name: String, reason: String?)? {
        guard let range = text.range(of: "ERROR_CODE:", options: .caseInsensitive) else { return nil }
        let after = text[range.upperBound...].drop(while: { $0 == " " })
        let numStr = after.prefix(while: { $0.isNumber })
        guard let code = Int(numStr) else { return nil }
        let rest = after.dropFirst(numStr.count)
        guard let open = rest.firstIndex(of: "("),
              let close = rest.firstIndex(of: ")"),
              open < close else { return nil }
        let name = String(rest[rest.index(after: open)..<close])

        var reason: String? = nil
        if let rRange = text.range(of: "reason: ", options: .caseInsensitive) {
            let rAfter = text[rRange.upperBound...]
            let raw = rAfter.prefix(while: { $0 != "\n" && $0 != ")" && $0 != "\r" })
            reason = String(raw).trimmingCharacters(in: .whitespaces)
        }
        return (code, name, reason)
    }

    // 把 PWN_STAGE_* 名称翻译成中文阶段名；未知名称原样返回
    private static func pwnStageName(_ name: String) -> String {
        switch name {
        case "PWN_STAGE_RESET_FAILED":   return "DFU 重置阶段"
        case "PWN_STAGE_SETUP_FAILED":   return "漏洞利用设置阶段"
        case "PWN_STAGE_TRIGGER_FAILED": return "触发 checkm8 漏洞阶段"
        case "PWN_STAGE_DONE_FAILED":    return "漏洞利用完成阶段"
        default:                         return name
        }
    }
}
