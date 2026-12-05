#!/usr/bin/env python3
"""App Store screenshots for iPhone (6.9-inch, 1320 x 2868).

    python3 -m venv /tmp/venv && /tmp/venv/bin/pip install pillow
    /tmp/venv/bin/python scripts/appstore-screenshots.py [capture|compose|all] [ja|en] ...

capture  runs the Debug build (build/dd, see DESIGN.md) in the iPhone 17 Pro Max
         simulator with the DEBUG launch arguments and saves the raw screens to
         build/screenshots/raw/<lang>-<n>.png
compose  puts them on the blue background with a headline and a subtitle and
         writes appstore/screenshots/iphone/<lang>-<n>.png (no alpha).
"""
import os
import shutil
import subprocess
import sys
import time

from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SIM = "iPhone 17 Pro Max"
BUNDLE = "jp.vulture.aegypius"
APP = f"{ROOT}/build/dd/Build/Products/Debug-iphonesimulator/Aegypius.app"
RAW = f"{ROOT}/build/screenshots/raw"
OUT = f"{ROOT}/appstore/screenshots/iphone"
W, H = 1320, 2868

# ---------------------------------------------------------------- sample code

TEXT = {
    "ja": dict(
        wing="翼開長 (m)",
        birds=["クロハゲワシ", "ヒゲワシ", "シロエリハゲワシ", "エジプトハゲワシ"],
        q1="お名前は？ ", q2="好きな鳥は？ ", fmt="%sさんの好きな鳥は%sですね。\\n",
        stdin="ゴーファー|ハゲワシ|EOF",
        page_h="Go から、こんにちは",
        page_p="このページは iPhone の上で動く Go のサーバーが返しています。",
        place="坡州",
    ),
    "en": dict(
        wing="wingspan (m)",
        birds=["Cinereous vulture", "Bearded vulture", "Griffon vulture", "Egyptian vulture"],
        q1="What's your name? ", q2="Favorite bird? ", fmt="Nice, %s likes the %s.\\n",
        stdin="Gopher|vulture|EOF",
        page_h="Hello from Go on iPhone",
        page_p="This page is served by a Go program running on this iPhone.",
        place="Paju",
    ),
}


def sources(lang):
    t = TEXT[lang]
    b = t["birds"]
    files = {}
    files["birds.go"] = f'''package main

import (
\t"fmt"
\t"strings"
)

type Bird struct {{
\tName     string
\tWingspan float64 // {t["wing"]}
}}

func main() {{
\tbirds := []Bird{{
\t\t{{"{b[0]}", 2.9}},
\t\t{{"{b[1]}", 2.8}},
\t\t{{"{b[2]}", 2.6}},
\t\t{{"{b[3]}", 1.7}},
\t}}
\tfor _, b := range birds {{
\t\tbar := strings.Repeat("█", int(b.Wingspan*5))
\t\tfmt.Printf("%.1fm %s %s\\n", b.Wingspan, bar, b.Name)
\t}}
}}
'''
    files["loop.go"] = '''package main

import "fmt"

func main() {
\tfmt.
\tfor i := range 3 {
\t\tfmt.Println(i)
\t}
}
'''
    files["server.go"] = f'''package main

import (
\t"fmt"
\t"net/http"
)

func main() {{
\thttp.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {{
\t\tfmt.Fprint(w, `<!doctype html>
<meta name="viewport" content="width=device-width">
<body style="font-family: -apple-system; margin: 2rem">
<h1>{t["page_h"]}</h1>
<p>{t["page_p"]}</p>`)
\t}})
\tfmt.Println("listening on :8080")
\thttp.ListenAndServe(":8080", nil)
}}
'''
    files["average.go"] = '''package main

import "testing"

func Average(xs []float64) float64 {
\tsum := 0.0
\tfor _, x := range xs {
\t\tsum += x
\t}
\treturn sum / float64(len(xs))
}

func TestAverage(t *testing.T) {
\tgot := Average([]float64{2.9, 2.8, 2.6})
\tif got < 2.76 || got > 2.77 {
\t\tt.Errorf("Average = %.3f", got)
\t}
}

func TestEmpty(t *testing.T) {
\tif got := Average(nil); got != 0 {
\t\tt.Errorf("Average(nil) = %v, want 0", got)
\t}
}
'''
    files["quiz.go"] = f'''package main

import (
\t"bufio"
\t"fmt"
\t"os"
)

func main() {{
\tin := bufio.NewScanner(os.Stdin)
\tfmt.Print("{t["q1"]}")
\tin.Scan()
\tname := in.Text()
\tfmt.Print("{t["q2"]}")
\tin.Scan()
\tfmt.Printf("{t["fmt"]}", name, in.Text())
}}
'''
    files["birdlog/go.mod"] = "module birdlog\n\ngo 1.22\n\nrequire github.com/google/uuid v1.6.0\n"
    files["birdlog/sighting/sighting.go"] = '''package sighting

type Sighting struct{ Bird, Place string }

func New(bird, place string) Sighting { return Sighting{bird, place} }

func (s Sighting) String() string { return s.Bird + " @ " + s.Place }
'''
    files["birdlog/main.go"] = f'''package main

import (
\t"fmt"

\t"birdlog/sighting"

\t"github.com/google/uuid"
)

func main() {{
\ts := sighting.New("{b[0]}", "{t["place"]}")
\tfmt.Println(uuid.NewString()[:8], s)
}}
'''
    return files


# --------------------------------------------------------------------- capture

# n: (file to open, launch arguments, seconds to wait, dark mode)
SCENES = {
    1: ("birds.go", ["-autorun"], 5, False),
    2: ("loop.go", ["-type", "Pr"], 5, False),
    3: ("server.go", ["-autorun", "-openbrowser"], 9, False),
    4: ("average.go", ["-autotest"], 6, False),
    5: ("birdlog/main.go", ["-autofetch", "-autorun"], 14, False),
    6: ("quiz.go", ["-autorun", "-stdin", None], 9, True),
}


def sh(*args, check=True, **kw):
    return subprocess.run(args, check=check, capture_output=True, text=True, **kw)


def udid():
    out = sh("xcrun", "simctl", "list", "devices", "available").stdout
    for line in out.splitlines():
        if line.strip().startswith(SIM + " ("):
            return line.split("(")[1].split(")")[0]
    sys.exit(f"{SIM} not found")


def capture(lang):
    u = udid()
    sh("xcrun", "simctl", "boot", u, check=False)
    sh("xcrun", "simctl", "bootstatus", u)
    sh("xcrun", "simctl", "install", u, APP)
    sh("xcrun", "simctl", "status_bar", u, "override", "--time", "9:41", "--batteryState", "charged",
       "--batteryLevel", "100", "--cellularMode", "active", "--cellularBars", "4", "--wifiBars", "3")
    os.makedirs(RAW, exist_ok=True)
    for n, (opened, args, wait, dark) in SCENES.items():
        # A clean Documents (the downloaded modules stay) and clean settings.
        sh("xcrun", "simctl", "terminate", u, BUNDLE, check=False)
        sh("xcrun", "simctl", "launch", u, BUNDLE)
        sh("xcrun", "simctl", "terminate", u, BUNDLE, check=False)
        docs = sh("xcrun", "simctl", "get_app_container", u, BUNDLE, "data").stdout.strip() + "/Documents"
        for name in os.listdir(docs):
            if name != "Modules":
                p = f"{docs}/{name}"
                shutil.rmtree(p) if os.path.isdir(p) else os.remove(p)
        for rel, text in sources(lang).items():
            os.makedirs(os.path.dirname(f"{docs}/{rel}"), exist_ok=True)
            with open(f"{docs}/{rel}", "w") as f:
                f.write(text)
        sh("xcrun", "simctl", "spawn", u, "defaults", "delete", BUNDLE, check=False)
        sh("xcrun", "simctl", "ui", u, "appearance", "dark" if dark else "light")
        args = [TEXT[lang]["stdin"] if a is None else a for a in args]
        locale = "ja_JP" if lang == "ja" else "en_US"
        for attempt in range(4):
            sh("xcrun", "simctl", "launch", u, BUNDLE, *(["-open", opened] if opened else []), *args,
               "-AppleLanguages", f"({lang})", "-AppleLocale", locale)
            time.sleep(wait)
            sh("xcrun", "simctl", "io", u, "screenshot", f"{RAW}/{lang}-{n}.png")
            sh("xcrun", "simctl", "terminate", u, BUNDLE, check=False)
            # The simulator sometimes draws the Dynamic Island into the shot.
            if dark or sum(Image.open(f"{RAW}/{lang}-{n}.png").convert("RGB").getpixel((W // 2, 100))) > 600:
                break
        print("captured", lang, n)
    sh("xcrun", "simctl", "ui", u, "appearance", "light")


# --------------------------------------------------------------------- compose

HEAD = {
    "ja": [
        ("iPhone で Go を書いて、すぐ実行", "プログラムは iPhone 上でローカルに動きます。"),
        ("入力候補とエラーをその場で", "標準ライブラリの補完と、Go のための記号キー。"),
        ("net/http のサーバーも動く", "待ち受け中のページは、\nアプリ内のブラウザで確認できます。"),
        ("go test もそのまま", "失敗した行がひと目でわかります。"),
        ("プロジェクトと外部パッケージ", "go.mod で複数ファイルを管理。パッケージは必要なときに取得。"),
        ("標準入力を使う\n対話型のプログラムも", "ダークモードにも対応しています。"),
    ],
    "en": [
        ("Write Go. Run it on your iPhone.", "Programs run locally, even offline."),
        ("Suggestions and errors as you type", "Standard library completion and a row of Go symbol keys."),
        ("Even net/http servers", "Open the page your program serves, right in the app."),
        ("go test, built in", "See exactly which line failed."),
        ("Projects and modules", "Multi-file projects with go.mod. Fetch packages when you need them."),
        ("Interactive programs", "Read from standard input. Dark mode too."),
    ],
}


def font(lang, size, bold):
    if lang == "ja":
        return ImageFont.truetype(f"/System/Library/Fonts/ヒラギノ角ゴシック W{'8' if bold else '5'}.ttc", size)
    f = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", size)
    f.set_variation_by_name("Bold" if bold else "Medium")
    return f


NO_LINE_START = "、。，．・：；！？）」』】〉》ー"


def wrap(draw, text, f, width):
    """Lines no wider than width, as even as possible: broken at spaces for
    English, anywhere but before 、。 and the like for Japanese."""
    ascii_text = text.isascii()
    tokens = text.split(" ") if ascii_text else list(text)
    sep = " " if ascii_text else ""

    def greedy(limit):
        lines, cur = [], ""
        for tok in tokens:
            trial = cur + (sep if cur else "") + tok
            if cur and draw.textlength(trial, font=f) > limit and not (not ascii_text and tok in NO_LINE_START):
                lines.append(cur)
                cur = tok
            else:
                cur = trial
        return lines + [cur]

    lines = greedy(width)
    n = len(lines)
    # narrow the limit while the number of lines stays the same
    for limit in range(int(width), int(width * 0.4), -10):
        trial = greedy(limit)
        if len(trial) != n:
            break
        lines = trial
    return lines


def background():
    top, bottom = (42, 150, 187), (14, 56, 88)
    img = Image.new("RGB", (W, H))
    d = ImageDraw.Draw(img)
    for y in range(H):
        t = min(1, y / (H * 0.8))
        d.line([(0, y), (W, y)], fill=tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)))
    return img


def compose(lang):
    os.makedirs(OUT, exist_ok=True)
    for n, (title, sub) in enumerate(HEAD[lang], 1):
        img = background()
        d = ImageDraw.Draw(img)
        margin = 70
        ft, fs = font(lang, 92, True), font(lang, 52, False)
        # "\n" in a text is a forced break; the rest is wrapped to fit
        tl = [l for part in title.split("\n") for l in wrap(d, part, ft, W - 2 * margin)]
        sl = [l for part in sub.split("\n") for l in wrap(d, part, fs, W - 2 * margin)]
        y = 130
        for line in tl:
            d.text((W / 2, y), line, font=ft, fill="white", anchor="mt")
            y += 118
        y += 20
        for line in sl:
            d.text((W / 2, y), line, font=fs, fill=(205, 232, 242), anchor="mt")
            y += 76
        shot = Image.open(f"{RAW}/{lang}-{n}.png").convert("RGB")
        scale = 0.76
        sw, sh_ = round(shot.width * scale), round(shot.height * scale)
        shot = shot.resize((sw, sh_), Image.LANCZOS)
        bez = 20
        x, y = (W - sw) // 2, 600
        radius = round(165 * scale)
        # bezel, then the screen with rounded corners; both run off the bottom
        d.rounded_rectangle([x - bez, y - bez, x + sw + bez, y + sh_ + bez], radius + bez, fill=(18, 18, 20))
        mask = Image.new("L", shot.size, 0)
        ImageDraw.Draw(mask).rounded_rectangle([0, 0, sw - 1, sh_ - 1], radius, fill=255)
        img.paste(shot, (x, y), mask)
        img.save(f"{OUT}/{lang}-{n}.png")
        print("wrote", f"{OUT}/{lang}-{n}.png", img.size)


if __name__ == "__main__":
    args = sys.argv[1:]
    steps = [a for a in args if a in ("capture", "compose", "all")] or ["all"]
    langs = [a for a in args if a in ("ja", "en")] or ["ja", "en"]
    for lang in langs:
        if "capture" in steps or "all" in steps:
            capture(lang)
        if "compose" in steps or "all" in steps:
            compose(lang)
