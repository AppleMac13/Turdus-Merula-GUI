import AppKit
import Combine
import SwiftUI

final class LogStore: ObservableObject {
    static let shared = LogStore()

    @Published private(set) var text = ""
    let logURL: URL

    private var fileHandle: FileHandle?

    private init() {
        let libraryURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        logURL = libraryURL
            .appendingPathComponent("Logs")
            .appendingPathComponent("TurdusMerulaGUI")
            .appendingPathComponent("pwnDFU.log")
    }

    deinit {
        stopMonitoring()
    }

    func startMonitoring() {
        guard fileHandle == nil else { return }

        createLogDirectory()
        if !FileManager.default.fileExists(atPath: logURL.path) {
            _ = FileManager.default.createFile(atPath: logURL.path, contents: Data())
        }

        text = ((try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
            .replacingOccurrences(of: "\r", with: "\n")
        guard let handle = FileHandle(forReadingAtPath: logURL.path) else { return }

        fileHandle = handle
        handle.seekToEndOfFile()
        handle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }

            let chunk = String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: "\r", with: "\n")
            DispatchQueue.main.async {
                self?.text += chunk
            }
        }
    }

    func prepareForNewSession() {
        stopMonitoring()
        createLogDirectory()
        try? Data().write(to: logURL)
        text = ""
        startMonitoring()
    }

    func append(_ message: String) {
        text += message
        if !message.hasSuffix("\n") {
            text += "\n"
        }
    }

    private func createLogDirectory() {
        try? FileManager.default.createDirectory(
            at: logURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: nil
        )
    }

    private func stopMonitoring() {
        fileHandle?.readabilityHandler = nil
        fileHandle?.closeFile()
        fileHandle = nil
    }
}

final class LogWindowManager {
    static let shared = LogWindowManager()

    private var window: NSWindow?

    private init() {}

    func open() {
        LogStore.shared.startMonitoring()

        if let window = window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Turdus Merula GUI - 实时日志"
        window.contentMinSize = NSSize(width: 480, height: 240)
        window.contentViewController = NSHostingController(rootView: LogView())
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct LogView: View {
    @ObservedObject private var store = LogStore.shared

    var body: some View {
        ZStack {
            LogTextView(text: store.text)

            if store.text.isEmpty {
                Text("暂无日志")
                    .foregroundColor(.secondary)
            }
        }
        .frame(minWidth: 480, minHeight: 240)
        .onAppear {
            store.startMonitoring()
        }
    }
}

struct LogTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else {
            return scrollView
        }

        textView.isEditable = false
        textView.isSelectable = true
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.backgroundColor = .textBackgroundColor
        update(textView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        update(textView)
    }

    private func update(_ textView: NSTextView) {
        guard textView.string != text else { return }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.textColor
        ]
        textView.textStorage?.setAttributedString(
            NSAttributedString(string: text, attributes: attributes)
        )
        textView.scrollToEndOfDocument(nil)
    }
}
