"""iPhoneアプリから届く手のデータを表示する確認用ツール（Windows / Mac / Linux）。

使い方:  python osc_monitor.py [ポート]   （既定 9000）
iPhoneアプリの「PC連携」で送信先を「OSC（UE など）」、IPをこのPCのアドレスにして送信してください。
標準ライブラリだけで動きます。
"""
import socket
import struct
import sys


def read_str(b, i):
    end = b.index(b"\0", i)
    s = b[i:end].decode("utf-8", "replace")
    return s, (end + 4) & ~3


def parse(b):
    if b.startswith(b"#bundle"):
        i, out = 16, []
        while i < len(b):
            (n,) = struct.unpack(">i", b[i:i + 4])
            out += parse(b[i + 4:i + 4 + n])
            i += 4 + n
        return out
    addr, i = read_str(b, 0)
    tags, i = read_str(b, i)
    args = []
    for t in tags[1:]:
        if t == "i":
            args.append(struct.unpack(">i", b[i:i + 4])[0]); i += 4
        elif t == "f":
            args.append(struct.unpack(">f", b[i:i + 4])[0]); i += 4
        elif t == "s":
            s, i = read_str(b, i); args.append(s)
    return [(addr, args)]


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9000
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("0.0.0.0", port))
    print(f"ポート {port} で待機中… （Ctrl+C で終了）")
    while True:
        data, src = sock.recvfrom(65535)
        for addr, args in parse(data):
            if addr.endswith("/landmarks"):
                print(f"{addr}  手首=({args[0]:.2f}, {args[1]:.2f})  人差し指先=({args[24]:.2f}, {args[25]:.2f})")
            else:
                shown = ", ".join(f"{a:.2f}" if isinstance(a, float) else str(a) for a in args)
                print(f"{addr}  {shown}")


if __name__ == "__main__":
    main()
