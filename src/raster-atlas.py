"""Regenerate raster.bin from google/fonts main/ofl/lato/Lato-Regular.ttf.
The derived Flow atlas is distributed under raster-OFL.txt.
"""
import hashlib
from pathlib import Path
import sys
from PIL import Image, ImageDraw, ImageFont

source = Path(sys.argv[1])
assert hashlib.sha256(source.read_bytes()).hexdigest() == 'd636e4683231f931eda222d588e944d082bfd3bdba02f928bee461c0f185b251'
font = ImageFont.truetype(source, 48)
with Path(__file__).with_name('raster.bin').open('wb') as out:
    for code in range(32, 127):
        tile = Image.new('L', (64, 64))
        ImageDraw.Draw(tile).text((6, 46), chr(code), font=font, fill=255, anchor='ls')
        if code != 32:
            l, t, r, b = tile.getbbox()
            assert min(l, t) > 0 and max(r, b) < 64
        out.write(bytes([round(font.getlength(chr(code)) * 4)]))
        out.write(tile.tobytes())
