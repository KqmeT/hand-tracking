"""HandLink — iPhone のハンドトラッキングを SteamVR / Unreal Engine へつなぐデスクトップアプリ（Windows / Mac）。

起動:  python hand_link.py
配布版は GitHub Actions の「HandLink desktop app」で Windows 用 .exe と Mac 用 .app を作っています。
"""
import json
import os
import sys
import time
import tkinter as tk
from tkinter import ttk

from handlink_core import DEFAULTS, HandLink, local_ips

APP_NAME = "HandLink"
VERSION = "0.1.0"

BONES = [(0, 1), (1, 2), (2, 3), (3, 4), (0, 5), (5, 6), (6, 7), (7, 8), (5, 9), (9, 10), (10, 11),
         (11, 12), (9, 13), (13, 14), (14, 15), (15, 16), (13, 17), (0, 17), (17, 18), (18, 19), (19, 20)]
COLORS = {"left": "#4aa3ff", "right": "#ff8a3d"}
FINGERS = ["親指", "人差し指", "中指", "薬指", "小指"]


def config_path():
    if sys.platform == "win32":
        base = os.environ.get("APPDATA") or os.path.expanduser("~")
    elif sys.platform == "darwin":
        base = os.path.expanduser("~/Library/Application Support")
    else:
        base = os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config")
    return os.path.join(base, APP_NAME, "settings.json")


def load_config():
    try:
        with open(config_path(), encoding="utf-8") as f:
            data = json.load(f)
        return {k: data[k] for k in DEFAULTS if k in data}
    except (OSError, ValueError):
        return {}


def save_config(cfg):
    path = config_path()
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            json.dump({k: cfg[k] for k in DEFAULTS}, f, ensure_ascii=False, indent=2)
    except OSError:
        pass


class App:
    def __init__(self, root):
        self.root = root
        root.title(f"{APP_NAME} {VERSION} — iPhone ハンドトラッキング → SteamVR")
        root.minsize(980, 680)
        self.logs = []
        self.link = HandLink(load_config(), log=self.add_log)
        self.vars = {}
        self._build()
        self.link.start()
        root.protocol("WM_DELETE_WINDOW", self.quit)
        self.tick()

    # ---------------------------------------------------------- 画面
    def _var(self, key, kind):
        v = kind(value=self.link.cfg[key])
        self.vars[key] = v
        v.trace_add("write", lambda *_: self._changed(key))
        return v

    def _changed(self, key):
        v = self.vars[key]
        try:
            val = v.get()
        except (tk.TclError, ValueError):
            return
        if key.endswith("_port"):
            if not (1 <= int(val) <= 65535):
                return
            val = int(val)
        self.link.update_config(**{key: val})
        save_config(self.link.cfg)

    def _build(self):
        pad = {"padx": 8, "pady": 4}
        main = ttk.Frame(self.root, padding=10)
        main.pack(fill="both", expand=True)
        main.columnconfigure(0, weight=1)
        main.columnconfigure(1, weight=1)
        main.rowconfigure(1, weight=1)

        # --- 左: 接続と手の表示
        left = ttk.Frame(main)
        left.grid(row=0, column=0, rowspan=2, sticky="nsew", padx=(0, 8))
        left.rowconfigure(2, weight=1)
        left.columnconfigure(0, weight=1)

        conn = ttk.LabelFrame(left, text="iPhone との接続", padding=8)
        conn.grid(row=0, column=0, sticky="ew")
        conn.columnconfigure(1, weight=1)
        ttk.Checkbutton(conn, text="USBケーブル（おすすめ）", variable=self._var("usb_enabled", tk.BooleanVar)).grid(row=0, column=0, sticky="w")
        self.usb_label = ttk.Label(conn, text="", wraplength=380, foreground="#444")
        self.usb_label.grid(row=1, column=0, columnspan=2, sticky="w", padx=(22, 0))
        wifi = ttk.Frame(conn)
        wifi.grid(row=2, column=0, columnspan=2, sticky="w", pady=(6, 0))
        ttk.Checkbutton(wifi, text="Wi-Fi", variable=self._var("wifi_enabled", tk.BooleanVar)).pack(side="left")
        ttk.Label(wifi, text="  受信ポート").pack(side="left")
        ttk.Entry(wifi, width=6, textvariable=self._var("wifi_port", tk.IntVar)).pack(side="left", padx=4)
        self.wifi_label = ttk.Label(conn, text="", wraplength=380, foreground="#444")
        self.wifi_label.grid(row=3, column=0, columnspan=2, sticky="w", padx=(22, 0))
        ips = ", ".join(local_ips()) or "（取得できません）"
        ttk.Label(conn, text=f"iPhone に入れる IP: {ips}", foreground="#444", wraplength=380).grid(row=4, column=0, columnspan=2, sticky="w", padx=(22, 0))
        self.recv_label = ttk.Label(conn, text="", font=("", 11, "bold"))
        self.recv_label.grid(row=5, column=0, columnspan=2, sticky="w", pady=(6, 0))

        hint = ttk.Label(left, foreground="#666", wraplength=330, justify="left",
                         text="iPhone アプリの「PC連携」で送信先を「OSC（UE など）」にすると、"
                              "このアプリが SteamVR 用の動きを作ります（位置の調整やピンチでトリガーが使えます）。")
        hint.grid(row=1, column=0, sticky="w", pady=6)

        view = ttk.LabelFrame(left, text="手の様子（青 = 左手、オレンジ = 右手）", padding=6)
        view.grid(row=2, column=0, sticky="nsew")
        view.rowconfigure(0, weight=1)
        view.columnconfigure(0, weight=1)
        self.canvas = tk.Canvas(view, width=420, height=300, bg="#1b1d22", highlightthickness=0)
        self.canvas.grid(row=0, column=0, sticky="nsew")
        bars = ttk.Frame(view)
        bars.grid(row=1, column=0, sticky="ew", pady=(6, 0))
        self.curl_bars = {}
        for c, side in enumerate(("left", "right")):
            col = ttk.Frame(bars)
            col.grid(row=0, column=c, sticky="ew", padx=4)
            bars.columnconfigure(c, weight=1)
            ttk.Label(col, text="左手の指（曲がり）" if side == "left" else "右手の指（曲がり）").pack(anchor="w")
            self.curl_bars[side] = []
            for name in FINGERS + ["ピンチ"]:
                row = ttk.Frame(col)
                row.pack(fill="x")
                ttk.Label(row, text=name, width=7).pack(side="left")
                pb = ttk.Progressbar(row, maximum=1.0, length=120)
                pb.pack(side="left", fill="x", expand=True)
                self.curl_bars[side].append(pb)

        # --- 右: 送り先と調整
        right = ttk.Frame(main)
        right.grid(row=0, column=1, sticky="nsew")
        right.columnconfigure(0, weight=1)

        vr = ttk.LabelFrame(right, text="SteamVR（Virtual Motion Tracker）", padding=8)
        vr.grid(row=0, column=0, sticky="ew")
        vr.columnconfigure(1, weight=1)
        ttk.Checkbutton(vr, text="SteamVR へ送る", variable=self._var("vmt_enabled", tk.BooleanVar)).grid(row=0, column=0, columnspan=2, sticky="w")
        dest = ttk.Frame(vr)
        dest.grid(row=1, column=0, columnspan=3, sticky="w", pady=2)
        ttk.Label(dest, text="送り先").pack(side="left")
        ttk.Entry(dest, width=16, textvariable=self._var("vmt_host", tk.StringVar)).pack(side="left", padx=4)
        ttk.Label(dest, text=":").pack(side="left")
        ttk.Entry(dest, width=6, textvariable=self._var("vmt_port", tk.IntVar)).pack(side="left", padx=4)
        self.vmt_label = ttk.Label(vr, text="", wraplength=480)
        self.vmt_label.grid(row=2, column=0, columnspan=3, sticky="w")

        sliders = [
            ("distance", "前への距離", 0.15, 0.9, "m"),
            ("width", "左右の動く幅", 0.2, 1.5, "m"),
            ("height", "上下の動く幅", 0.2, 1.2, "m"),
            ("offset_y", "高さのずらし", -0.6, 0.4, "m"),
            ("smoothing", "なめらかさ", 0.0, 0.9, ""),
        ]
        self.slider_labels = {}
        for r, (key, label, lo, hi, unit) in enumerate(sliders, start=3):
            ttk.Label(vr, text=label).grid(row=r, column=0, sticky="w")
            ttk.Scale(vr, from_=lo, to=hi, variable=self._var(key, tk.DoubleVar)).grid(row=r, column=1, sticky="ew", padx=6)
            lab = ttk.Label(vr, width=7)
            lab.grid(row=r, column=2, sticky="e")
            self.slider_labels[key] = (lab, unit)
        r = 3 + len(sliders)
        depth = ttk.Frame(vr)
        depth.grid(row=r, column=0, columnspan=3, sticky="w", pady=(4, 0))
        ttk.Checkbutton(depth, text="手の大きさから奥行きを推定", variable=self._var("depth_enabled", tk.BooleanVar)).pack(side="left")
        ttk.Button(depth, text="今の手を基準にする", command=self.calibrate).pack(side="left", padx=6)
        ttk.Checkbutton(vr, text="親指と人差し指をつまむとトリガー", variable=self._var("pinch_trigger", tk.BooleanVar)).grid(row=r + 1, column=0, columnspan=3, sticky="w")
        ttk.Checkbutton(vr, text="左右を入れ替える", variable=self._var("swap_hands", tk.BooleanVar)).grid(row=r + 2, column=0, columnspan=3, sticky="w")
        ttk.Button(vr, text="調整を初期値に戻す", command=self.reset_tuning).grid(row=r + 3, column=0, columnspan=3, sticky="w", pady=(4, 0))

        ue = ttk.LabelFrame(right, text="Unreal Engine など（OSC）", padding=8)
        ue.grid(row=1, column=0, sticky="ew", pady=(8, 0))
        ttk.Checkbutton(ue, text="OSC で転送する", variable=self._var("osc_enabled", tk.BooleanVar)).pack(side="left")
        ttk.Entry(ue, width=16, textvariable=self._var("osc_host", tk.StringVar)).pack(side="left", padx=4)
        ttk.Label(ue, text=":").pack(side="left")
        ttk.Entry(ue, width=6, textvariable=self._var("osc_port", tk.IntVar)).pack(side="left", padx=4)

        logf = ttk.LabelFrame(main, text="ログ", padding=4)
        logf.grid(row=1, column=1, sticky="nsew", pady=(8, 0))
        logf.rowconfigure(0, weight=1)
        logf.columnconfigure(0, weight=1)
        self.log_text = tk.Text(logf, height=6, state="disabled", wrap="word", font=("", 10))
        self.log_text.grid(row=0, column=0, sticky="nsew")

    # ---------------------------------------------------------- 動作
    def add_log(self, msg):
        self.logs.append(time.strftime("%H:%M:%S ") + msg)

    def calibrate(self):
        if self.link.calibrate_depth():
            self.vars["depth_enabled"].set(True)
            save_config(self.link.cfg)
            self.add_log("今の手の大きさを奥行きの基準にしました")
        else:
            self.add_log("手が見えていないので基準を取れませんでした")

    def reset_tuning(self):
        for key in ("distance", "width", "height", "offset_y", "smoothing"):
            self.vars[key].set(DEFAULTS[key])

    def quit(self):
        self.link.stop()
        save_config(self.link.cfg)
        self.root.destroy()

    def tick(self):
        s = self.link.snapshot()
        self.usb_label.config(text=s["usb"])
        self.wifi_label.config(text=s["wifi"])
        if s["receiving"]:
            mode = {"osc": "OSC 形式", "vmt": "VMT 形式（調整は効きません）"}.get(s["phone_mode"], "")
            self.recv_label.config(text=f"● 受信中（{s['source']}・{s['rate']:.0f} 回/秒・{mode}）", foreground="#1a9a4a")
        else:
            self.recv_label.config(text="○ iPhone からのデータを待っています", foreground="#999")
        cfg = self.link.cfg
        if not cfg["vmt_enabled"]:
            vmt = "SteamVR へは送っていません"
        elif cfg["vmt_host"] not in ("127.0.0.1", "localhost"):
            vmt = f"{cfg['vmt_host']} の VMT へ送っています（別のPCの SteamVR）"
        elif s["vmt_alive"]:
            vmt = f"VMT（{s['vmt_version']}）が動いています。左手 = index 1、右手 = index 2"
        elif sys.platform == "darwin":
            vmt = "Mac では SteamVR が動きません。Windows PC の IP を送り先に入れてください"
        else:
            vmt = "VMT の応答がありません。SteamVR と VMT を起動してください（VMT Manager を開いている間は確認できません）"
        self.vmt_label.config(text=vmt)
        for key, (lab, unit) in self.slider_labels.items():
            lab.config(text=f"{cfg[key]:.2f}{unit}")
        self.draw(s["hands"])
        if self.logs:
            self.log_text.config(state="normal")
            for line in self.logs:
                self.log_text.insert("end", line + "\n")
            self.logs.clear()
            self.log_text.delete("1.0", "end-200l")
            self.log_text.see("end")
            self.log_text.config(state="disabled")
        self.root.after(33, self.tick)

    def draw(self, hands):
        c = self.canvas
        c.delete("all")
        w, h = c.winfo_width(), c.winfo_height()
        if w < 10:
            return
        any_hand = False
        for side, hand in hands.items():
            pts = hand["points"]
            if not pts:
                continue
            any_hand = True
            xy = [None if p is None else (p[0] * w, p[1] * h) for p in pts]
            for a, b in BONES:
                if xy[a] and xy[b]:
                    c.create_line(*xy[a], *xy[b], fill=COLORS[side], width=3)
            for p in xy:
                if p:
                    c.create_oval(p[0] - 4, p[1] - 4, p[0] + 4, p[1] + 4, fill="white", outline="")
            if xy[0]:
                c.create_text(xy[0][0], xy[0][1] + 16, text="左手" if side == "left" else "右手", fill=COLORS[side])
        if not any_hand:
            c.create_text(w / 2, h / 2, text="手が見えていません", fill="#777", font=("", 14))
        for side, bars in self.curl_bars.items():
            vals = hands[side]["curls"] + [hands[side]["pinch"]]
            for pb, v in zip(bars, vals):
                pb["value"] = v


def main():
    if "--headless" in sys.argv:
        # 画面なしで動かす（動作確認用）
        link = HandLink(load_config())
        link.start()
        try:
            while True:
                time.sleep(5)
                s = link.snapshot()
                print(f"USB: {s['usb']} / Wi-Fi: {s['wifi']} / {s['rate']:.0f} 回/秒", flush=True)
        except KeyboardInterrupt:
            return
    root = tk.Tk()
    try:
        ttk.Style().theme_use("vista" if sys.platform == "win32" else ("aqua" if sys.platform == "darwin" else "clam"))
    except tk.TclError:
        pass
    App(root)
    root.mainloop()


if __name__ == "__main__":
    main()
