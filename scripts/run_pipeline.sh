#!/usr/bin/env bash
# scripts/run_pipeline.sh – Single-command pipeline runner
# Usage: ./scripts/run_pipeline.sh <YouTube-URL> [--tgt-lang <lang>] [--src-lang <lang>]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
CONFIG="${PROJECT_ROOT}/config.yaml"

PYTHON="${PROJECT_ROOT}/.venv/bin/python"
[[ ! -x "$PYTHON" ]] && PYTHON="$(command -v python3)"

# Load .env if present
[[ -f "${PROJECT_ROOT}/.env" ]] && export $(grep -v '^#' "${PROJECT_ROOT}/.env" | xargs)

# ── parse arguments ───────────────────────────────────────────────────────
if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <YouTube-URL> [--tgt-lang <lang>] [--src-lang <lang>]" >&2
  exit 1
fi

URL="$1"; shift
TGT_LANG="zh"
SRC_LANG="auto"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tgt-lang) TGT_LANG="$2"; shift 2 ;;
    --src-lang) SRC_LANG="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

# ── read work dir from config ─────────────────────────────────────────────
WORK_DIR="$("$PYTHON" -c "
import yaml, os, re, pathlib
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
print(cfg['work_dir'])
")"

mkdir -p "${WORK_DIR}"
LOG_FILE="${WORK_DIR}/pipeline.log"

# ── derive VIDEO_ID ───────────────────────────────────────────────────────
VIDEO_ID="$("$PYTHON" -c "
import re
url = '${URL}'
for pattern in [r'[?&]v=([A-Za-z0-9_-]{11})', r'youtu\.be/([A-Za-z0-9_-]{11})', r'/shorts/([A-Za-z0-9_-]{11})']:
    m = re.search(pattern, url)
    if m:
        print(m.group(1))
        exit()
print('unknown_video')
")"

DOWNLOAD_DIR="$("$PYTHON" -c "
import yaml, os, re, pathlib
cfg_path = pathlib.Path('${CONFIG}')
with open(cfg_path) as f: raw = yaml.safe_load(f)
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
print(resolve(raw)['download_dir'])
")"

# ── logging helpers ───────────────────────────────────────────────────────
log() {
  local msg="[pipeline] $(date '+%Y-%m-%d %H:%M:%S') $*"
  echo "${msg}"
  echo "${msg}" >> "${LOG_FILE}"
}

run_step() {
  local step_name="$1"; shift
  log "─── Starting step: ${step_name} ───"
  if "$@" 2>&1 | tee -a "${LOG_FILE}"; then
    log "─── Step complete: ${step_name} ───"
  else
    log "─── Step FAILED:   ${step_name} ───"
    log "See log for details: ${LOG_FILE}"
    exit 1
  fi
}

# ── banner ────────────────────────────────────────────────────────────────
log "════════════════════════════════════════"
log " yt-whisper-pipeline"
log " URL:      ${URL}"
log " Video ID: ${VIDEO_ID}"
log " Target:   ${TGT_LANG}"
log " Log:      ${LOG_FILE}"
log "════════════════════════════════════════"

# ── step 1: download ──────────────────────────────────────────────────────
run_step "download" bash "${PROJECT_ROOT}/scripts/download.sh" "${URL}"

# ── find downloaded video file ────────────────────────────────────────────
VIDEO_FILE=""
for EXT in mp4 mkv webm mov; do
  CANDIDATE="${DOWNLOAD_DIR}/${VIDEO_ID}.${EXT}"
  if [[ -f "${CANDIDATE}" ]]; then
    VIDEO_FILE="${CANDIDATE}"
    break
  fi
done

if [[ -z "${VIDEO_FILE}" ]]; then
  log "ERROR: downloaded video file not found for ID ${VIDEO_ID}"
  exit 1
fi
log "Video file: ${VIDEO_FILE}"

# ── step 2: transcribe ────────────────────────────────────────────────────
run_step "transcribe" "$PYTHON" "${PROJECT_ROOT}/scripts/transcribe.py" "${VIDEO_FILE}"

# ── find transcript ───────────────────────────────────────────────────────
SUBTITLE_DIR="$("$PYTHON" -c "
import yaml, os, re, pathlib
cfg_path = pathlib.Path('${CONFIG}')
with open(cfg_path) as f: raw = yaml.safe_load(f)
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
print(resolve(raw)['subtitle_dir'])
")"

TRANSCRIPT_SRT=""
for LANG_TAG in auto en zh ja ko; do
  CANDIDATE="${SUBTITLE_DIR}/${VIDEO_ID}.${LANG_TAG}.srt"
  if [[ -f "${CANDIDATE}" ]]; then
    TRANSCRIPT_SRT="${CANDIDATE}"
    break
  fi
done

if [[ -z "${TRANSCRIPT_SRT}" ]]; then
  log "ERROR: transcript SRT not found in ${SUBTITLE_DIR}"
  exit 1
fi
log "Transcript SRT: ${TRANSCRIPT_SRT}"

# ── step 3: translate ─────────────────────────────────────────────────────
run_step "translate" "$PYTHON" "${PROJECT_ROOT}/scripts/translate.py" "${TRANSCRIPT_SRT}" \
  --tgt-lang "${TGT_LANG}" \
  --src-lang "${SRC_LANG}"

# ── step 4: burn ──────────────────────────────────────────────────────────
run_step "burn" bash "${PROJECT_ROOT}/scripts/burn.sh" "${VIDEO_FILE}" --lang "${TGT_LANG}"

# ── summary tree ─────────────────────────────────────────────────────────
log "════════════════════════════════════════"
log " Pipeline complete!"
log "════════════════════════════════════════"

if command -v tree &>/dev/null; then
  tree "${WORK_DIR}" 2>/dev/null | tee -a "${LOG_FILE}" || true
else
  find "${WORK_DIR}" -type f | sort | tee -a "${LOG_FILE}" || true
fi

echo ""
echo "Full log: ${LOG_FILE}"
