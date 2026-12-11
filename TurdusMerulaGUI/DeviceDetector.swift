import Combine
import Foundation

struct ConnectedDevice {
    enum Mode {
        case normal
        case recovery
        case dfu
        case unknown

        var displayName: String {
            switch self {
            case .normal: return "正常模式"
            case .recovery: return "恢复模式"
            case .dfu: return "DFU 模式"
            case .unknown: return "未知模式"
            }
        }
    }

    let productType: String
    let hardwareModel: String?
    let ecid: String
    let udid: String
    let mode: Mode

    var displayModel: String {
        guard let hardwareModel = hardwareModel,
              !hardwareModel.isEmpty,
              hardwareModel != productType else {
            return productType
        }
        return "\(productType) (\(hardwareModel))"
    }
}

final class DeviceDetector: ObservableObject {
    @Published private(set) var device: ConnectedDevice?

    private var timer: Timer?
    private var usbMonitor: USBDeviceMonitor?
    private var isChecking = false
    private var needsRefresh = false

    init() {
        refresh()
        usbMonitor = USBDeviceMonitor { [weak self] in
            self?.refresh()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    deinit {
        timer?.invalidate()
    }

    func refresh() {
        guard !isChecking else {
            needsRefresh = true
            return
        }
        isChecking = true
        needsRefresh = false

        DispatchQueue.global(qos: .utility).async {
            let detectedDevice = Self.detectDevice()
            DispatchQueue.main.async {
                self.device = detectedDevice
                self.isChecking = false
                if self.needsRefresh {
                    self.refresh()
                }
            }
        }
    }

    static func detectDevice() -> ConnectedDevice? {
        if let tool = toolURL(named: "ideviceinfo"),
           let output = run(tool, arguments: ["-s"]),
           let device = normalDevice(from: output) {
            return device
        }

        if let tool = toolURL(named: "irecovery"),
           let output = run(tool, arguments: ["-q"]),
           let device = recoveryDevice(from: output) {
            return device
        }

        return nil
    }

    private static func normalDevice(from output: String) -> ConnectedDevice? {
        let fields = parseFields(output)
        guard let productType = fields["ProductType"],
              let udid = fields["UniqueDeviceID"] else {
            return nil
        }

        return ConnectedDevice(
            productType: productType,
            hardwareModel: fields["HardwareModel"],
            ecid: fields["UniqueChipID"] ?? "未知",
            udid: udid,
            mode: .normal
        )
    }

    private static func recoveryDevice(from output: String) -> ConnectedDevice? {
        let fields = parseFields(output)
        guard let ecid = fields["ECID"] else { return nil }

        let mode: ConnectedDevice.Mode
        switch fields["MODE"]?.uppercased() {
        case "RECOVERY": mode = .recovery
        case "DFU": mode = .dfu
        default: mode = .unknown
        }

        return ConnectedDevice(
            productType: fields["PRODUCT"] ?? fields["MODEL"] ?? "iOS 设备",
            hardwareModel: fields["MODEL"],
            ecid: ecid,
            udid: fields["UDID"] ?? "当前模式不可读取",
            mode: mode
        )
    }

    private static func parseFields(_ output: String) -> [String: String] {
        var fields: [String: String] = [:]

        for line in output.components(separatedBy: .newlines) {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let key = line[..<separator].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = line[line.index(after: separator)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if !key.isEmpty && !value.isEmpty {
                fields[key] = value
            }
        }

        return fields
    }

    private static func toolURL(named name: String) -> URL? {
        Bundle.main.url(
            forResource: name,
            withExtension: nil,
            subdirectory: "TurdusMerula/bin"
        )
    }

    private static func run(
        _ executable: URL,
        arguments: [String],
        timeout: TimeInterval = 8
    ) -> String? {
        let process = Process()
        let outputPipe = Pipe()

        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = executable.deletingLastPathComponent()
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice

        // 必须在独立线程读取管道，否则输出超过管道缓冲（约 64 KB）时
        // 子进程会阻塞在写入上永远不退出，导致检测永久挂起。
        var collected = Data()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            collected = outputPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        do {
            try process.run()
        } catch {
            try? outputPipe.fileHandleForWriting.close()
            _ = readGroup.wait(timeout: .now() + 0.5)
            return nil
        }

        // 超时则强制结束进程，避免设备无响应时检测线程被长期占用。
        if readGroup.wait(timeout: .now() + timeout) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
            try? outputPipe.fileHandleForWriting.close()
            _ = readGroup.wait(timeout: .now() + 1)
        }

        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }

        return String(decoding: collected, as: UTF8.self)
    }
}
