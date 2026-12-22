"""Subset the bundled rounded face to the few signs the first web screen needs.

Run from the project root after changing CHARACTERS in tool/web_fonts.py.
Needs the HarfBuzz hb-subset CLI.
"""
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tool'))
from web_fonts import CHARACTERS, START_FILES, START_SOURCE

for name in START_FILES:
    subprocess.run([
        'hb-subset', str(ROOT / 'assets/fonts' / name.replace('Start', 'Rounded')),
        '--text=' + CHARACTERS, '--drop-tables+=GSUB,GPOS,GDEF,COLR,CPAL',
        '--output-file=' + str(START_SOURCE / name),
    ], check=True)
