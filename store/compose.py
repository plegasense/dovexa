"""Compone las capturas de la ficha de Play (1080x1920) a partir de capturas reales de la app."""
import re, sys, json
from PIL import Image, ImageDraw, ImageFont, ImageFilter

FONT = "../branding/fonts/Roboto-Medium.ttf"
INK, MINT, ORANGE = (13, 27, 30), (94, 234, 212), (251, 146, 60)
W, H = 1080, 1920
CROP = (0, 66, 1080, 2335)  # sin la barra de estado ni la de gestos: la interfaz entera

FONT_SPEC = (FONT, 0)
CJK = "../branding/fonts/noto/NotoSansCJK-Regular.ttc"
CJK_INDEX = {"ja": 0, "ko": 1, "zh": 2, "tw": 3}


CT_FONTS = {"hi": "../branding/fonts/noto/NotoSansDevanagari-VF.ttf", "th": "../branding/fonts/noto/NotoSansThai-Regular.ttf"}
_CT = None


def use_language(code):
    """Elige la tipografía: Roboto para latino/cirílico, Noto Sans CJK para ja/ko/zh/tw y CoreText para hi/th."""
    global FONT_SPEC, _CT
    _CT = CT_FONTS.get(code)
    if _CT:
        import ctrender
        ctrender.install()
    FONT_SPEC = (CJK, CJK_INDEX[code]) if code in CJK_INDEX else (FONT, 0)


def font(sz):
    if _CT:
        import ctrender
        return ctrender.CTFont(_CT, FONT, sz)
    return ImageFont.truetype(FONT_SPEC[0], sz, index=FONT_SPEC[1])

def bg():
    im = Image.new("RGB", (W, H), INK)
    px = im.load()
    top, bot = (13, 27, 30), (18, 78, 88)
    for y in range(H):
        t = (y / H) ** 1.6
        c = tuple(int(top[i] + (bot[i] - top[i]) * t) for i in range(3))
        for x in range(W): px[x, y] = c
    return im

def wrap(d, text, f, maxw):
    """Parte en líneas lo más igualadas posible; un "\\n" en el texto fuerza el salto."""
    out = []
    for part in text.split("\n"):
        # japonés y chino parten por carácter (sin romper palabras latinas ni empezar línea con puntuación)
        if re.search("[\u3040-\u30ff\u4e00-\u9fff]", part):
            words, sep = re.findall("(?:[A-Za-z0-9]+|.)[、。，．）]*", part), ""
        else:
            words, sep = (part.split(), " ") if " " in part else (list(part), "")
        def greedy(limit):
            lines, cur = [], ""
            for w in words:
                t = cur + sep + w if cur else w
                if d.textlength(t, font=f) <= limit or not cur: cur = t
                else: lines.append(cur); cur = w
            return [ln.strip() for ln in lines + [cur]]
        lines, limit = greedy(maxw), maxw - 10
        while len(lines) > 1 and limit > maxw / 3 and len(greedy(limit)) == len(greedy(maxw)):
            lines, limit = greedy(limit), limit - 10
        out += lines
    return out

def phone(shot, scale=0.78, crop=None):
    s = Image.open(shot).convert("RGB")
    if crop: s = s.crop(crop)
    sw, sh = int(s.width * scale), int(s.height * scale)
    s = s.resize((sw, sh), Image.LANCZOS)
    pad, rad = 14, 56
    fw, fh = sw + pad * 2, sh + pad * 2
    frame = Image.new("RGBA", (fw, fh), (0, 0, 0, 0))
    d = ImageDraw.Draw(frame)
    d.rounded_rectangle((0, 0, fw - 1, fh - 1), rad + pad, fill=(6, 11, 12, 255), outline=(52, 74, 79, 255), width=3)
    m = Image.new("L", (sw, sh), 0)
    ImageDraw.Draw(m).rounded_rectangle((0, 0, sw - 1, sh - 1), rad, fill=255)
    frame.paste(s, (pad, pad), m)
    return frame

def slide(out, shot, tag, title, sub, scale=0.74, crop=CROP, top=None):
    im = bg().convert("RGBA")
    d = ImageDraw.Draw(im)
    x0 = 72
    f_tag, f_t, f_s = font(34), font(78), font(40)
    tw = d.textlength(tag, font=f_tag)
    ov = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(ov).rounded_rectangle((x0, 96, x0 + tw + 48, 96 + 66), 33, fill=(94, 234, 212, 40), outline=MINT, width=2)
    im.alpha_composite(ov)
    d = ImageDraw.Draw(im)
    d.text((x0 + 24, 96 + 33), tag, font=f_tag, fill=MINT, anchor="lm")
    y = 200
    for ln in wrap(d, title, f_t, W - 2 * x0):
        d.text((x0, y), ln, font=f_t, fill=(255, 255, 255)); y += 90
    y += 30 if _CT or FONT_SPEC[0] == CJK else 18
    for ln in wrap(d, sub, f_s, W - 2 * x0):
        d.text((x0, y), ln, font=f_s, fill=(168, 196, 202)); y += 54
    py = top if top else y + 40
    scale = min(scale, (H - py - 40 - 28) / (crop[3] - crop[1]))  # el teléfono cabe entero
    ph = phone(shot, scale, crop)
    px = (W - ph.width) // 2
    glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(glow).rounded_rectangle((px - 10, py - 10, px + ph.width + 10, py + ph.height), 100, fill=(94, 234, 212, 55))
    im.alpha_composite(glow.filter(ImageFilter.GaussianBlur(40)))
    im.alpha_composite(ph, (px, py))
    im.convert("RGB").save(out, optimize=True)
    print(out)

if __name__ == "__main__":
    spec = json.load(open(sys.argv[1]))
    for s in spec:
        slide(s["out"], s["shot"], s["tag"], s["title"], s["sub"], s.get("scale", 0.74), tuple(s["crop"]) if s.get("crop") else CROP, s.get("top"))

def free_slide(out, tagline="Visor CAD y 3D", items=None, foot=("Los archivos de taller que te llegan,", "abiertos en el móvil.")):
    items = items or [("Gratis de verdad", "Sin suscripciones ni compras dentro de la app"),
                      ("Sin anuncios", "Nada que cierre ni que te interrumpa"),
                      ("Sin cuenta", "Abre y trabaja, sin registrarte"),
                      ("Sin conexión", "Sin permiso de Internet: la app no envía nada por sí sola")]
    im = bg().convert("RGBA")
    d = ImageDraw.Draw(im)
    icon = Image.open("../app/assets/icon/icon_square.png").convert("RGB").resize((220, 220), Image.LANCZOS)
    m = Image.new("L", (220, 220), 0); ImageDraw.Draw(m).rounded_rectangle((0, 0, 219, 219), 54, fill=255)
    im.paste(icon, (72, 120), m)
    d.text((332, 232), "Dovexa", font=ImageFont.truetype(FONT, 120), fill="white", anchor="ls")
    d.text((336, 296), tagline, font=font(46), fill=(168, 196, 202), anchor="ls")
    y = 470
    for t, sub in items:
        ov = Image.new("RGBA", (W, H), (0, 0, 0, 0))
        ImageDraw.Draw(ov).rounded_rectangle((72, y, W - 72, y + 190), 40, fill=(255, 255, 255, 14), outline=(94, 234, 212, 70), width=2)
        im.alpha_composite(ov)
        d = ImageDraw.Draw(im)
        d.ellipse((108, y + 62, 174, y + 128), fill=MINT)
        d.line((124, y + 96, 138, y + 111, 160, y + 80), fill=INK, width=9, joint="curve")
        d.text((208, y + 70), t, font=font(54), fill="white", anchor="ls")
        f = font(33)
        for i2, ln in enumerate(wrap(d, sub, f, W - 72 - 208 - 40)[:2]):
            d.text((208, y + 118 + i2 * 40), ln, font=f, fill=(168, 196, 202), anchor="ls")
        y += 220
    for k, ln in enumerate(["STEP · IGES · DXF · DWG · SVG · HPGL","STL · 3MF · OBJ · PLY · glTF · VRML", "G-code · bgcode · LAS · LAZ · E57 · PCD"]):
        d.text((W // 2, 1450 + 60 * k), ln, font=ImageFont.truetype(FONT, 38), fill=MINT, anchor="mm")
    sz = 46
    while max(d.textlength(t, font=font(sz)) for t in foot) > W - 160: sz -= 1
    for k, t in enumerate(foot):
        d.text((W // 2, 1700 + 60 * k), t, font=font(sz), fill="white", anchor="mm")
    im.convert("RGB").save(out, optimize=True); print(out)


TW, TH = 2560, 1600


def tablet_bg():
    im = Image.new("RGB", (TW, TH), INK)
    px = im.load()
    top, bot = (13, 27, 30), (18, 78, 88)
    for y in range(TH):
        t = (y / TH) ** 1.6
        c = tuple(int(top[i] + (bot[i] - top[i]) * t) for i in range(3))
        for x in range(TW): px[x, y] = c
    return im.convert("RGBA")


def tablet_slide(out, shot, tag, title, sub):
    """Como slide(), pero apaisada (2560x1600): mismo fondo, etiqueta, titular, subtítulo y marco."""
    im = tablet_bg()
    d = ImageDraw.Draw(im)
    x0 = 120
    f_tag, f_t, f_s = font(40), font(88), font(46)
    tw = d.textlength(tag, font=f_tag)
    ov = Image.new("RGBA", (TW, TH), (0, 0, 0, 0))
    ImageDraw.Draw(ov).rounded_rectangle((x0, 60, x0 + tw + 56, 60 + 74), 37, fill=(94, 234, 212, 40), outline=MINT, width=2)
    im.alpha_composite(ov)
    d = ImageDraw.Draw(im)
    d.text((x0 + 28, 60 + 37), tag, font=f_tag, fill=MINT, anchor="lm")
    y = 150
    for ln in wrap(d, title.replace("\n", " "), f_t, TW - 2 * x0):
        d.text((x0, y), ln, font=f_t, fill=(255, 255, 255)); y += 100
    y += 12 if _CT or FONT_SPEC[0] == CJK else 4
    for ln in wrap(d, sub.replace("\n", " "), f_s, TW - 2 * x0):
        d.text((x0, y), ln, font=f_s, fill=(168, 196, 202)); y += 58
    s = Image.open(shot).convert("RGB").crop((0, 72, 2560, 1560))
    py = y + 30
    ch = TH - py - 40 - 28
    cw = int(s.width * ch / s.height)
    s = s.resize((cw, ch), Image.LANCZOS)
    pad = 14
    frame = Image.new("RGBA", (cw + 2 * pad, ch + 2 * pad), (0, 0, 0, 0))
    ImageDraw.Draw(frame).rounded_rectangle((0, 0, frame.width - 1, frame.height - 1), 54, fill=(6, 11, 12, 255), outline=(52, 74, 79, 255), width=3)
    m = Image.new("L", s.size, 0); ImageDraw.Draw(m).rounded_rectangle((0, 0, s.width - 1, s.height - 1), 42, fill=255)
    frame.paste(s, (pad, pad), m)
    fx = (TW - frame.width) // 2
    glow = Image.new("RGBA", (TW, TH), (0, 0, 0, 0))
    ImageDraw.Draw(glow).rounded_rectangle((fx - 10, py - 10, fx + frame.width + 10, py + frame.height), 100, fill=(94, 234, 212, 55))
    im.alpha_composite(glow.filter(ImageFilter.GaussianBlur(40)))
    im.alpha_composite(frame, (fx, py))
    im.convert("RGB").save(out, optimize=True); print(out)


def tablet_free_slide(out, tagline, items, foot):
    """La imagen «gratis» apaisada: icono y formatos a la izquierda, las cuatro tarjetas a la derecha."""
    im = tablet_bg()
    d = ImageDraw.Draw(im)
    icon = Image.open("../app/assets/icon/icon_square.png").convert("RGB").resize((220, 220), Image.LANCZOS)
    m = Image.new("L", (220, 220), 0); ImageDraw.Draw(m).rounded_rectangle((0, 0, 219, 219), 54, fill=255)
    im.paste(icon, (120, 120), m)
    d.text((380, 232), "Dovexa", font=ImageFont.truetype(FONT, 120), fill="white", anchor="ls")
    d.text((384, 296), tagline, font=font(46), fill=(168, 196, 202), anchor="ls")
    for k, ln in enumerate(["STEP · IGES · DXF · DWG · SVG · HPGL", "STL · 3MF · OBJ · PLY · glTF · VRML", "G-code · bgcode · LAS · LAZ · E57 · PCD"]):
        d.text((120, 560 + 64 * k), ln, font=ImageFont.truetype(FONT, 40), fill=MINT, anchor="lm")
    sz = 46
    while max(d.textlength(t, font=font(sz)) for t in foot) > 1000: sz -= 1
    for k, t in enumerate(foot):
        d.text((120, 1000 + 64 * k), t, font=font(sz), fill="white")
    cx, cy, cw_, chh = 1240, 120, 1200, 330
    for n, (t, sub) in enumerate(items):
        y = cy + n * (chh + 40) + (0 if n < 4 else 0)
        ov = Image.new("RGBA", (TW, TH), (0, 0, 0, 0))
        ImageDraw.Draw(ov).rounded_rectangle((cx, y, cx + cw_, y + chh), 40, fill=(255, 255, 255, 14), outline=(94, 234, 212, 70), width=2)
        im.alpha_composite(ov)
        d = ImageDraw.Draw(im)
        d.ellipse((cx + 50, y + 100, cx + 130, y + 180), fill=MINT)
        d.line((cx + 69, y + 142, cx + 86, y + 160, cx + 112, y + 122), fill=INK, width=10, joint="curve")
        d.text((cx + 175, y + 130), t, font=font(60), fill="white", anchor="ls")
        f = font(38)
        for i2, ln in enumerate(wrap(d, sub, f, cw_ - 175 - 50)[:2]):
            d.text((cx + 175, y + 190 + i2 * 46), ln, font=f, fill=(168, 196, 202), anchor="ls")
    im.convert("RGB").save(out, optimize=True); print(out)
