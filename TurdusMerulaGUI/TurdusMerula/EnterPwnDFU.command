#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)" || exit 1
cd "$SCRIPT_DIR" || exit 1

LOG_DIR="$HOME/Library/Logs/TurdusMerulaGUI"
LOG="$LOG_DIR/pwnDFU.log"
mkdir -p "$LOG_DIR"

xattr -dr com.apple.quarantine "$SCRIPT_DIR/bin" 2>/dev/null || true
chmod u+x "$SCRIPT_DIR/bin/turdusra1n" "$SCRIPT_DIR/bin/turdus_merula" 2>/dev/null || true

clear
echo "=================================================="
echo "Turdus Merula - 进入 pwnDFU"
echo "=================================================="
echo "请连接设备，然后按照下方提示进入 DFU 模式。"
echo "执行命令: bin/turdusra1n -D"
echo "实时日志: $LOG"
echo ""

/usr/bin/script -q -a "$LOG" "$SCRIPT_DIR/bin/turdusra1n" -D
STATUS=$?

echo ""
if [ "$STATUS" -eq 0 ]; then
    echo "命令执行完成。"
else
    echo "命令执行失败，退出码: $STATUS"
fi
exit "$STATUS"
