import AppKit
import Combine
import SwiftUI

final class LogStore: ObservableObject {
    static let shared = LogStore()

    /// 内存中保留的最大字符数，超出后丢弃头部，避免无限增长拖垮主线程
    private static let maxCharacters = 300_000
    /// 首页日志视图只渲染尾部这一段，降低每次重建的开销
    private static let tailCharacters = 40_000
    /// 日志批量合并刷新间隔
    private static let flushInterval: TimeInterval = 0.1

    @Published private(set) var text = ""
    @Published private(set) var tailText = ""
    let logURL: URL

    private var fileHandle: FileHandle?
    private let bufferLock = NSLock()
    private var pendingBuffer = ""
    private var flushScheduled = false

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

        // 只读取文件尾部，日志文件很大时也不会在启动时卡住主线程
        text = Self.readTail(of: logURL, maxCharacters: Self.maxCharacters)
            .replacingOccurrences(of: "\r", with: "\n")
        tailText = String(text.suffix(Self.tailCharacters))
        guard let handle = FileHandle(forReadingAtPath: logURL.path) else { return }

        fileHandle = handle
        handle.seekToEndOfFile()
        handle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }

            let chunk = String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: "\r", with: "\n")
            self?.enqueue(chunk)
        }
    }

    func prepareForNewSession() {
        stopMonitoring()
        createLogDirectory()
        try? Data().write(to: logURL)

        bufferLock.lock()
        pendingBuffer = ""
        bufferLock.unlock()

        text = ""
        tailText = ""
        startMonitoring()
    }

    func append(_ message: String) {
        enqueue(message.hasSuffix("\n") ? message : message + "\n")
    }

    /// 累积日志并按固定间隔批量提交到主线程，避免每行都触发一次 UI 重绘
    private func enqueue(_ chunk: String) {
        bufferLock.lock()
        pendingBuffer += chunk
        let shouldSchedule = !flushScheduled
        flushScheduled = true
        bufferLock.unlock()

        guard shouldSchedule else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.flushInterval) { [weak self] in
            self?.flush()
        }
    }

    private func flush() {
        bufferLock.lock()
        let chunk = pendingBuffer
        pendingBuffer = ""
        flushScheduled = false
        bufferLock.unlock()

        guard !chunk.isEmpty else { return }

        var merged = text + chunk
        if merged.count > Self.maxCharacters {
            merged = String(merged.suffix(Self.maxCharacters))
        }
        text = merged
        tailText = String(merged.suffix(Self.tailCharacters))
    }

    private static func readTail(of url: URL, maxCharacters: Int) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }

        let size = handle.seekToEndOfFile()
        let maxBytes = UInt64(maxCharacters) * 4
        let offset = size > maxBytes ? size - maxBytes : 0
        handle.seek(toFileOffset: offset)

        var string = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        if string.count > maxCharacters {
            string = String(string.suffix(maxCharacters))
        }
        return string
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

    private static let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
        .foregroundColor: NSColor.textColor
    ]

    private func update(_ textView: NSTextView) {
        let current = textView.string
        guard current != text else { return }

        guard let storage = textView.textStorage else { return }

        // 日志是追加式增长，只把新增部分拼进 textStorage；
        // 只有内容被整体替换（例如日志被截断头部）时才全量重建。
        if text.hasPrefix(current) {
            let addition = String(text.dropFirst(current.count))
            storage.append(
                NSAttributedString(string: addition, attributes: Self.attributes)
            )
        } else {
            storage.setAttributedString(
                NSAttributedString(string: text, attributes: Self.attributes)
            )
        }

        textView.scrollToEndOfDocument(nil)
    }
}
