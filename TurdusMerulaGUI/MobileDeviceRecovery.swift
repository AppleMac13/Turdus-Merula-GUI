import CoreFoundation
import Darwin
import Foundation

private typealias AMDeviceFunction = @convention(c) (UnsafeMutableRawPointer?) -> Int32
private typealias AMDeviceIdentifierFunction = @convention(c) (UnsafeMutableRawPointer?) -> UnsafeRawPointer?
private typealias AMDeviceNotificationCallback = @convention(c) (
    UnsafeMutableRawPointer?
) -> Void
private typealias AMDeviceSubscribeFunction = @convention(c) (
    AMDeviceNotificationCallback,
    UInt32,
    UInt32,
    UInt32,
    UnsafeMutablePointer<UnsafeMutableRawPointer?>?
) -> Int32

private struct AMDeviceNotificationCallbackInfo {
    var device: UnsafeMutableRawPointer?
    var message: UInt32
    var subscription: UnsafeMutableRawPointer?
}

private final class MobileDeviceAPI {
    private let handle: UnsafeMutableRawPointer

    private let connect: AMDeviceFunction
    private let disconnect: AMDeviceFunction
    private let isPaired: AMDeviceFunction
    private let validatePairing: AMDeviceFunction
    private let startSession: AMDeviceFunction
    private let stopSession: AMDeviceFunction
    private let enterRecoveryCommand: AMDeviceFunction
    private let getInterfaceType: AMDeviceFunction
    private let copyIdentifier: AMDeviceIdentifierFunction

    let subscribe: AMDeviceSubscribeFunction
    let unsubscribe: AMDeviceFunction

    init?() {
        let path = "/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice"
        guard let handle = dlopen(path, RTLD_NOW) else { return nil }

        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let pointer = dlsym(handle, name) else { return nil }
            return unsafeBitCast(pointer, to: type)
        }

        guard let connect: AMDeviceFunction = symbol("AMDeviceConnect", as: AMDeviceFunction.self),
              let disconnect: AMDeviceFunction = symbol("AMDeviceDisconnect", as: AMDeviceFunction.self),
              let isPaired: AMDeviceFunction = symbol("AMDeviceIsPaired", as: AMDeviceFunction.self),
              let validatePairing: AMDeviceFunction = symbol("AMDeviceValidatePairing", as: AMDeviceFunction.self),
              let startSession: AMDeviceFunction = symbol("AMDeviceStartSession", as: AMDeviceFunction.self),
              let stopSession: AMDeviceFunction = symbol("AMDeviceStopSession", as: AMDeviceFunction.self),
              let enterRecoveryCommand: AMDeviceFunction = symbol("AMDeviceEnterRecovery", as: AMDeviceFunction.self),
              let getInterfaceType: AMDeviceFunction = symbol("AMDeviceGetInterfaceType", as: AMDeviceFunction.self),
              let copyIdentifier: AMDeviceIdentifierFunction = symbol("AMDeviceCopyDeviceIdentifier", as: AMDeviceIdentifierFunction.self),
              let subscribe: AMDeviceSubscribeFunction = symbol("AMDeviceNotificationSubscribe", as: AMDeviceSubscribeFunction.self),
              let unsubscribe: AMDeviceFunction = symbol("AMDeviceNotificationUnsubscribe", as: AMDeviceFunction.self) else {
            dlclose(handle)
            return nil
        }

        self.handle = handle
        self.connect = connect
        self.disconnect = disconnect
        self.isPaired = isPaired
        self.validatePairing = validatePairing
        self.startSession = startSession
        self.stopSession = stopSession
        self.enterRecoveryCommand = enterRecoveryCommand
        self.getInterfaceType = getInterfaceType
        self.copyIdentifier = copyIdentifier
        self.subscribe = subscribe
        self.unsubscribe = unsubscribe
    }

    deinit {
        dlclose(handle)
    }

    func isUSB(_ device: UnsafeMutableRawPointer) -> Bool {
        getInterfaceType(device) == 1
    }

    func identifier(for device: UnsafeMutableRawPointer) -> String? {
        guard let pointer = copyIdentifier(device) else { return nil }
        let identifier = Unmanaged<CFString>.fromOpaque(pointer).takeRetainedValue()
        return identifier as String
    }

    func enterRecovery(_ device: UnsafeMutableRawPointer) -> (success: Bool, message: String) {
        let connectStatus = connect(device)
        guard connectStatus == 0 else {
            return (false, "连接设备失败，错误码: \(errorCode(connectStatus))")
        }

        var result: (success: Bool, message: String)

        if isPaired(device) != 1 {
            result = (false, "设备尚未与这台 Mac 配对，请解锁设备并选择“信任”。")
        } else {
            let pairingStatus = validatePairing(device)
            if pairingStatus != 0 {
                result = (false, "验证设备配对失败，错误码: \(errorCode(pairingStatus))")
            } else {
                let sessionStatus = startSession(device)
                if sessionStatus != 0 {
                    result = (false, "启动设备会话失败，错误码: \(errorCode(sessionStatus))")
                } else {
                    let status = enterRecoveryCommand(device)
                    _ = stopSession(device)
                    result = status == 0
                        ? (true, "已发送进入恢复模式命令，设备即将重启。")
                        : (false, "进入恢复模式失败，错误码: \(errorCode(status))")
                }
            }
        }

        _ = disconnect(device)
        return result
    }

    private func errorCode(_ status: Int32) -> String {
        String(format: "0x%08X", status)
    }
}

private enum MobileDeviceRecovery {
    private static var api: MobileDeviceAPI?
    private static var targetUDID: String?
    private static var result: (success: Bool, message: String)?

    private static let notificationCallback: AMDeviceNotificationCallback = { rawInfo in
        guard let rawInfo = rawInfo else { return }
        let info = rawInfo.assumingMemoryBound(to: AMDeviceNotificationCallbackInfo.self)

        guard info.pointee.message == 1,
              let device = info.pointee.device,
              let api = api,
              let identifier = api.identifier(for: device),
              identifier == targetUDID else {
            return
        }

        guard api.isUSB(device) else {
            result = (false, "检测到目标设备通过网络连接，已取消。恢复模式操作只允许使用 USB 数据线。")
            CFRunLoopStop(CFRunLoopGetCurrent())
            return
        }

        result = api.enterRecovery(device)
        CFRunLoopStop(CFRunLoopGetCurrent())
    }

    static func enterRecovery(udid: String) -> (success: Bool, message: String) {
        guard api == nil else {
            return (false, "另一个恢复模式操作正在进行，请稍候。")
        }
        guard let deviceAPI = MobileDeviceAPI() else {
            return (false, "无法加载 macOS MobileDevice.framework。")
        }

        api = deviceAPI
        targetUDID = udid
        result = nil

        var subscription: UnsafeMutableRawPointer?
        let subscribeStatus = deviceAPI.subscribe(notificationCallback, 0, 0, 0, &subscription)
        guard subscribeStatus == 0 else {
            api = nil
            targetUDID = nil
            return (false, "订阅设备连接失败，错误码: \(String(format: "0x%08X", subscribeStatus))")
        }

        let deadline = Date().addingTimeInterval(5)
        while result == nil && Date() < deadline {
            _ = CFRunLoopRunInMode(.defaultMode, 0.25, true)
        }

        if let subscription = subscription {
            _ = deviceAPI.unsubscribe(subscription)
        }

        let operationResult = result
        api = nil
        targetUDID = nil
        result = nil

        return operationResult ?? (false, "等待设备连接超时，请确认设备仍连接在这台 Mac 上。")
    }
}

enum RecoveryModeController {
    static func toggle(completion: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let currentDevice = DeviceDetector.detectDevice() else {
                finish(false, "未检测到 USB 设备，未发送任何命令。", completion: completion)
                return
            }

            let deviceDescription = "设备: \(currentDevice.displayModel)，ECID: \(currentDevice.ecid)"

            switch currentDevice.mode {
            case .normal:
                let result = MobileDeviceRecovery.enterRecovery(udid: currentDevice.udid)
                finish(result.success, "\(result.message)\n\(deviceDescription)", completion: completion)

            case .recovery:
                let result = exitRecovery()
                finish(result.success, "\(result.message)\n\(deviceDescription)", completion: completion)

            case .dfu:
                finish(false, "设备当前处于 DFU 模式，不执行恢复模式切换。\n\(deviceDescription)", completion: completion)

            case .unknown:
                finish(false, "无法确认设备当前模式，请重新连接后再试。\n\(deviceDescription)", completion: completion)
            }
        }
    }

    private static func exitRecovery() -> (success: Bool, message: String) {
        guard let executable = Bundle.main.url(
            forResource: "irecovery",
            withExtension: nil,
            subdirectory: "TurdusMerula/bin"
        ) else {
            return (false, "未找到内置的 irecovery。")
        }

        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = ["-n"]
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
        } catch {
            return (false, "无法启动 irecovery: \(error.localizedDescription)")
        }

        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if process.terminationStatus == 0 {
            return (true, "已发送退出恢复模式命令，设备即将重启。")
        }

        let message = output.isEmpty
            ? "退出恢复模式失败，irecovery 退出码: \(process.terminationStatus)"
            : "退出恢复模式失败: \(output)"
        return (false, message)
    }

    private static func finish(
        _ success: Bool,
        _ message: String,
        completion: @escaping (Bool, String) -> Void
    ) {
        DispatchQueue.main.async {
            completion(success, message)
        }
    }
}
