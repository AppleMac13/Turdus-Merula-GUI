import AppKit
import Foundation

enum DowngradeController {
    static func startSigned() {
        guard ensureIdle() else { return }
        guard let ipsw = selectFile(
            title: "选择目标 IPSW",
            message: "请选择要使用证书降级的目标 IPSW。",
            fileTypes: ["ipsw"]
        ) else { return }

        guard let shsh = selectFile(
            title: "选择匹配的 SHSH",
            message: "请选择与目标固件匹配的 SHSH/SHSH2 文件。",
            fileTypes: ["shsh", "shsh2"]
        ) else { return }

        start(
            title: "使用证书降级",
            ipsw: ipsw,
            arguments: ["-w", "--load-shsh", shsh.path]
        )
    }

    static func startTethered() {
        guard ensureIdle() else { return }
        guard let ipsw = selectFile(
            title: "选择目标 IPSW",
            message: "请选择要无证书降级的目标 IPSW。",
            fileTypes: ["ipsw"]
        ) else { return }

        guard let bootTemplate = makeBootTemplate() else {
            showError("无法读取 Boot.command 模板或内置引导工具。")
            return
        }

        start(
            title: "无证书降级",
            ipsw: ipsw,
            arguments: ["-o"],
            bootTemplate: bootTemplate,
            onSuccess: showTetheredBootGuide
        )
    }

    private static func selectFile(
        title: String,
        message: String,
        fileTypes: [String]
    ) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = message
        panel.prompt = "选择"
        panel.allowedFileTypes = fileTypes
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads")

        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    private static func start(
        title: String,
        ipsw: URL,
        arguments: [String],
        bootTemplate: String? = nil,
        onSuccess: (() -> Void)? = nil
    ) {
        guard let resourceDirectory = Bundle.main.resourceURL?
            .appendingPathComponent("TurdusMerula", isDirectory: true) else {
            showError("未找到内置的 Turdus Merula 资源目录。")
            return
        }

        let executable = resourceDirectory
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent("turdus_merula")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            showError("未找到可执行的 turdus_merula 本体。")
            return
        }

        guard confirmErase() else { return }

        let logs = LogStore.shared
        logs.prepareForNewSession()

        let command = ([executable.path] + arguments + ["--no-input"] + [ipsw.path])
            .map(shellQuote)
            .joined(separator: " ")
        let logPath = shellQuote(logs.logURL.path)
        let bootTemplateLiteral = bootTemplate.map(shellQuote) ?? "''"
        let updatesBoot = bootTemplate == nil ? 0 : 1
        let script = """
        #!/bin/bash
        LOG=\(logPath)
        BOOT_TEMPLATE=\(bootTemplateLiteral)
        UPDATE_BOOT=\(updatesBoot)
        WORK_DIR="$HOME/turdus_backup"
        mkdir -p "$WORK_DIR/image4" "$WORK_DIR/block"
        cd "$WORK_DIR" || exit 1
        printf '%s\\n' \(shellQuote(title)) | tee -a "$LOG"
        printf '%s\\n' \(shellQuote("IPSW: \(ipsw.path)")) | tee -a "$LOG"
        printf '%s\\n' \(shellQuote("执行命令: \(command)")) | tee -a "$LOG"
        printf '%s\\n' '请确认设备已经进入 pwnDFU。数据清除确认已在 App 中完成。' | tee -a "$LOG"
        START_MARKER=$(mktemp /tmp/turdus-downgrade.XXXXXX)
        \(command) 2>&1 | tee -a "$LOG"
        status=${PIPESTATUS[0]}
        printf '命令退出码: %s\\n' "$status" | tee -a "$LOG"
        if [ "$status" -eq 0 ] && [ "$UPDATE_BOOT" -eq 1 ]; then
            iboot_path=""
            for candidate in "$WORK_DIR/image4"/*-iBoot.img4 "$WORK_DIR"/*-iBoot.img4; do
                [ -f "$candidate" ] || continue
                [ "$candidate" -nt "$START_MARKER" ] || continue
                if [ -z "$iboot_path" ] || [ "$candidate" -nt "$iboot_path" ]; then
                    iboot_path="$candidate"
                fi
            done

            if [ -n "$iboot_path" ]; then
                iboot_name=${iboot_path##*/}
                image_dir=${iboot_path%/*}
                image_base=${iboot_name%-iBoot.img4}
                device_base=${image_base%-*}
                version=${image_base##*-}
                model=${device_base#*-}
                sep_img4_path="$image_dir/${device_base}-signed-SEP.img4"
                sep_im4p_path="$image_dir/${image_base}-SEP.im4p"

                if [ -f "$sep_img4_path" ] && [ -f "$sep_im4p_path" ]; then
                    boot_iboot="image4/$iboot_name"
                    boot_backup_iboot="$iboot_path"
                    boot_sep_img4="image4/${sep_img4_path##*/}"
                    boot_sep_im4p="image4/${sep_im4p_path##*/}"
                    boot_title="$model Tethered Boot - iOS $version"
                    boot_content=${BOOT_TEMPLATE//__IBOOT__/$boot_iboot}
                    boot_content=${boot_content//__BACKUP_IBOOT__/$boot_backup_iboot}
                    boot_content=${boot_content//__BACKUP_IMAGE_DIR__/$image_dir}
                    boot_content=${boot_content//__SEP_IMG4__/$boot_sep_img4}
                    boot_content=${boot_content//__SEP_IM4P__/$boot_sep_im4p}
                    boot_content=${boot_content//__BOOT_TITLE__/$boot_title}
                    printf '%s\\n' "$boot_content" > "$HOME/Boot.command"
                    chmod +x "$HOME/Boot.command"
                    printf '%s\\n' "已更新 $HOME/Boot.command: $boot_title" | tee -a "$LOG"
                    printf '%s\\n' '__TURDUS_BOOT_UPDATED__'
                else
                    printf '%s\\n' '未找到匹配的 SEP 文件，Boot.command 未修改。' | tee -a "$LOG"
                fi
            else
                printf '%s\\n' '未找到生成的 iBoot 文件，Boot.command 未修改。' | tee -a "$LOG"
            fi
        fi
        rm -f "$START_MARKER"
        exit "$status"
        """

        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("TurdusMerula-\(UUID().uuidString)")
            .appendingPathExtension("command")

        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: scriptURL.path
            )
        } catch {
            showError("无法创建降级启动脚本: \(error.localizedDescription)")
            return
        }

        let started = OperationController.shared.start(
            scriptURL: scriptURL,
            title: title,
            removeScriptOnCompletion: true,
            onSuccess: onSuccess
        )
        if !started {
            showError(OperationController.shared.statusText)
        }
    }

    /// 不完美降级完成后的提示，并打开访达定位到用户根目录
    private static func showTetheredBootGuide() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "降级完成"
        alert.informativeText = "引导文件位于 ~/boot.command"
        alert.addButton(withTitle: "好")
        alert.runModal()

        NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
    }

    private static func makeBootTemplate() -> String? {
        let userTemplateURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Boot.command")
        let bundledTemplateURL = Bundle.main.url(
            forResource: "Boot",
            withExtension: "command",
            subdirectory: "TurdusMerula"
        )
        let templateURL = FileManager.default.fileExists(atPath: userTemplateURL.path)
            ? userTemplateURL
            : bundledTemplateURL

        guard let templateURL = templateURL,
              var template = try? String(contentsOf: templateURL, encoding: .utf8),
              let binDirectory = Bundle.main.resourceURL?
                .appendingPathComponent("TurdusMerula/bin", isDirectory: true) else {
            return nil
        }

        template = replacing("\\$BACKUP_DIR/\\S+-iBoot\\.img4", in: template, with: "__BACKUP_IBOOT__")
        template = replacing("\"/[^\"]+-iBoot\\.img4\"", in: template, with: "\"__BACKUP_IBOOT__\"")
        template = replacing("image4/\\S+-iBoot\\.img4", in: template, with: "__IBOOT__")
        template = replacing(
            "\"\\$BACKUP_DIR(?:/image4)?\"",
            in: template,
            with: "\"__BACKUP_IMAGE_DIR__\""
        )
        template = replacing(
            "\"/[^\"]+turdus_backup(?:/image4)?\"",
            in: template,
            with: "\"__BACKUP_IMAGE_DIR__\""
        )
        template = replacing("image4/\\S+-signed-SEP\\.img4", in: template, with: "__SEP_IMG4__")
        template = replacing("image4/\\S+-SEP\\.im4p", in: template, with: "__SEP_IM4P__")
        template = replacing(
            "(?m)^\\s*cp -r .*?/bin['\"]? \\.$",
            in: template,
            with: "    cp -r \(shellQuote(binDirectory.path)) ."
        )
        template = replacing(
            "(?m)^.*Tethered Boot - iOS.*$",
            in: template,
            with: "echo \"  __BOOT_TITLE__\""
        )

        let placeholders = [
            "__IBOOT__", "__BACKUP_IBOOT__", "__SEP_IMG4__",
            "__SEP_IM4P__", "__BOOT_TITLE__"
        ]
        guard placeholders.allSatisfy(template.contains) else { return nil }
        return template
    }

    private static func replacing(
        _ pattern: String,
        in value: String,
        with replacement: String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return value }
        return regex.stringByReplacingMatches(
            in: value,
            range: NSRange(value.startIndex..., in: value),
            withTemplate: replacement
        )
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func ensureIdle() -> Bool {
        guard !OperationController.shared.isRunning else {
            showError("已有操作正在运行，请等待当前任务完成。")
            return false
        }
        return true
    }

    private static func confirmErase() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "确认开始降级？"
        alert.informativeText = "降级会清除设备上的数据，并且存在失败或无法开机的风险。请确认已备份数据、设备已进入 pwnDFU，并选择了正确的 IPSW/SHSH。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "继续降级")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private static func showError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "无法启动降级"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
