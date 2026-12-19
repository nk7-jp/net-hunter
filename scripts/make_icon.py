# Makes the app icon: Wi-Fi arcs over a radar sweep. Run from the repository root.
from PIL import Image, ImageDraw, ImageFilter
import math, json, os
S = 2048
img = Image.new('RGBA', (S, S))
d = ImageDraw.Draw(img)
for y in range(S):
    t = y / S
    d.line([(0, y), (S, y)], fill=(int(10 + 12 * t), int(20 + 18 * t), int(34 + 26 * t), 255))
cx, cy = S // 2, int(S * 0.70)
# radar rings
for r in [0.22, 0.38, 0.54]:
    rr = int(S * r)
    d.arc([cx - rr, cy - rr, cx + rr, cy + rr], 200, 340, fill=(80, 200, 255, 60), width=10)
# sweep wedge
sweep = Image.new('RGBA', (S, S), (0, 0, 0, 0))
sd = ImageDraw.Draw(sweep)
R = int(S * 0.56)
for i in range(40):
    a0 = 255 + i * 0.9
    sd.pieslice([cx - R, cy - R, cx + R, cy + R], a0, a0 + 1.2, fill=(60, 230, 200, int(4 + i * 2.2)))
img = Image.alpha_composite(img, sweep)
d = ImageDraw.Draw(img)
# Wi-Fi arcs with glow
glow = Image.new('RGBA', (S, S), (0, 0, 0, 0))
gd = ImageDraw.Draw(glow)
arcs = [0.16, 0.29, 0.42]
for r in arcs:
    rr = int(S * r)
    gd.arc([cx - rr, cy - rr, cx + rr, cy + rr], 225, 315, fill=(70, 230, 200, 255), width=150)
glow = glow.filter(ImageFilter.GaussianBlur(40))
img = Image.alpha_composite(img, glow)
d = ImageDraw.Draw(img)
for r in arcs:
    rr = int(S * r)
    d.arc([cx - rr, cy - rr, cx + rr, cy + rr], 225, 315, fill=(235, 255, 250, 255), width=110)
dot = int(S * 0.055)
d.ellipse([cx - dot, cy - dot, cx + dot, cy + dot], fill=(235, 255, 250, 255))
# blips
for (bx, by, c) in [(0.30, 0.36, (255, 190, 80)), (0.74, 0.30, (120, 255, 160)), (0.80, 0.52, (255, 110, 140))]:
    x, y, r = int(S * bx), int(S * by), int(S * 0.022)
    d.ellipse([x - r, y - r, x + r, y + r], fill=c + (255,))
big = img.resize((1024, 1024), Image.LANCZOS).convert('RGB')
out = 'NetHunter/Assets.xcassets/AppIcon.appiconset/'
os.makedirs(out, exist_ok=True)
images = []
for pt in [16, 32, 128, 256, 512]:
    for sc in [1, 2]:
        px = pt * sc
        fn = f'icon_{pt}x{pt}{"@2x" if sc == 2 else ""}.png'
        big.resize((px, px), Image.LANCZOS).save(out + fn)
        images.append({"idiom": "mac", "scale": f"{sc}x", "size": f"{pt}x{pt}", "filename": fn})
json.dump({"images": images, "info": {"author": "xcode", "version": 1}}, open(out + 'Contents.json', 'w'), indent=2)
json.dump({"info": {"author": "xcode", "version": 1}}, open(out + '../Contents.json', 'w'), indent=2)
big.save('/tmp/nh_icon.png')
