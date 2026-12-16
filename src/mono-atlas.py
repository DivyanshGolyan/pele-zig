"""Generate a 4-bit atlas from JetBrains Mono v2.304 Regular (mono-OFL.txt)."""
import hashlib
from pathlib import Path
import sys
from PIL import Image, ImageDraw, ImageFont

source = Path(sys.argv[1])
assert hashlib.sha256(source.read_bytes()).hexdigest() == 'a0bf60ef0f83c5ed4d7a75d45838548b1f6873372dfac88f71804491898d138f'
font = ImageFont.truetype(source, 36)
with Path(__file__).with_name('mono.bin').open('wb') as out:
    for code in range(32, 127):
        tile = Image.new('L', (32, 48))
        ImageDraw.Draw(tile).text((5, 35), chr(code), font=font, fill=255, anchor='ls')
        if code != 32:
            l, t, r, b = tile.getbbox()
            assert min(l, t) > 0 and r < 32 and b < 48
        data = tile.tobytes()
        out.write(bytes((round(a / 17) << 4) | round(b / 17) for a, b in zip(data[::2], data[1::2])))
