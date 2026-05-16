#!/usr/bin/env python3
"""lib/cfg_get.py — read a dotted key from config.yaml.
Usage: python lib/cfg_get.py <dotted.key>
"""
import sys, pathlib
sys.path.insert(0, str(pathlib.Path(__file__).parent))
from utils import load_cfg

cfg_path = pathlib.Path(__file__).parent.parent / "config.yaml"
cfg = load_cfg(cfg_path)
keys = sys.argv[1].split(".")
val = cfg
for k in keys:
    val = val[k]
print(val)
