# yt-whisper-pipeline

下载 YouTube 视频，用 **whisper-cpp**（Apple Metal GPU）转录字幕，翻译成中文，再用 ffmpeg 硬烧回视频。全程在 Apple Silicon 上本地运行。

```
YouTube URL → yt-dlp → whisper-cpp → GPT-4o-mini → ffmpeg → 成品 MP4
```

---

## 依赖安装

```bash
brew install yt-dlp ffmpeg whisper-cpp

# 下载 Whisper 模型（约 3 GB，只需一次）
curl -L --proxy http://127.0.0.1:1082 \
  -o /opt/homebrew/share/whisper-cpp/ggml-large-v2.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v2.bin
```

然后建 Python 虚拟环境：

```bash
cd yt-whisper-pipeline
make setup
```

---

## 配置

### API Key

编辑项目根目录的 `.env`：

```
OPENAI_API_KEY=sk-...
```

### `config.yaml` 常用选项

| 设置 | 默认值 | 说明 |
|------|--------|------|
| `work_dir` | `~/yt-whisper-pipeline/work` | 所有输出文件的根目录 |
| `whisper.model` | `large-v2` | 可换 `medium` / `small`（更快但精度低） |
| `whisper.language` | `auto` | 强制指定源语言如 `en` 可提速 |
| `translate.provider` | `openai` | `openai` / `deepl` / `local` |
| `burn.fontsize` | `24` | 字幕字号 |
| `yt.proxy` | `http://127.0.0.1:1082` | 下载代理 |

---

## 使用方式

### 方式一：双击启动（推荐）

双击项目根目录的 **`启动pipeline.command`**，在弹窗中粘贴 YouTube 链接，点「开始」即可。

> 首次运行 macOS 会提示安全警告，右键 → 打开 → 打开 即可。

完成后自动弹出系统通知，并在 Finder 中打开成品文件夹。

### 方式二：命令行

```bash
make all VIDEO="https://youtu.be/xxxx"
```

### 单步运行

```bash
make download   VIDEO="https://youtu.be/xxxx"   # 仅下载
make transcribe VIDEO="https://youtu.be/xxxx"   # 仅转录
make translate  VIDEO="https://youtu.be/xxxx"   # 仅翻译
make burn       VIDEO="https://youtu.be/xxxx"   # 仅烧录
```

每一步都是幂等的——输出文件已存在则自动跳过，中途中断后重跑安全。

### 翻译成其他语言

```bash
make all VIDEO="https://youtu.be/xxxx" TGT_LANG=ja   # 日语
make all VIDEO="https://youtu.be/xxxx" TGT_LANG=es   # 西班牙语
make all VIDEO="https://youtu.be/xxxx" TGT_LANG=ko   # 韩语
```

---

## 输出文件结构

```
~/yt-whisper-pipeline/work/
├── download/      ← yt-dlp 下载的原始视频
├── audio/         ← 提取的 16kHz WAV（中间文件）
├── subtitles/     ← whisper-cpp 生成的 SRT / VTT
├── translated/    ← 翻译后的 SRT / VTT
└── final/         ← 烧录字幕的成品 MP4  ← 这里
```

---

## 清理

```bash
make clean                # 删除所有 work/ 文件
make clean-intermediate   # 只删中间文件（保留成品）
```

---

## 故障排查

| 现象 | 解决 |
|------|------|
| `whisper-cli: command not found` | `brew install whisper-cpp` |
| `Model file ggml-large-v2.bin not found` | 重新执行上方的 curl 下载命令 |
| `yt-dlp` 下载失败 / 被墙 | 确认 `config.yaml` 里 `yt.proxy` 地址正确 |
| `OPENAI_API_KEY is not set` | 检查 `.env` 文件是否已填写 Key |
| 字幕乱码 / 语言识别错 | 在 `config.yaml` 把 `whisper.language` 改为 `en` 等具体语言 |
| 烧录后字幕看不见 | 调大 `burn.fontsize`（当前 24） |
| Lock 文件报错 | 删除 `work/` 对应目录下的 `.lock` 文件 |
