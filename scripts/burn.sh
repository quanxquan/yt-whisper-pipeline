#!/usr/bin/env bash
# scripts/burn.sh – Step 4: Hard-burn (or soft-embed) subtitles into video
# Usage: ./scripts/burn.sh <video_path> [--lang <lang>]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
CONFIG="${PROJECT_ROOT}/config.yaml"

PYTHON="${PROJECT_ROOT}/.venv/bin/python"
[[ ! -x "$PYTHON" ]] && PYTHON="$(command -v python3)"

# ── config reader ─────────────────────────────────────────────────────────
_cfg() {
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

# ── parse arguments ───────────────────────────────────────────────────────
if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <video_path> [--lang <lang>]" >&2
  exit 1
fi

VIDEO_PATH="$1"; shift
LANG="zh"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --lang) LANG="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

VIDEO_PATH="$(realpath "${VIDEO_PATH}")"
VIDEO_ID="$(basename "${VIDEO_PATH%.*}")"
LOG_TAG="[burn] [${VIDEO_ID}]"

# ── read config ───────────────────────────────────────────────────────────
SUBTITLE_DIR="$(_cfg subtitle_dir)"
TRANSLATED_DIR="$(_cfg translated_dir)"
FINAL_DIR="$(_cfg final_dir)"
VCODEC="$(_cfg burn.vcodec)"
CRF="$(_cfg burn.crf)"
FONTFILE="$(_cfg burn.fontfile)"
FONTSIZE="$(_cfg burn.fontsize)"
FONTCOLOR="$(_cfg burn.fontcolor)"
BORDERW="$(_cfg burn.borderw)"
BORDERCOLOR="$(_cfg burn.bordercolor)"
EMBED_SOFT="$(_cfg burn.embed_as_soft)"

mkdir -p "${FINAL_DIR}"

# ── locate subtitle file ──────────────────────────────────────────────────
find_subtitle() {
  local dir="$1" id="$2" lang="$3"
  for ext in srt vtt; do
    local candidate="${dir}/${id}.${lang}.${ext}"
    if [[ -f "${candidate}" ]]; then
      echo "${candidate}"
      return 0
    fi
  done
  return 1
}

SUBTITLE_FILE=""
# First look in translated_dir, then subtitle_dir
for DIR in "${TRANSLATED_DIR}" "${SUBTITLE_DIR}"; do
  if SUBTITLE_FILE="$(find_subtitle "${DIR}" "${VIDEO_ID}" "${LANG}" 2>/dev/null)"; then
    break
  fi
done

if [[ -z "${SUBTITLE_FILE}" ]]; then
  echo "${LOG_TAG} ERROR: no subtitle found for lang '${LANG}' in:" >&2
  echo "  ${TRANSLATED_DIR}" >&2
  echo "  ${SUBTITLE_DIR}" >&2
  exit 1
fi
echo "${LOG_TAG} Using subtitle: ${SUBTITLE_FILE}"

# ── output path ───────────────────────────────────────────────────────────
OUTPUT="${FINAL_DIR}/${VIDEO_ID}.${LANG}.burned.mp4"
LOCK_FILE="${FINAL_DIR}/${VIDEO_ID}.${LANG}.burned.mp4.lock"

if [[ -f "${OUTPUT}" ]]; then
  echo "${LOG_TAG} Output already exists – skipping: ${OUTPUT}"
  exit 0
fi

if [[ -f "${LOCK_FILE}" ]]; then
  echo "${LOG_TAG} Lock file exists: ${LOCK_FILE}" >&2
  exit 1
fi
trap 'rm -f "${LOCK_FILE}"; [[ -f "${OUTPUT}" && ! -s "${OUTPUT}" ]] && rm -f "${OUTPUT}"' EXIT INT TERM
echo "$$" > "${LOCK_FILE}"

echo "${LOG_TAG} Starting burn …"
echo "${LOG_TAG} Video:    ${VIDEO_PATH}"
echo "${LOG_TAG} Subtitle: ${SUBTITLE_FILE}"
echo "${LOG_TAG} Output:   ${OUTPUT}"

# ── escape subtitle path for ffmpeg filter ────────────────────────────────
# ffmpeg subtitles filter needs colons and backslashes escaped
ESC_SUBTITLE="$(python3 -c "
import sys
p = sys.argv[1]
p = p.replace('\\\\', '\\\\\\\\')
p = p.replace(':', '\\\\:')
print(p)
" "${SUBTITLE_FILE}")"

# ── build ffmpeg command ──────────────────────────────────────────────────
if [[ "${EMBED_SOFT}" == "True" || "${EMBED_SOFT}" == "true" ]]; then
  # Soft subtitle track
  EXT="${SUBTITLE_FILE##*.}"
  if [[ "${EXT}" == "srt" ]]; then
    CODEC_SUB="mov_text"
    OUTPUT="${FINAL_DIR}/${VIDEO_ID}.${LANG}.soft.mp4"
  else
    CODEC_SUB="webvtt"
    OUTPUT="${FINAL_DIR}/${VIDEO_ID}.${LANG}.soft.mkv"
  fi
  echo "${LOG_TAG} Embedding as soft subtitle track (${CODEC_SUB})"
  ffmpeg -y \
    -i "${VIDEO_PATH}" \
    -i "${SUBTITLE_FILE}" \
    -c:v copy \
    -c:a copy \
    -c:s "${CODEC_SUB}" \
    -metadata:s:s:0 language="${LANG}" \
    "${OUTPUT}"
else
  # Hard-burn
  # Convert @-separated fontcolor/bordercolor to ASS hex
  # e.g. "white@0.9" → primary colour white, opacity ~90%
  parse_color() {
    local color_str="$1"
    case "${color_str%%@*}" in
      white)  echo "&H00FFFFFF" ;;
      black)  echo "&H00000000" ;;
      yellow) echo "&H0000FFFF" ;;
      red)    echo "&H000000FF" ;;
      *)      echo "&H00FFFFFF" ;;
    esac
  }
  PRIMARY="$(parse_color "${FONTCOLOR}")"
  OUTLINE="$(parse_color "${BORDERCOLOR}")"

  # Use ASS-style subtitles filter with force_style
  FILTER="subtitles='${ESC_SUBTITLE}':force_style='Fontsize=${FONTSIZE},PrimaryColour=${PRIMARY},OutlineColour=${OUTLINE},BorderStyle=1,Outline=${BORDERW},Shadow=0,Bold=0,Alignment=2'"

  echo "${LOG_TAG} Hard-burning subtitles with filter:"
  echo "  ${FILTER}"

  # VideoToolbox encoders use -q:v (1-100) instead of -crf
  if [[ "${VCODEC}" == *"videotoolbox"* ]]; then
    QUALITY_FLAGS=(-q:v 65)
  else
    QUALITY_FLAGS=(-crf "${CRF}")
  fi

  ffmpeg -y \
    -i "${VIDEO_PATH}" \
    -vf "${FILTER}" \
    -c:v "${VCODEC}" \
    "${QUALITY_FLAGS[@]}" \
    -c:a copy \
    "${OUTPUT}"
fi

echo "${LOG_TAG} Done → ${OUTPUT}"
