# Makefile for yt-whisper-pipeline
# Usage:
#   make all VIDEO="https://youtu.be/xxxx"
#   make download VIDEO="https://youtu.be/xxxx"
#   make transcribe VIDEO="https://youtu.be/xxxx"
#   make translate VIDEO="https://youtu.be/xxxx" TGT_LANG=zh
#   make burn VIDEO="https://youtu.be/xxxx" TGT_LANG=zh

SHELL        := /bin/bash
PROJECT_ROOT := $(shell pwd)

PYTHON := $(shell [ -x "$(PROJECT_ROOT)/.venv/bin/python" ] && echo "$(PROJECT_ROOT)/.venv/bin/python" || command -v python3)

# Load .env into make's environment
ifneq (,$(wildcard $(PROJECT_ROOT)/.env))
  include $(PROJECT_ROOT)/.env
  export
endif

# ── read config via helper script ──────────────────────────────────────────
CFG = $(shell $(PYTHON) $(PROJECT_ROOT)/lib/cfg_get.py $(1) 2>/dev/null)

DOWNLOAD_DIR   := $(call CFG,download_dir)
AUDIO_DIR      := $(call CFG,audio_dir)
SUBTITLE_DIR   := $(call CFG,subtitle_dir)
TRANSLATED_DIR := $(call CFG,translated_dir)
FINAL_DIR      := $(call CFG,final_dir)

# ── default options ────────────────────────────────────────────────────────
TGT_LANG ?= zh
SRC_LANG ?= auto

# ── derive VIDEO_ID from URL ───────────────────────────────────────────────
ifdef VIDEO
VIDEO_ID := $(shell $(PYTHON) $(PROJECT_ROOT)/lib/video_id.py "$(VIDEO)" 2>/dev/null)
else
VIDEO_ID :=
endif

# ── derived file paths ─────────────────────────────────────────────────────
VIDEO_FILE     := $(DOWNLOAD_DIR)/$(VIDEO_ID).mp4
TRANSCRIPT_SRT := $(SUBTITLE_DIR)/$(VIDEO_ID).auto.srt
TRANSLATED_SRT := $(TRANSLATED_DIR)/$(VIDEO_ID).$(TGT_LANG).srt
BURNED_MP4     := $(FINAL_DIR)/$(VIDEO_ID).$(TGT_LANG).burned.mp4

# ── phony targets ──────────────────────────────────────────────────────────
.PHONY: all download transcribe translate burn clean clean-intermediate setup help _check_video

all: _check_video burn
	@echo ""
	@echo "Pipeline complete! Final video:"
	@echo "  $(BURNED_MP4)"

# ── setup ──────────────────────────────────────────────────────────────────
setup:
	@echo "[setup] Creating virtual environment…"
	python3 -m venv "$(PROJECT_ROOT)/.venv"
	"$(PROJECT_ROOT)/.venv/bin/pip" install --upgrade pip
	"$(PROJECT_ROOT)/.venv/bin/pip" install -r "$(PROJECT_ROOT)/requirements.txt"
	@echo "[setup] Done. Activate with: source .venv/bin/activate"

# ── step 1: download ───────────────────────────────────────────────────────
download: _check_video
	@echo "[make] Downloading $(VIDEO_ID)…"
	@bash "$(PROJECT_ROOT)/scripts/download.sh" "$(VIDEO)"

# The file target lets make skip if already present
$(VIDEO_FILE): _check_video
	@bash "$(PROJECT_ROOT)/scripts/download.sh" "$(VIDEO)"

# ── step 2: transcribe ─────────────────────────────────────────────────────
transcribe: _check_video download
	@echo "[make] Transcribing $(VIDEO_ID)…"
	@$(PYTHON) "$(PROJECT_ROOT)/scripts/transcribe.py" "$(VIDEO_FILE)"

$(TRANSCRIPT_SRT): $(VIDEO_FILE)
	@$(PYTHON) "$(PROJECT_ROOT)/scripts/transcribe.py" "$<"

# ── step 3: translate ──────────────────────────────────────────────────────
translate: _check_video transcribe
	@echo "[make] Translating $(VIDEO_ID) → $(TGT_LANG)…"
	@$(PYTHON) "$(PROJECT_ROOT)/scripts/translate.py" "$(TRANSCRIPT_SRT)" \
	  --tgt-lang "$(TGT_LANG)" --src-lang "$(SRC_LANG)" \
	  --output-dir "$(TRANSLATED_DIR)"

$(TRANSLATED_SRT): $(TRANSCRIPT_SRT)
	@$(PYTHON) "$(PROJECT_ROOT)/scripts/translate.py" "$<" \
	  --tgt-lang "$(TGT_LANG)" --src-lang "$(SRC_LANG)" \
	  --output-dir "$(TRANSLATED_DIR)"

# ── step 4: burn ───────────────────────────────────────────────────────────
burn: _check_video translate
	@echo "[make] Burning subtitles into $(VIDEO_ID)…"
	@bash "$(PROJECT_ROOT)/scripts/burn.sh" "$(VIDEO_FILE)" --lang "$(TGT_LANG)"

$(BURNED_MP4): $(TRANSLATED_SRT)
	@bash "$(PROJECT_ROOT)/scripts/burn.sh" "$(VIDEO_FILE)" --lang "$(TGT_LANG)"

# ── helpers ────────────────────────────────────────────────────────────────
_check_video:
ifndef VIDEO
	$(error VIDEO is not set. Usage: make <target> VIDEO="https://youtu.be/xxxx")
endif
ifeq ($(VIDEO_ID),)
	$(error Could not extract VIDEO_ID from: $(VIDEO))
endif

clean:
	@echo "[clean] Removing all work files…"
	rm -rf "$(DOWNLOAD_DIR)" "$(AUDIO_DIR)" "$(SUBTITLE_DIR)" "$(TRANSLATED_DIR)" "$(FINAL_DIR)"

clean-intermediate:
	@echo "[clean-intermediate] Removing audio and lock files…"
	rm -rf "$(AUDIO_DIR)"
	find "$(DOWNLOAD_DIR)" "$(SUBTITLE_DIR)" "$(TRANSLATED_DIR)" "$(FINAL_DIR)" \
	  -name "*.lock" -delete 2>/dev/null || true

help:
	@echo "yt-whisper-pipeline Makefile"
	@echo ""
	@echo "Targets:"
	@echo "  make all VIDEO=<url>             Run full pipeline"
	@echo "  make download VIDEO=<url>        Download video"
	@echo "  make transcribe VIDEO=<url>      Transcribe (auto-downloads)"
	@echo "  make translate VIDEO=<url>       Translate (auto-transcribes)"
	@echo "  make burn VIDEO=<url>            Burn subs (auto-translates)"
	@echo "  make setup                       Create .venv + install deps"
	@echo "  make clean                       Delete all work/ files"
	@echo "  make clean-intermediate          Delete audio/ + lock files"
	@echo ""
	@echo "Options:"
	@echo "  TGT_LANG=zh    Target language (default: zh)"
	@echo "  SRC_LANG=auto  Source language (default: auto)"
