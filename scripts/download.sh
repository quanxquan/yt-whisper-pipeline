#!/usr/bin/env bash
# scripts/download.sh – Step 1: Download a YouTube video with yt-dlp
# Usage: ./scripts/download.sh <YouTube-URL>
set -euo pipefail

# ── locate project root ────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
CONFIG="${PROJECT_ROOT}/config.yaml"

# ── read config via Python ────────────────────────────────────────────────
PYTHON="${PROJECT_ROOT}/.venv/bin/python"
[[ ! -x "$PYTHON" ]] && PYTHON="$(command -v python3)"

_cfg() {
  "$PYTHON" - "$1" <<'PYEOF'
import sys, yaml, os, re
key = sys.argv[1]

def load(path):
    with open(path) as f:
        raw = yaml.safe_load(f)
    ctx = {}
    def resolve(obj):
        if isinstance(obj, str):
            obj = re.sub(r'\$\{env:([^}]+)\}', lambda m: os.environ.get(m.group(1),''), obj)
            obj = re.sub(r'\$\{([^}:]+)\}', lambda m: ctx.get(m.group(1), m.group(0)), obj)
            return os.path.expanduser(obj)
        if isinstance(obj, dict):
            out = {}
            for k,v in obj.items():
                out[k] = resolve(v)
                if isinstance(out[k], str): ctx[k] = out[k]
            return out
        return obj
    return resolve(raw)

cfg = load(sys.argv[0].replace(sys.argv[1],'') or 'config.yaml')

# Re-run properly
import importlib.util, pathlib
proj = pathlib.Path(__file__).parent.parent if '__file__' in dir() else pathlib.Path('.')
cfg = load(str(pathlib.Path(sys.argv[0]).parent.parent / 'config.yaml'))

# Simple nested key access with dots
keys = key.split('.')
val = cfg
for k in keys:
    val = val[k]
print(val)
PYEOF
}

# ── simpler direct approach ───────────────────────────────────────────────
_cfg_val() {
  local key="$1"
  "$PYTHON" -c "
import sys, yaml, os, re, pathlib
cfg_path = pathlib.Path('${CONFIG}')
with open(cfg_path) as f:
    raw = yaml.safe_load(f)
ctx = {}
def resolve(obj):
    if isinstance(obj, str):
        obj = re.sub(r'\\\${env:([^}]+)}', lambda m: os.environ.get(m.group(1),''), obj)
        obj = re.sub(r'\\\${([^}:]+)}', lambda m: ctx.get(m.group(1), m.group(0)), obj)
        return os.path.expanduser(obj)
    if isinstance(obj, dict):
        out = {}
        for k,v in obj.items():
            out[k] = resolve(v)
            if isinstance(out[k], str): ctx[k] = out[k]
        return out
    return obj
cfg = resolve(raw)
keys = '${key}'.split('.')
val = cfg
for k in keys:
    val = val[k]
print(val)
"
}

# ── validate input ────────────────────────────────────────────────────────
if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <YouTube-URL>" >&2
  exit 1
fi
URL="$1"

DOWNLOAD_DIR="$(_cfg_val download_dir)"
FORMAT="$(_cfg_val yt.format)"
PROXY="$(_cfg_val yt.proxy)"

mkdir -p "${DOWNLOAD_DIR}"

# ── derive video ID ───────────────────────────────────────────────────────
VIDEO_ID="$("$PYTHON" -c "
import sys, re
url = '${URL}'
# Try standard watch?v= format
m = re.search(r'[?&]v=([A-Za-z0-9_-]{11})', url)
if m: print(m.group(1)); sys.exit(0)
# Try youtu.be/ID format
m = re.search(r'youtu\.be/([A-Za-z0-9_-]{11})', url)
if m: print(m.group(1)); sys.exit(0)
# Try /shorts/ format
m = re.search(r'/shorts/([A-Za-z0-9_-]{11})', url)
if m: print(m.group(1)); sys.exit(0)
print('unknown_video')
")"

LOCK_FILE="${DOWNLOAD_DIR}/${VIDEO_ID}.mp4.lock"
LOG_TAG="[download] [${VIDEO_ID}]"

# ── skip if already downloaded ────────────────────────────────────────────
for EXT in mp4 mkv webm mov; do
  if [[ -f "${DOWNLOAD_DIR}/${VIDEO_ID}.${EXT}" ]]; then
    echo "${LOG_TAG} Already downloaded → ${DOWNLOAD_DIR}/${VIDEO_ID}.${EXT}  (skipping)"
    exit 0
  fi
done

# ── lock guard ────────────────────────────────────────────────────────────
if [[ -f "${LOCK_FILE}" ]]; then
  echo "${LOG_TAG} Lock file exists: ${LOCK_FILE}. Another process may be running." >&2
  exit 1
fi
trap 'rm -f "${LOCK_FILE}"' EXIT INT TERM
echo "$$" > "${LOCK_FILE}"

# ── run yt-dlp ────────────────────────────────────────────────────────────
echo "${LOG_TAG} Starting download from: ${URL}"
echo "${LOG_TAG} Format: ${FORMAT}"
echo "${LOG_TAG} Output dir: ${DOWNLOAD_DIR}"

YT_DLP_ARGS=(
  --format "${FORMAT}"
  --output "${DOWNLOAD_DIR}/%(id)s.%(ext)s"
  --merge-output-format mp4
  --no-playlist
  --no-mtime
  --progress
  --newline
)

YT_DLP_ARGS+=(--proxy "${PROXY}")

yt-dlp "${YT_DLP_ARGS[@]}" "${URL}"

# ── verify output ─────────────────────────────────────────────────────────
FOUND=false
for EXT in mp4 mkv webm mov; do
  if [[ -f "${DOWNLOAD_DIR}/${VIDEO_ID}.${EXT}" ]]; then
    echo "${LOG_TAG} Download complete → ${DOWNLOAD_DIR}/${VIDEO_ID}.${EXT}"
    FOUND=true
    break
  fi
done

if [[ "${FOUND}" == "false" ]]; then
  echo "${LOG_TAG} WARNING: expected output file not found in ${DOWNLOAD_DIR}" >&2
  ls -lh "${DOWNLOAD_DIR}/" >&2
fi
