#!/usr/bin/env python3
"""把带 ANSI 的终端输出渲染成 macOS 风格窗口截图（文档演示用）。

用法: python3 tools/render-term.py tools/demo-out/*.txt --out docs/images/
依赖: Pillow
"""
import re
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

FONT_PATH = "/System/Library/Fonts/Menlo.ttc"
# Menlo 没有中文字形：CJK 段落回退到 PingFang（否则渲染成方块）
FONT_CJK_PATHS = [
    "/System/Library/Fonts/PingFang.ttc",
    "/System/Library/Fonts/Hiragino Sans GB.ttc",
    "/System/Library/Fonts/Supplemental/Songti.ttc",
]
FONT_SIZE = 13
LINE_H = 19
PAD_X = 18
PAD_TOP = 14
TITLEBAR_H = 38
MAX_COLS = 118

# SGR 30-37 / 90-97 → RGB（GitHub dark 系）
BASIC = {
    30: (110, 118, 129), 31: (248, 81, 73), 32: (63, 185, 80), 33: (210, 153, 34),
    34: (88, 166, 255), 35: (188, 140, 255), 36: (63, 185, 80), 37: (201, 209, 217),
    90: (110, 118, 129), 91: (248, 81, 73), 92: (63, 185, 80), 93: (210, 153, 34),
    94: (88, 166, 255), 95: (188, 140, 255), 96: (63, 185, 80), 97: (238, 242, 247),
}
DEFAULT_FG = (201, 209, 217)

# 明文行的标记上色（vm_check 的 [ OK ] 等不带 ANSI）
MARKERS = [
    ("[ OK ]", (63, 185, 80)),
    ("[OK]", (63, 185, 80)),
    ("[WARN]", (210, 153, 34)),
    ("[FAIL]", (248, 81, 73)),
    ("[SKIP]", (110, 118, 129)),
    ("[INFO]", (88, 166, 255)),
    ("[ERROR]", (248, 81, 73)),
]


def is_cjk(ch: str) -> bool:
    o = ord(ch)
    return (
        0x4E00 <= o <= 0x9FFF      # 汉字
        or 0x3000 <= o <= 0x303F   # 。、「」
        or 0xFF00 <= o <= 0xFFEF   # 全角（）：％
        or 0x2010 <= o <= 0x2027   # – — ‘ ’ “ ” …
        or 0x2190 <= o <= 0x21FF    # ←↑→↓
        or 0x2500 <= o <= 0x257F    # 制表符 │─┌┐
        or o in (0x2713, 0x2714, 0x26A0, 0x2717)  # ✓ ✗ ⚠
    )


def split_cjk(text: str):
    """把文本切成 [(片段, is_cjk)]，供分字体渲染。"""
    if not text:
        return []
    out = []
    cur = text[0]
    cur_cjk = is_cjk(text[0])
    for ch in text[1:]:
        c = is_cjk(ch)
        if c == cur_cjk:
            cur += ch
        else:
            out.append((cur, cur_cjk))
            cur = ch
            cur_cjk = c
    out.append((cur, cur_cjk))
    return out


def inject_markers(line: str) -> str:
    """给没有 ANSI 的明文行按标记注入颜色（只处理整行无 ESC 的）。"""
    if "\x1b" in line:
        return line
    for mark, (r, g, b) in MARKERS:
        if mark in line:
            esc = f"\x1b[38;2;{r};{g};{b}m"
            line = line.replace(mark, f"{esc}{mark}\x1b[0m")
    if line.startswith("==>"):
        line = f"\x1b[1;33m{line}\x1b[0m"
    return line


def parse_sgr(params: str, cur: dict) -> dict:
    if params == "" or params == "0":
        return {"fg": DEFAULT_FG, "bold": False}
    parts = [p for p in params.split(";") if p != ""]
    i = 0
    while i < len(parts):
        p = parts[i]
        if p == "0":
            cur = {"fg": DEFAULT_FG, "bold": False}
        elif p == "1":
            cur["bold"] = True
        elif p == "22":
            cur["bold"] = False
        elif p == "38" and i + 1 < len(parts) and parts[i + 1] == "2":
            cur["fg"] = (int(parts[i + 2]), int(parts[i + 3]), int(parts[i + 4]))
            i += 4
        elif p.isdigit() and 30 <= int(p) <= 37:
            cur["fg"] = BASIC[int(p)]
        elif p.isdigit() and 90 <= int(p) <= 97:
            cur["fg"] = BASIC[int(p)]
        i += 1
    return cur


def tokenize(line: str):
    """→ [(text, fg, bold)]"""
    runs = []
    style = {"fg": DEFAULT_FG, "bold": False}
    buf = ""
    i = 0
    while i < len(line):
        if line[i] == "\x1b" and i + 1 < len(line) and line[i + 1] == "[":
            j = line.find("m", i)
            if j == -1:
                break
            if buf:
                runs.append((buf, style["fg"], style["bold"]))
                buf = ""
            style = parse_sgr(line[i + 2 : j], style)
            i = j + 1
        else:
            buf += line[i]
            i += 1
    if buf:
        runs.append((buf, style["fg"], style["bold"]))
    return runs


def render(src: Path, dst: Path, title: str) -> None:
    raw = src.read_text(encoding="utf-8", errors="replace")
    raw = raw.replace("\r\n", "\n").replace("\r", "\n")
    lines = [inject_markers(l) for l in raw.split("\n")]
    while lines and lines[-1] == "":
        lines.pop()

    font = ImageFont.truetype(FONT_PATH, FONT_SIZE)
    try:
        bold_font = ImageFont.truetype(FONT_PATH, FONT_SIZE, index=1)
    except Exception:
        bold_font = font
    cjk_font = None
    for cp in FONT_CJK_PATHS:
        if Path(cp).exists():
            try:
                cjk_font = ImageFont.truetype(cp, FONT_SIZE)
                break
            except Exception:
                continue

    # 逐行分段并量宽
    parsed = []
    max_w = 0
    for ln in lines:
        if len(ln.replace("\x1b", "")) > MAX_COLS:
            # 截断明文部分（保留 ANSI 结构的近似：直接截断整行）
            plain = re.sub(r"\x1b\[[0-9;]*m", "", ln)
            ln = plain[: MAX_COLS - 1] + "…"
        runs = tokenize(ln)
        w = 0
        for text, fg, bold in runs:
            for seg, cjk in split_cjk(text):
                if cjk and cjk_font is not None:
                    w += int(cjk_font.getlength(seg))
                else:
                    f = bold_font if bold else font
                    w += int(f.getlength(seg))
        parsed.append((runs, w))
        max_w = max(max_w, w)

    width = max(max_w + PAD_X * 2, 480)
    height = TITLEBAR_H + PAD_TOP * 2 + LINE_H * len(parsed) + 8

    img = Image.new("RGB", (width, height), (13, 17, 23))
    d = ImageDraw.Draw(img)

    # 标题栏
    d.rectangle([0, 0, width, TITLEBAR_H], fill=(28, 33, 40))
    d.line([0, TITLEBAR_H, width, TITLEBAR_H], fill=(48, 54, 61), width=1)
    for k, color in enumerate([(248, 81, 73), (210, 153, 34), (63, 185, 80)]):
        cx = 18 + k * 22
        d.ellipse([cx - 6, TITLEBAR_H // 2 - 6, cx + 6, TITLEBAR_H // 2 + 6], fill=color)
    d.text((96, TITLEBAR_H // 2), title, font=font, fill=(110, 118, 129), anchor="lm")

    # 正文
    y = TITLEBAR_H + PAD_TOP
    for runs, _ in parsed:
        x = PAD_X
        for text, fg, bold in runs:
            for seg, cjk in split_cjk(text):
                if cjk and cjk_font is not None:
                    f = cjk_font
                else:
                    f = bold_font if bold else font
                d.text((x, y), seg, font=f, fill=fg, anchor="lt")
                x += int(f.getlength(seg))
        y += LINE_H

    dst.parent.mkdir(parents=True, exist_ok=True)
    img.save(dst)
    print(f"  {dst.name}  {width}x{height}  ({len(parsed)} lines)")


def main() -> int:
    args = sys.argv[1:]
    out_dir = Path("docs/images")
    files = []
    i = 0
    while i < len(args):
        if args[i] == "--out":
            out_dir = Path(args[i + 1])
            i += 2
        else:
            files.append(Path(args[i]))
            i += 1
    if not files:
        print("usage: render-term.py FILE... [--out DIR]", file=sys.stderr)
        return 2
    for f in files:
        title = " ".join(f.stem.split("-"))
        # 文件名形如 04-health.txt → 标题用第一行的命令提示更好
        first = f.read_text(encoding="utf-8", errors="replace").split("\n", 1)[0]
        m = re.search(r"\$ (vmtoolbox .+)", re.sub(r"\x1b\[[0-9;]*m", "", first))
        if m:
            title = m.group(1).strip()
        render(f, out_dir / (f.stem + ".png"), title)
    return 0


if __name__ == "__main__":
    sys.exit(main())
