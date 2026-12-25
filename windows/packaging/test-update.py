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
assert sha(target / inner) == want, "新しい版に入れ替わっていない"

# 新しい版が起動し、前の版を片付けるまで待つ
old = target.with_name(target.name + ".old")
for _ in range(60):
    if not old.exists():
        break
    time.sleep(1)
assert not old.exists(), "新しい版が起動していないか、前の版が残っている"
time.sleep(5)
if inner:
    subprocess.run(["codesign", "--verify", "--deep", "--strict", target], check=True)
    alive = subprocess.run(["pgrep", "-f", str(exe)], capture_output=True).returncode == 0
else:
    alive = b"HiResHunter.exe" in subprocess.run(["tasklist", "/FI", "IMAGENAME eq HiResHunter.exe"], capture_output=True).stdout
assert alive, "新しい版が動き続けていない"
print("OK")
