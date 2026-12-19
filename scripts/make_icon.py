from PIL import Image, ImageDraw, ImageFilter
import math, json, os
S=2048  # supersample
img=Image.new('RGBA',(S,S),(0,0,0,0))
# rounded square 824/1024 of canvas
m=int(S*100/1024); r=int(S*185/1024)
bg=Image.new('RGBA',(S,S))
d=ImageDraw.Draw(bg)
for y in range(S):
    t=y/S
    c=(int(14+10*t),int(18+14*t),int(28+22*t),255)
    d.line([(0,y),(S,y)],fill=c)
# Full-bleed square: macOS applies its own rounded mask, and a transparent margin makes it
# put the art on a grey plate.
mask=Image.new('L',(S,S),255)
img.paste(bg,(0,0),mask)
d=ImageDraw.Draw(img)
# spectrum bars
x0,x1=m+170,S-m-170; base=S-m-300; n=14; w=(x1-x0)/n
for i in range(n):
    h=(0.25+0.65*abs(math.sin(i*0.55+0.6))*(1-i/n*0.55))*(base-(m+330))
    if i>=10: h*=0.25  # cut-off: "fake hi-res" wall
    t=i/(n-1)
    col=(int(60+195*t),int(220-120*t),int(200-150*t),255)
    d.rounded_rectangle([x0+i*w+w*0.14, base-h, x0+(i+1)*w-w*0.14, base], int(w*0.2), fill=col)
# baseline
d.rounded_rectangle([x0, base+30, x1, base+52], 11, fill=(255,255,255,70))
# magnifier ring (hunter)
cx,cy,rr=int(S*0.60),int(S*0.42),int(S*0.17)
glow=Image.new('RGBA',(S,S),(0,0,0,0)); gd=ImageDraw.Draw(glow)
gd.ellipse([cx-rr,cy-rr,cx+rr,cy+rr],outline=(70,230,200,255),width=70)
glow=glow.filter(ImageFilter.GaussianBlur(30))
img=Image.alpha_composite(img,Image.composite(glow,Image.new('RGBA',(S,S),(0,0,0,0)),mask))
d=ImageDraw.Draw(img)
d.ellipse([cx-rr,cy-rr,cx+rr,cy+rr],outline=(235,255,250,255),width=46)
a=math.radians(45); sx,sy=cx+rr*math.cos(a)*1.02,cy+rr*math.sin(a)*1.02
ex,ey=sx+S*0.13,sy+S*0.13
d.line([(sx,sy),(ex,ey)],fill=(235,255,250,255),width=78)
d.ellipse([ex-39,ey-39,ex+39,ey+39],fill=(235,255,250,255))
img=Image.composite(img,Image.new('RGBA',(S,S),(0,0,0,0)),mask)
big=img.crop((m,m,S-m,S-m)).resize((1024,1024),Image.LANCZOS).convert('RGB')
out='HiResHunter/Assets.xcassets/AppIcon.appiconset/'
os.makedirs(out,exist_ok=True)
images=[]
for pt in [16,32,128,256,512]:
    for sc in [1,2]:
        px=pt*sc; fn=f'icon_{pt}x{pt}{"@2x" if sc==2 else ""}.png'
        big.resize((px,px),Image.LANCZOS).save(out+fn)
        images.append({"idiom":"mac","scale":f"{sc}x","size":f"{pt}x{pt}","filename":fn})
json.dump({"images":images,"info":{"author":"xcode","version":1}},open(out+'Contents.json','w'),indent=2)
json.dump({"info":{"author":"xcode","version":1}},open(out+'../Contents.json','w'),indent=2)
big.save('/tmp/icon_preview.png')
