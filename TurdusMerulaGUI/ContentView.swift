import AppKit
import SwiftUI

private struct MessageAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

struct ContentView: View {
    @State private var messageAlert: MessageAlert?
    @State private var recoveryOperationInProgress = false
    @ObservedObject var deviceDetector: DeviceDetector
    @ObservedObject private var operation = OperationController.shared
    @ObservedObject private var logs = LogStore.shared

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image("WelcomeIcon")
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 160, height: 96)
                    .clipped()
                    .cornerRadius(3)

                VStack(spacing: 5) {
                    Text("欢迎使用")
                        .font(.system(size: 16, weight: .medium))

                    Text("Turdus Merula GUI")
                        .font(.system(size: 21, weight: .bold))

                    Text("by Github AppleMac13")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
            }
            .frame(height: 96)

            VStack(alignment: .leading, spacing: 5) {
                if let device = deviceDetector.device {
                    Text("连接设备: \(device.displayModel) · \(device.mode.displayName)")
                    Text("ECID: \(device.ecid)")
                        .font(.system(size: 12, design: .monospaced))
                    Text("UDID: \(device.udid)")
                        .font(.system(size: 12, design: .monospaced))
                } else {
                    Text("连接设备:无")
                }
            }
            .font(.system(size: 14))
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(NSColor.controlBackgroundColor))
            )

            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    ClassicBlueButton(title: "使用证书降级(开机无需电脑)", action: DowngradeController.startSigned)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)

                    ClassicBlueButton(title: "无证书降级(开机需要电脑)", action: DowngradeController.startTethered)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                }

                HStack(spacing: 8) {
                    ClassicBlueButton(title: "进入 pwnDFU", action: openPwnDFU)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)

                    ClassicBlueButton(title: "显示日志", action: LogWindowManager.shared.open)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                }

                HStack(spacing: 8) {
                    ClassicBlueButton(title: "进入/退出恢复模式", action: toggleRecoveryMode)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)

                    ClassicBlueButton(title: "如何进入DFU模式？", action: showDFUGuide)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                }

                ClassicBlueButton(title: "关于 Turdus Merula GUI", action: showAbout)
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(operation.statusText)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)

                    Spacer()

                    if let progress = operation.progress {
                        Text("\(Int(progress * 100))%")
                            .font(.system(size: 11, design: .monospaced))
                    }
                }

                if operation.isRunning || operation.progress != nil {
                    NativeProgressBar(value: operation.progress)
                        .frame(height: 12)
                }

                LogTextView(text: logs.text)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .border(Color(NSColor.separatorColor), width: 1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(minHeight: 150)
            .onAppear {
                logs.startMonitoring()
            }
        }
        .padding(16)
        .frame(width: 520, height: 580)
        .background(Color(NSColor.windowBackgroundColor))
        .alert(item: $messageAlert) { item in
            Alert(
                title: Text(item.title),
                message: Text(item.message),
                dismissButton: .default(Text("好"))
            )
        }
    }

    private func openPwnDFU() {
        let logs = LogStore.shared
        logs.prepareForNewSession()
        logs.append("准备进入 pwnDFU")
        logs.append("执行命令: bin/turdusra1n -D")

        guard let scriptURL = Bundle.main.url(
            forResource: "EnterPwnDFU",
            withExtension: "command",
            subdirectory: "TurdusMerula"
        ) else {
            logs.append("错误: 未找到内置的 EnterPwnDFU.command")
            messageAlert = MessageAlert(
                title: "无法进入 pwnDFU",
                message: "未找到内置的 Turdus Merula 启动脚本。"
            )
            return
        }

        let started = operation.start(scriptURL: scriptURL, title: "进入 pwnDFU")
        logs.append(started ? "已在后台启动，实时输出显示在下方日志" : "错误: 无法启动后台进程")
        if !started {
            messageAlert = MessageAlert(
                title: "无法进入 pwnDFU",
                message: operation.statusText
            )
        }
    }

    private func toggleRecoveryMode() {
        guard !recoveryOperationInProgress else { return }
        recoveryOperationInProgress = true

        let logs = LogStore.shared
        logs.startMonitoring()
        logs.append("正在重新检测当前 USB 设备")

        RecoveryModeController.toggle { success, message in
            recoveryOperationInProgress = false
            deviceDetector.refresh()
            logs.append(message)
            messageAlert = MessageAlert(
                title: success ? "操作完成" : "操作失败",
                message: message
            )
        }
    }

    private func showAbout() {
        messageAlert = MessageAlert(
            title: "关于 Turdus Merula GUI",
            message: "本项目仅做前端UI，后段二进制文件版权仍然归属原作者，本项目地址:www.github.com/AppleMac13/Turdus-Merula-GUI/"
        )
    }

    private func showDFUGuide() {
        messageAlert = MessageAlert(
            title: "如何进入 DFU 模式？",
            message: "以下步骤适用于带主屏幕按钮的受支持设备：\n\n1. 将设备连接 Mac 并关机。\n2. 同时按住电源键和主屏幕按钮约 8 秒。\n3. 松开电源键，继续按住主屏幕按钮约 10 秒。\n4. 屏幕保持黑色且工具识别到 DFU 设备，即表示成功。\n\n也可以点击“进入 pwnDFU”，按照下方实时日志里的倒计时提示操作。"
        )
    }
}

private struct NativeProgressBar: NSViewRepresentable {
    let value: Double?

    func makeNSView(context: Context) -> NSProgressIndicator {
        let indicator = NSProgressIndicator()
        indicator.style = .bar
        indicator.controlSize = .small
        indicator.minValue = 0
        indicator.maxValue = 1
        indicator.usesThreadedAnimation = true
        update(indicator)
        return indicator
    }

    func updateNSView(_ indicator: NSProgressIndicator, context: Context) {
        update(indicator)
    }

    static func dismantleNSView(_ indicator: NSProgressIndicator, coordinator: ()) {
        indicator.stopAnimation(nil)
    }

    private func update(_ indicator: NSProgressIndicator) {
        indicator.isIndeterminate = value == nil
        if let value = value {
            indicator.stopAnimation(nil)
            indicator.doubleValue = value
        } else {
            indicator.doubleValue = 0
            indicator.startAnimation(nil)
        }
    }
}

private struct ClassicBlueButton: NSViewRepresentable {
    let title: String
    let action: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(
            title: title,
            target: context.coordinator,
            action: #selector(Coordinator.performAction(_:))
        )
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.bezelColor = .controlAccentColor
        button.keyEquivalent = "\r"
        updateAppearance(button)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        updateAppearance(button)
    }

    private func updateAppearance(_ button: NSButton) {
        button.attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .foregroundColor: NSColor.white,
                .font: NSFont.systemFont(ofSize: 15, weight: .medium)
            ]
        )
    }

    final class Coordinator: NSObject {
        var action: () -> Void

        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func performAction(_ sender: NSButton) {
            action()
        }
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView(deviceDetector: DeviceDetector())
            .previewDisplayName("首页")
    }
}
