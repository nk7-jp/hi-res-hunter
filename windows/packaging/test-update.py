"""古い版が、新しい版へ自分で入れ替わって起動するかを確かめる（CI 用。Windows / Mac）。

使い方: test-update.py <古いアプリ> <配るファイル> [配るファイルの中身と比べる .app]
"""
import functools, hashlib, http.server, json, pathlib, subprocess, sys, threading, time

target, asset = (pathlib.Path(p).resolve() for p in sys.argv[1:3])
new_app = pathlib.Path(sys.argv[3]).resolve() if len(sys.argv) > 3 else asset
inner = "Contents/MacOS/HiResHunter.dll" if target.suffix == ".app" else ""
sha = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()


class Handler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path == f"/download/v9.9.9/{asset.name}":
            self.path = "/" + asset.name
            return super().do_GET()
        if self.path != f"/latest/download/{asset.name}.json":
            return self.send_error(404)
        body = json.dumps({"version": "9.9.9", "sha256": sha(asset)}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 8123), functools.partial(Handler, directory=asset.parent))
threading.Thread(target=server.serve_forever, daemon=True).start()

want = sha(new_app / inner)
assert sha(target / inner) != want, "はじめから同じ版になっている"
exe = target / "Contents/MacOS/HiResHunter" if inner else target
code = subprocess.run([exe, "--update"], timeout=300).returncode
assert code == 0, f"更新の終了コード {code}"

# 入れ替え役が置き換え、新しい版が起動して前の版と入れ替え役を片付けるまで待つ
rest = [target.with_name(target.name + x) for x in (".old", ".new", ".copy")]


def swapped():
    try:
        return sha(target / inner) == want and not any(p.exists() for p in rest)
    except OSError:  # ちょうど入れ替えている
        return False


for _ in range(90):
    if swapped():
        break
    time.sleep(1)
assert swapped(), f"入れ替わっていないか、残りがある: {[p.name for p in target.parent.iterdir()]}"
time.sleep(5)
if inner:
    subprocess.run(["codesign", "--verify", "--deep", "--strict", target], check=True)
    alive = subprocess.run(["pgrep", "-f", str(exe)], capture_output=True).returncode == 0
else:
    alive = b"HiResHunter.exe" in subprocess.run(["tasklist", "/FI", "IMAGENAME eq HiResHunter.exe"], capture_output=True).stdout
assert alive, "新しい版が動き続けていない"
print("OK")
