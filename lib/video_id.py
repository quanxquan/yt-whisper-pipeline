#!/usr/bin/env python3
"""lib/video_id.py — extract YouTube video ID from a URL.
Usage: python lib/video_id.py <url>
"""
import re, sys
url = sys.argv[1]
for pat in [r'[?&]v=([A-Za-z0-9_-]{11})',
            r'youtu\.be/([A-Za-z0-9_-]{11})',
            r'/shorts/([A-Za-z0-9_-]{11})']:
    m = re.search(pat, url)
    if m:
        print(m.group(1))
        sys.exit(0)
print("unknown_video")
