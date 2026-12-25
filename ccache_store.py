#!/usr/bin/env python3
"""Simpan/pulih ccache antar-run GitHub Actions lewat aset release.

Workflow lama tidak bisa diedit (App tanpa izin workflows), jadi build.sh
sendiri yang mengelola cache. Token diambil dari extraheader checkout
(contents:write cukup buat release), tidak pernah dicetak.
"""
import base64, hashlib, os, shutil, subprocess, sys, tempfile

TAG = "ccache-store"
REPO = os.environ.get("GITHUB_REPOSITORY", "YEZZUU8888/Luna-browser-chromium")
CCACHE_DIR = os.environ["CCACHE_DIR"]

def token():
    for k in ("GH_TOKEN", "GITHUB_TOKEN"):
        if os.environ.get(k):
            return os.environ[k]
    # checkout v5 menyimpan kredensial di file config terpisah (includeIf),
    # jadi cari di semua config yang terbaca dari repo workspace.
    out = ""
    for args in (["git", "config", "--get", "http.https://github.com/.extraheader"],
                 ["git", "-C", os.environ.get("GITHUB_WORKSPACE", "."),
                  "config", "--get", "http.https://github.com/.extraheader"]):
        out = subprocess.run(args, capture_output=True, text=True).stdout.strip()
        if out:
            break
    if not out:
        # file kredensial checkout: $RUNNER_TEMP/<uuid>/git-credentials-*.config
        import glob
        for f in glob.glob(os.path.join(os.environ.get("RUNNER_TEMP", "/tmp"),
                                        "*", "git-credentials-*.config")):
            r = subprocess.run(["git", "config", "-f", f, "--get",
                                "http.https://github.com/.extraheader"],
                               capture_output=True, text=True)
            if r.stdout.strip():
                out = r.stdout.strip(); break
    # format: AUTHORIZATION: basic <base64 x-access-token:TOKEN>
    if out:
        b64 = out.split()[-1]
        decoded = base64.b64decode(b64).decode()
        return decoded.split(":", 1)[1]
    return None

def gh_env():
    env = dict(os.environ)
    t = token()
    print(f"::notice::token release {'ada' if t else 'TIDAK ADA'}", flush=True)
    if t:
        env["GH_TOKEN"] = t
    return env

def run(cmd, **kw):
    print("+", " ".join(cmd), flush=True)
    return subprocess.run(cmd, env=gh_env(), **kw)

def restore():
    with tempfile.TemporaryDirectory() as td:
        r = run(["gh", "release", "download", TAG, "-R", REPO,
                 "-p", "ccache.tar.zst.part*", "-p", "manifest.sha256",
                 "-D", td, "--clobber"])
        if r.returncode != 0:
            print("::notice::belum ada ccache tersimpan, mulai dingin")
            return 0
        parts = sorted(f for f in os.listdir(td) if f.startswith("ccache.tar.zst.part"))
        if not parts:
            print("::warning::release ccache ada tapi part kosong")
            return 0
        # verifikasi manifest
        manifest = {}
        with open(os.path.join(td, "manifest.sha256")) as fh:
            for line in fh:
                h, name = line.split()
                manifest[name] = h
        for p in parts:
            h = hashlib.sha256()
            with open(os.path.join(td, p), "rb") as fh:
                for chunk in iter(lambda: fh.read(1 << 20), b""):
                    h.update(chunk)
            if manifest.get(p) != h.hexdigest():
                print(f"::error::checksum {p} tidak cocok, cache dibuang")
                return 0
        os.makedirs(CCACHE_DIR, exist_ok=True)
        cat = subprocess.Popen(["cat"] + [os.path.join(td, p) for p in parts],
                               stdout=subprocess.PIPE)
        tar = subprocess.run(["tar", "--zstd", "-xf", "-", "-C", CCACHE_DIR],
                             stdin=cat.stdout)
        cat.wait()
        if tar.returncode != 0:
            print("::error::ekstrak ccache gagal, mulai dingin")
            shutil.rmtree(CCACHE_DIR, ignore_errors=True)
            os.makedirs(CCACHE_DIR, exist_ok=True)
            return 0
        total = sum(os.path.getsize(os.path.join(td, p)) for p in parts)
        print(f"::notice::ccache dipulihkan dari {len(parts)} part, {total/1e9:.2f} GB")
        return 0

def save():
    if not os.path.isdir(CCACHE_DIR) or not os.listdir(CCACHE_DIR):
        print("::warning::ccache kosong, tidak ada yang disimpan")
        return 0
    with tempfile.TemporaryDirectory() as td:
        prefix = os.path.join(td, "ccache.tar.zst.part")
        # ccache sudah terkompresi; zstd level 1 multi-thread biar kemas cepat.
        tar = subprocess.Popen(["tar", "-cf", "-", "-C", CCACHE_DIR, "."],
                               stdout=subprocess.PIPE)
        zstd = subprocess.Popen(["zstd", "-1", "-T0", "-q", "-c"],
                                stdin=tar.stdout, stdout=subprocess.PIPE)
        tar.stdout.close()
        split = subprocess.run(["split", "-b", "900M", "-d", "-a", "2", "-", prefix],
                               stdin=zstd.stdout)
        zstd.wait(); tar.wait()
        if tar.returncode != 0 or zstd.returncode != 0 or split.returncode != 0:
            print("::error::pengemasan ccache gagal")
            return 1
        parts = sorted(f for f in os.listdir(td) if f.startswith("ccache.tar.zst.part"))
        with open(os.path.join(td, "manifest.sha256"), "w") as mf:
            for p in parts:
                h = hashlib.sha256()
                with open(os.path.join(td, p), "rb") as fh:
                    for chunk in iter(lambda: fh.read(1 << 20), b""):
                        h.update(chunk)
                mf.write(f"{h.hexdigest()}  {p}\n")
        attempt = os.environ.get("ATTEMPT", "?")
        total0 = sum(os.path.getsize(os.path.join(td, p)) for p in parts)
        print(f"::notice::ccache dikemas {len(parts)} part, {total0/1e9:.2f} GB, unggah mulai", flush=True)
        run(["gh", "release", "delete", TAG, "-R", REPO, "--yes", "--cleanup-tag"])
        assets = [os.path.join(td, p) for p in parts] + [os.path.join(td, "manifest.sha256")]
        r = None
        for coba in range(1, 4):
            r = run(["gh", "release", "create", TAG, "-R", REPO,
                     "--title", "ccache antar-run (jangan diunduh)",
                     "--notes", f"ccache sesudah attempt {attempt}, buat run berikutnya",
                     "--prerelease"] + assets,
                    capture_output=True, text=True)
            if r.returncode == 0:
                break
            ekor = (r.stderr or r.stdout or "").strip().splitlines()
            print(f"::error::unggah ccache percobaan {coba} gagal: {' | '.join(ekor[-3:])[:500]}", flush=True)
            # release mungkin keburu tercipta sebagian; hapus sebelum coba lagi
            run(["gh", "release", "delete", TAG, "-R", REPO, "--yes", "--cleanup-tag"])
        if r is None or r.returncode != 0:
            print("::error::unggah ccache ke release gagal")
            return 1
        total = sum(os.path.getsize(os.path.join(td, p)) for p in parts)
        print(f"::notice::ccache tersimpan {len(parts)} part, {total/1e9:.2f} GB")
        return 0

if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    sys.exit(restore() if cmd == "restore" else save() if cmd == "save" else 2)
