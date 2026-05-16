"""
Shared utilities for the yt-whisper-pipeline.
"""

import logging
import os
import re
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Optional

import yaml


# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------

def get_logger(name: str, level: int = logging.INFO) -> logging.Logger:
    logger = logging.getLogger(name)
    if not logger.handlers:
        handler = logging.StreamHandler(sys.stdout)
        handler.setFormatter(
            logging.Formatter("%(asctime)s [%(levelname)s] %(name)s: %(message)s",
                              datefmt="%Y-%m-%d %H:%M:%S")
        )
        logger.addHandler(handler)
    logger.setLevel(level)
    return logger


# ---------------------------------------------------------------------------
# Config loading
# ---------------------------------------------------------------------------

_ENV_PATTERN = re.compile(r"\$\{env:([^}]+)\}")
_VAR_PATTERN = re.compile(r"\$\{([^}:]+)\}")


def _expand_env(value: str) -> str:
    """Replace ${env:VAR} with the corresponding environment variable."""
    def _replace(m: re.Match) -> str:
        var = m.group(1)
        val = os.environ.get(var)
        if val is None:
            return ""          # silently empty – callers validate later
        return val
    return _ENV_PATTERN.sub(_replace, value)


def _expand_vars(value: str, context: dict) -> str:
    """Replace ${var} references using already-resolved keys in *context*."""
    def _replace(m: re.Match) -> str:
        key = m.group(1)
        return str(context.get(key, m.group(0)))
    return _VAR_PATTERN.sub(_replace, value)


def _resolve(obj: Any, context: dict) -> Any:
    if isinstance(obj, str):
        result = _expand_env(obj)
        result = _expand_vars(result, context)
        return result
    if isinstance(obj, dict):
        resolved = {}
        for k, v in obj.items():
            resolved[k] = _resolve(v, context)
            if isinstance(resolved[k], str):
                context[k] = resolved[k]
        return resolved
    if isinstance(obj, list):
        return [_resolve(item, context) for item in obj]
    return obj


def load_cfg(config_path: str | Path = None) -> dict:
    """Load and fully resolve config.yaml."""
    if config_path is None:
        # Walk up to find config.yaml relative to this file
        here = Path(__file__).resolve().parent
        config_path = here.parent / "config.yaml"
    config_path = Path(config_path)
    with config_path.open() as fh:
        raw = yaml.safe_load(fh)

    # First pass: expand top-level scalar values so nested paths can reference them
    context: dict = {}
    resolved = _resolve(raw, context)

    # Expand user home in all string leaves
    def _expand_home(obj: Any) -> Any:
        if isinstance(obj, str):
            return os.path.expanduser(obj)
        if isinstance(obj, dict):
            return {k: _expand_home(v) for k, v in obj.items()}
        if isinstance(obj, list):
            return [_expand_home(i) for i in obj]
        return obj

    return _expand_home(resolved)


# ---------------------------------------------------------------------------
# Directory helpers
# ---------------------------------------------------------------------------

def ensure_dir(path: str | Path) -> Path:
    p = Path(path)
    p.mkdir(parents=True, exist_ok=True)
    return p


def ensure_cfg_dirs(cfg: dict) -> None:
    for key in ("download_dir", "audio_dir", "subtitle_dir", "translated_dir", "final_dir"):
        if key in cfg:
            ensure_dir(cfg[key])


# ---------------------------------------------------------------------------
# Lock file helpers
# ---------------------------------------------------------------------------

class LockError(RuntimeError):
    pass


class Lock:
    def __init__(self, lock_path: str | Path):
        self.path = Path(lock_path)
        self._acquired = False

    def acquire(self, timeout: float = 0) -> None:
        deadline = time.monotonic() + timeout
        while True:
            if not self.path.exists():
                self.path.write_text(str(os.getpid()))
                self._acquired = True
                return
            if timeout and time.monotonic() < deadline:
                time.sleep(1)
                continue
            pid = self.path.read_text().strip()
            raise LockError(
                f"Lock file {self.path} already exists (PID {pid}). "
                "Another process may be running. Remove it manually if stale."
            )

    def release(self) -> None:
        if self._acquired and self.path.exists():
            self.path.unlink()
            self._acquired = False

    def __enter__(self):
        self.acquire()
        return self

    def __exit__(self, *_):
        self.release()


def lock_path_for(file_path: str | Path) -> Path:
    p = Path(file_path)
    return p.parent / (p.name + ".lock")


# ---------------------------------------------------------------------------
# Shell command runner
# ---------------------------------------------------------------------------

def run_cmd(
    cmd: list[str] | str,
    *,
    cwd: str | Path | None = None,
    env: dict | None = None,
    check: bool = True,
    capture: bool = False,
    logger: logging.Logger | None = None,
) -> subprocess.CompletedProcess:
    merged_env = {**os.environ, **(env or {})}
    if logger:
        display = cmd if isinstance(cmd, str) else " ".join(str(c) for c in cmd)
        logger.debug("Running: %s", display)
    result = subprocess.run(
        cmd,
        cwd=cwd,
        env=merged_env,
        check=check,
        capture_output=capture,
        text=True,
        shell=isinstance(cmd, str),
    )
    return result


# ---------------------------------------------------------------------------
# File utilities
# ---------------------------------------------------------------------------

def hash_file(path: str | Path, algorithm: str = "sha256") -> str:
    import hashlib
    h = hashlib.new(algorithm)
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def find_video_file(directory: str | Path, video_id: str) -> Optional[Path]:
    """Return the first file in *directory* whose stem starts with *video_id*."""
    directory = Path(directory)
    for ext in (".mp4", ".mkv", ".webm", ".mov"):
        candidate = directory / f"{video_id}{ext}"
        if candidate.exists():
            return candidate
    # Broader glob in case yt-dlp appended extra info
    for p in sorted(directory.glob(f"{video_id}*")):
        if p.suffix in {".mp4", ".mkv", ".webm", ".mov"}:
            return p
    return None


def find_subtitle_file(directory: str | Path, video_id: str, lang: str = "zh") -> Optional[Path]:
    directory = Path(directory)
    for ext in (".srt", ".vtt"):
        candidate = directory / f"{video_id}.{lang}{ext}"
        if candidate.exists():
            return candidate
    return None
