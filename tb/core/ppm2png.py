"""PPM frame dump -> PNG (pixels doubled vertically for the 4:3 look with -t)."""
import sys
from PIL import Image
for f in sys.argv[1:]:
    if f == '-t':
        continue
    im = Image.open(f)
    if '-t' in sys.argv:
        im = im.resize((im.width, im.height * 2), Image.NEAREST)
    im.save(f.rsplit('.', 1)[0] + '.png')
