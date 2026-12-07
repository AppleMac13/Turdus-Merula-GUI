#!/bin/bash

mkdir -p /private/tmp/turdus_downgrade
cd /private/tmp/turdus_downgrade || exit 1

if [ ! -d "bin" ]; then
    echo "复制降级工具..."
    cp -r '/Applications/Turdus Merula GUI.app/Contents/Resources/TurdusMerula/bin' .
    mkdir -p image4 block
    chmod -R 777 bin image4 block
fi

BACKUP_DIR="$HOME/turdus_backup"
if [ ! -f "image4/ECID-MODEL-VERSION-iBoot.img4" ]; then
    if [ -f "$BACKUP_DIR/image4/ECID-MODEL-VERSION-iBoot.img4" ]; then
        echo "从备份恢复 image4 文件..."
        cp "$BACKUP_DIR/image4"/*.img4 image4/
        cp "$BACKUP_DIR/image4"/*.im4p image4/
        chmod 777 image4/*
    else
        echo "警告: 未找到 image4 备份文件，引导可能失败"
    fi
fi

echo "========================================="
echo "  MODEL Tethered Boot - iOS VERSION"
echo "========================================="
echo ""
echo "请确保设备已连接到 Mac，并在恢复模式或 DFU 模式下"
echo ""
echo "正在执行 Tethered Boot..."
echo "========================================="
echo ""

./bin/turdusra1n \
  -t image4/ECID-MODEL-VERSION-iBoot.img4 \
  -i image4/ECID-MODEL-signed-SEP.img4 \
  -p image4/ECID-MODEL-VERSION-SEP.im4p

echo ""
echo "========================================="
echo "引导完成！请观察设备是否正常启动"
echo "========================================="
sleep 2
osascript -e 'tell application "Terminal" to close (every window whose tty is "'"$(tty)"'") saving no' 2>/dev/null
