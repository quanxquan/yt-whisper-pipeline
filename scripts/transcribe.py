#!/usr/bin/env python3
"""
scripts/transcribe.py – Step 2: Transcribe video audio using whisper.cpp
Usage: python scripts/transcribe.py <video_path>
"""

import argparse
import shutil
import subprocess
import sys
from pathlib import Path

# Allow imports from lib/
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "lib"))
from utils import Lock, LockError, ensure_dir, get_logger, load_cfg, run_cmd

log = get_logger("transcribe")


def extract_audio(video_path: Path, audio_path: Path) -> None:
    """Extract mono 16 kHz WAV – the format whisper.cpp expects."""
    log.info("Extracting audio: %s → %s", video_path, audio_path)
    run_cmd(
        [
            "ffmpeg", "-y",
            "-i", str(video_path),
            "-vn",
            "-ar", "16000",
            "-ac", "1",
            "-c:a", "pcm_s16le",
            str(audio_path),
        ],
        logger=log,
    )


def find_whisper_binary() -> str:
    """Find the whisper-cpp binary; Homebrew 1.8+ installs it as 'whisper-cli'."""
    for name in ("whisper-cli", "whisper-cpp", "whisper", "main"):
        path = shutil.which(name)
        if path:
            return path
    raise FileNotFoundError(
        "whisper-cpp binary not found. Install it with: brew install whisper-cpp"
    )


def find_model_file(model_name: str) -> Path:
    """
    Locate the ggml model file.  Homebrew whisper-cpp 1.8+ places models
    directly under $(brew --prefix)/share/whisper-cpp/ (no models/ subdir).
    """
    result = subprocess.run(
        ["brew", "--prefix"], capture_output=True, text=True, check=True
    )
    brew_prefix = result.stdout.strip()

    search_dirs = [
        Path(brew_prefix) / "share" / "whisper-cpp",
        Path(brew_prefix) / "share" / "whisper-cpp" / "models",
        Path.home() / ".local" / "share" / "whisper" / "models",
        Path("/usr/local/share/whisper/models"),
    ]
    for base in search_dirs:
        candidate = base / f"ggml-{model_name}.bin"
        if candidate.exists():
            return candidate

    raise FileNotFoundError(
        f"Model file ggml-{model_name}.bin not found.\n"
        f"Download it with:\n"
        f"  curl -L -o /opt/homebrew/share/whisper-cpp/ggml-{model_name}.bin \\\n"
        f"    https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-{model_name}.bin"
    )


def run_whisper(
    audio_path: Path,
    output_dir: Path,
    cfg: dict,
) -> None:
    wcfg = cfg["whisper"]
    model_name = wcfg["model"]
    language = wcfg.get("language", "auto")
    beam_size = int(wcfg.get("beam_size", 5))
    temperature = float(wcfg.get("temperature", 0.0))
    use_gpu = bool(wcfg.get("use_gpu", True))

    binary = find_whisper_binary()
    model_path = find_model_file(model_name)

    # whisper-cpp writes <stem>.srt and <stem>.vtt next to its -of argument
    output_stem = output_dir / audio_path.stem

    cmd = [
        binary,
        "--model", str(model_path),
        "--file", str(audio_path),
        "--output-srt",
        "--output-vtt",
        "--output-file", str(output_stem),
        "--beam-size", str(beam_size),
        "--temperature", str(temperature),
        "--threads", "4",
    ]

    if language and language.lower() != "auto":
        cmd += ["--language", language]

    if use_gpu:
        # whisper-cpp on Apple Silicon uses Metal; pass --gpu flag if supported
        help_out = subprocess.run(
            [binary, "--help"], capture_output=True, text=True
        )
        if "--gpu" in help_out.stderr or "--gpu" in help_out.stdout:
            cmd.append("--gpu")

    log.info("Running whisper-cpp: %s", " ".join(str(c) for c in cmd))
    run_cmd(cmd, logger=log)


def main() -> None:
    parser = argparse.ArgumentParser(description="Transcribe video with whisper-cpp")
    parser.add_argument("video", help="Path to the downloaded video file")
    parser.add_argument("--config", default=None, help="Path to config.yaml")
    args = parser.parse_args()

    cfg = load_cfg(args.config)
    video_path = Path(args.video).resolve()

    if not video_path.exists():
        log.error("Video file not found: %s", video_path)
        sys.exit(1)

    video_id = video_path.stem
    subtitle_dir = Path(cfg["subtitle_dir"])
    audio_dir = Path(cfg["audio_dir"])
    ensure_dir(subtitle_dir)
    ensure_dir(audio_dir)

    # Determine expected language tag for output filename
    whisper_lang = cfg["whisper"].get("language", "auto")
    lang_tag = "auto" if whisper_lang == "auto" else whisper_lang

    srt_out = subtitle_dir / f"{video_id}.{lang_tag}.srt"
    vtt_out = subtitle_dir / f"{video_id}.{lang_tag}.vtt"

    # Skip if both output files already exist
    if srt_out.exists() and vtt_out.exists():
        log.info("Subtitles already exist – skipping transcription.")
        log.info("  SRT: %s", srt_out)
        log.info("  VTT: %s", vtt_out)
        sys.exit(0)

    lock_file = subtitle_dir / f"{video_id}.transcribe.lock"
    try:
        with Lock(lock_file):
            log.info("=== Transcription started ===")
            log.info("Video: %s", video_path)

            # Extract audio
            audio_path = audio_dir / f"{video_id}.wav"
            if not audio_path.exists():
                extract_audio(video_path, audio_path)
            else:
                log.info("Audio already extracted: %s", audio_path)

            # Run whisper – it writes files using stem name; we then rename
            run_whisper(audio_path, subtitle_dir, cfg)

            # whisper-cpp names files after the input audio stem
            raw_srt = subtitle_dir / f"{video_id}.srt"
            raw_vtt = subtitle_dir / f"{video_id}.vtt"

            if raw_srt.exists() and raw_srt != srt_out:
                raw_srt.rename(srt_out)
                log.info("Renamed → %s", srt_out)
            if raw_vtt.exists() and raw_vtt != vtt_out:
                raw_vtt.rename(vtt_out)
                log.info("Renamed → %s", vtt_out)

            if srt_out.exists():
                log.info("=== Transcription complete ===")
                log.info("  SRT: %s", srt_out)
            else:
                log.error("Expected SRT not found: %s", srt_out)
                sys.exit(1)

    except LockError as exc:
        log.error("%s", exc)
        sys.exit(1)


if __name__ == "__main__":
    main()
