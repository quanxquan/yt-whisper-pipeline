#!/usr/bin/env bash
# 双击即可运行，macOS 会自动在终端打开此脚本
cd "$(dirname "$0")"

# 弹窗询问 YouTube URL
URL=$(osascript <<'EOF'
try
    set dlg to display dialog "请输入 YouTube 视频链接：" ¬
        default answer "https://youtu.be/" ¬
        with title "yt-whisper-pipeline" ¬
        buttons {"取消", "开始"} ¬
        default button "开始"
    return text returned of dlg
on error
    return ""
end try
EOF
)

# 用户点取消或没输入
if [[ -z "$URL" ]]; then
  echo "已取消。"
  exit 0
fi

echo "▶ 开始处理：$URL"
make all VIDEO="$URL"

# 完成后弹出通知
osascript -e "display notification \"视频处理完成！\" with title \"yt-whisper-pipeline\" sound name \"Glass\""

# 在 Finder 中显示成品
FINAL_DIR=$(./venv/bin/python lib/cfg_get.py final_dir 2>/dev/null || \
            .venv/bin/python lib/cfg_get.py final_dir 2>/dev/null || \
            python3 lib/cfg_get.py final_dir 2>/dev/null)
[[ -n "$FINAL_DIR" ]] && open "$FINAL_DIR"
