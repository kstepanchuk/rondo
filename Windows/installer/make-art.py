"""Generate installer artwork using Rondo's own canonical icon."""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont
root = Path(__file__).resolve().parent
icon = Image.open(root.parent.parent / 'docs/icon.png').convert('RGBA')
bg = Image.new('RGB',(492,942),'#121215')
draw=ImageDraw.Draw(bg)
# Subtle radial rings and red accent anchored to the canonical mark.
for radius in (230,285,340,395):
    draw.ellipse((246-radius,310-radius,246+radius,310+radius),outline='#212126',width=2)
draw.rectangle((0,0,492,9),fill='#E52930')
icon=icon.resize((410,410),Image.Resampling.LANCZOS)
bg.paste(icon,(41,120),icon)
f='/System/Library/Fonts/Supplemental/Arial Bold.ttf'
regular='/System/Library/Fonts/Supplemental/Arial.ttf'
def center(text,y,font,fill):
    draw.text((246,y),text,font=font,fill=fill,anchor='mt')
center('Rondo',560,ImageFont.truetype(f,76),'#F1F1F3')
center('BLOOD PREVIEW',660,ImageFont.truetype(f,25),'#E52930')
draw.line((190,718,302,718),fill='#77777D',width=2)
center('WINDOWS  •  X64',754,ImageFont.truetype(regular,23),'#A6A6AD')
center('0.1.6',799,ImageFont.truetype(regular,23),'#A6A6AD')
bg.save(root/'wizard.png')
Image.open(root.parent.parent/'docs/icon.png').resize((192,192),Image.Resampling.LANCZOS).save(root/'wizard-small.png')
