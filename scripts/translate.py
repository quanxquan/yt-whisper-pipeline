#!/usr/bin/env python3
"""
scripts/translate.py – Step 3: Translate SRT/VTT subtitles
Usage: python scripts/translate.py <subtitle.srt> --tgt-lang zh [--src-lang en]

Backends: openai | deepl | local (HuggingFace MarianMT / any seq2seq)
"""

import argparse
import re
import sys
import time
from pathlib import Path
from typing import Optional

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "lib"))
from utils import Lock, LockError, ensure_dir, get_logger, load_cfg

log = get_logger("translate")


# ---------------------------------------------------------------------------
# SRT parsing
# ---------------------------------------------------------------------------

SRT_BLOCK = re.compile(
    r"(\d+)\n"                              # sequence number
    r"(\d{2}:\d{2}:\d{2},\d{3} --> \d{2}:\d{2}:\d{2},\d{3})\n"  # timestamps
    r"((?:.+\n?)+)",                         # text (one or more lines)
    re.MULTILINE,
)


def parse_srt(text: str) -> list[dict]:
    """Parse SRT into a list of {seq, ts, text} dicts."""
    blocks = []
    for m in SRT_BLOCK.finditer(text.strip() + "\n\n"):
        blocks.append({
            "seq": m.group(1),
            "ts": m.group(2),
            "text": m.group(3).strip(),
        })
    return blocks


def render_srt(blocks: list[dict]) -> str:
    parts = []
    for b in blocks:
        parts.append(f"{b['seq']}\n{b['ts']}\n{b['text']}\n")
    return "\n".join(parts) + "\n"


def srt_to_vtt(srt_text: str) -> str:
    vtt = "WEBVTT\n\n"
    vtt += srt_text.replace(",", ".", 1)  # timestamp comma→dot per block
    # More precise: replace all timestamp commas
    vtt = re.sub(r"(\d{2}:\d{2}:\d{2}),(\d{3})", r"\1.\2", srt_text)
    return "WEBVTT\n\n" + vtt


# ---------------------------------------------------------------------------
# Backend: OpenAI
# ---------------------------------------------------------------------------

def _translate_openai(blocks: list[dict], cfg: dict, src_lang: str, tgt_lang: str) -> list[dict]:
    import openai

    ocfg = cfg["translate"]["openai"]
    api_key = ocfg.get("api_key", "")
    if not api_key:
        raise ValueError("OPENAI_API_KEY is not set.")

    client = openai.OpenAI(api_key=api_key)
    model = ocfg.get("model", "gpt-4o-mini")
    prompt_template = ocfg.get("prompt", "Translate from {src_lang} to {tgt_lang}:\n{content}")

    # Batch blocks into chunks of ~50 to stay within token limits
    CHUNK = 50
    translated: list[dict] = []
    for i in range(0, len(blocks), CHUNK):
        chunk = blocks[i : i + CHUNK]
        content = render_srt(chunk)
        prompt = prompt_template.format(src_lang=src_lang, tgt_lang=tgt_lang, content=content)

        log.info("OpenAI translate blocks %d–%d …", i + 1, i + len(chunk))
        response = client.chat.completions.create(
            model=model,
            messages=[{"role": "user", "content": prompt}],
            temperature=0,
        )
        translated_text = response.choices[0].message.content.strip()
        translated_blocks = parse_srt(translated_text)

        # If the model returned a different number of blocks, preserve originals
        if len(translated_blocks) == len(chunk):
            for orig, trans in zip(chunk, translated_blocks):
                translated.append({**orig, "text": trans["text"]})
        else:
            log.warning(
                "Block count mismatch (expected %d, got %d) – keeping originals for this chunk",
                len(chunk), len(translated_blocks),
            )
            translated.extend(chunk)

        if i + CHUNK < len(blocks):
            time.sleep(0.5)  # gentle rate-limit

    return translated


# ---------------------------------------------------------------------------
# Backend: DeepL
# ---------------------------------------------------------------------------

def _translate_deepl(blocks: list[dict], cfg: dict, src_lang: str, tgt_lang: str) -> list[dict]:
    import requests

    auth_key = cfg["translate"]["deepl"].get("auth_key", "")
    if not auth_key:
        raise ValueError("DEEPL_AUTH_KEY is not set.")

    url = "https://api-free.deepl.com/v2/translate"
    CHUNK = 50
    translated: list[dict] = []

    for i in range(0, len(blocks), CHUNK):
        chunk = blocks[i : i + CHUNK]
        texts = [b["text"] for b in chunk]
        payload = {
            "auth_key": auth_key,
            "text": texts,
            "target_lang": tgt_lang.upper(),
        }
        if src_lang and src_lang.lower() != "auto":
            payload["source_lang"] = src_lang.upper()

        log.info("DeepL translate blocks %d–%d …", i + 1, i + len(chunk))
        resp = requests.post(url, data=payload, timeout=60)
        resp.raise_for_status()
        results = resp.json()["translations"]

        for orig, result in zip(chunk, results):
            translated.append({**orig, "text": result["text"]})

        if i + CHUNK < len(blocks):
            time.sleep(0.3)

    return translated


# ---------------------------------------------------------------------------
# Backend: Local (HuggingFace MarianMT)
# ---------------------------------------------------------------------------

def _translate_local(blocks: list[dict], cfg: dict, src_lang: str, tgt_lang: str) -> list[dict]:
    from transformers import MarianMTModel, MarianTokenizer

    lcfg = cfg["translate"]["local"]
    model_name = lcfg.get("model_name", "Helsinki-NLP/opus-mt-en-zh")
    device_str = lcfg.get("device", "cpu")

    # Resolve MPS on Apple Silicon
    import torch
    if device_str == "mps":
        if not torch.backends.mps.is_available():
            log.warning("MPS not available, falling back to CPU")
            device_str = "cpu"
    device = torch.device(device_str)

    log.info("Loading local model: %s on %s", model_name, device)
    tokenizer = MarianTokenizer.from_pretrained(model_name)
    model = MarianMTModel.from_pretrained(model_name).to(device)

    BATCH = 16
    translated: list[dict] = []

    for i in range(0, len(blocks), BATCH):
        chunk = blocks[i : i + BATCH]
        texts = [b["text"] for b in chunk]
        encoded = tokenizer(texts, return_tensors="pt", padding=True, truncation=True, max_length=512)
        encoded = {k: v.to(device) for k, v in encoded.items()}

        with torch.no_grad():
            generated = model.generate(**encoded)

        decoded = tokenizer.batch_decode(generated, skip_special_tokens=True)
        for orig, trans_text in zip(chunk, decoded):
            translated.append({**orig, "text": trans_text})

        log.info("Local translate batch %d–%d done", i + 1, i + len(chunk))

    return translated


# ---------------------------------------------------------------------------
# Main dispatcher
# ---------------------------------------------------------------------------

BACKENDS = {
    "openai": _translate_openai,
    "deepl": _translate_deepl,
    "local": _translate_local,
}


def translate_subtitle(
    srt_path: Path,
    output_dir: Path,
    cfg: dict,
    tgt_lang: str,
    src_lang: str = "auto",
) -> tuple[Path, Path]:
    srt_text = srt_path.read_text(encoding="utf-8")
    blocks = parse_srt(srt_text)
    if not blocks:
        raise ValueError(f"No subtitle blocks found in {srt_path}")
    log.info("Parsed %d subtitle blocks from %s", len(blocks), srt_path)

    provider = cfg["translate"].get("provider", "openai")
    fn = BACKENDS.get(provider)
    if fn is None:
        raise ValueError(f"Unknown translation provider: {provider!r}")

    log.info("Translating %d blocks via %s (%s → %s)", len(blocks), provider, src_lang, tgt_lang)
    translated_blocks = fn(blocks, cfg, src_lang, tgt_lang)

    stem = srt_path.stem  # e.g. "abcde12345.auto"
    # Strip existing lang tag if present (anything after last dot in stem)
    base_parts = stem.rsplit(".", 1)
    base_id = base_parts[0]

    out_srt = output_dir / f"{base_id}.{tgt_lang}.srt"
    out_vtt = output_dir / f"{base_id}.{tgt_lang}.vtt"

    out_srt_text = render_srt(translated_blocks)
    out_srt.write_text(out_srt_text, encoding="utf-8")
    log.info("Wrote SRT: %s", out_srt)

    out_vtt.write_text(srt_to_vtt(out_srt_text), encoding="utf-8")
    log.info("Wrote VTT: %s", out_vtt)

    return out_srt, out_vtt


def main() -> None:
    parser = argparse.ArgumentParser(description="Translate subtitle file")
    parser.add_argument("subtitle", help="Path to input .srt file")
    parser.add_argument("--tgt-lang", required=True, help="Target language code (e.g. zh, es, fr)")
    parser.add_argument("--src-lang", default="auto", help="Source language code (default: auto)")
    parser.add_argument("--output-dir", default=None, help="Output directory (default: translated_dir from config)")
    parser.add_argument("--config", default=None, help="Path to config.yaml")
    args = parser.parse_args()

    cfg = load_cfg(args.config)
    srt_path = Path(args.subtitle).resolve()

    if not srt_path.exists():
        log.error("Subtitle file not found: %s", srt_path)
        sys.exit(1)

    output_dir = Path(args.output_dir) if args.output_dir else Path(cfg["translated_dir"])
    ensure_dir(output_dir)

    # Derive video_id (first segment of stem before any dots)
    base_parts = srt_path.stem.rsplit(".", 1)
    base_id = base_parts[0]
    out_srt = output_dir / f"{base_id}.{args.tgt_lang}.srt"
    out_vtt = output_dir / f"{base_id}.{args.tgt_lang}.vtt"

    if out_srt.exists() and out_vtt.exists():
        log.info("Translated subtitles already exist – skipping.")
        log.info("  SRT: %s", out_srt)
        log.info("  VTT: %s", out_vtt)
        sys.exit(0)

    lock_file = output_dir / f"{base_id}.{args.tgt_lang}.translate.lock"
    try:
        with Lock(lock_file):
            log.info("=== Translation started ===")
            out_srt, out_vtt = translate_subtitle(
                srt_path, output_dir, cfg, args.tgt_lang, args.src_lang
            )
            log.info("=== Translation complete ===")
            log.info("  SRT: %s", out_srt)
            log.info("  VTT: %s", out_vtt)
    except LockError as exc:
        log.error("%s", exc)
        sys.exit(1)


if __name__ == "__main__":
    main()
