# Vẽ lại Resources/AppIcon.png (1024x1024). Chạy từ gốc repo: python3 scripts/make_icon.py (cần Pillow).
from PIL import Image, ImageDraw, ImageFilter
import math
S=1024
img=Image.new("RGBA",(S,S),(0,0,0,0))
# rounded square with vertical gradient (macOS icon grid: ~824px body)
pad=100; r=185
grad=Image.new("RGBA",(S,S))
gd=ImageDraw.Draw(grad)
top=(217,119,87); bot=(176,74,52)   # warm terracotta
for y in range(S):
    t=y/S
    c=tuple(int(top[i]*(1-t)+bot[i]*t) for i in range(3))+(255,)
    gd.line([(0,y),(S,y)],fill=c)
mask=Image.new("L",(S,S),0)
ImageDraw.Draw(mask).rounded_rectangle([pad,pad,S-pad,S-pad],radius=r,fill=255)
# shadow
sh=Image.new("RGBA",(S,S),(0,0,0,0))
ImageDraw.Draw(sh).rounded_rectangle([pad,pad+14,S-pad,S-pad+14],radius=r,fill=(0,0,0,90))
sh=sh.filter(ImageFilter.GaussianBlur(18))
img.alpha_composite(sh)
body=Image.new("RGBA",(S,S),(0,0,0,0)); body.paste(grad,(0,0),mask)
img.alpha_composite(body)
d=ImageDraw.Draw(img)
cx,cy=S//2,400
cream=(253,246,236,255)
kids=[(300,690),(512,730),(724,690)]
for (x,y) in kids:
    d.line([(cx,cy),(x,y)],fill=(253,246,236,200),width=26)
d.ellipse([cx-120,cy-120,cx+120,cy+120],fill=cream)
# small sparkle in center node
for a in range(6):
    ang=a*math.pi/3+math.pi/2
    d.line([(cx,cy),(cx+70*math.cos(ang),cy+70*math.sin(ang))],fill=(201,100,66,255),width=22)
d.ellipse([cx-24,cy-24,cx+24,cy+24],fill=(201,100,66,255))
for (x,y) in kids:
    d.ellipse([x-70,y-70,x+70,y+70],fill=cream)
    d.ellipse([x-26,y-26,x+26,y+26],fill=(201,100,66,255))
img.save("Resources/AppIcon.png")
