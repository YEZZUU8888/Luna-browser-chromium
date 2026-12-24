import json
import os
import shutil
import struct
import sys
import time
import urllib.error
import urllib.request
import zipfile


def varint(buf, i):
    value = shift = 0
    while True:
        byte = buf[i]
        i += 1
        value |= (byte & 0x7F) << shift
        shift += 7
        if not byte & 0x80:
            return value, i


folder, name, url = sys.argv[1:]
os.makedirs(folder, exist_ok=True)
build_path = os.path.join(folder, "BUILD.gn")
index_path = os.path.join(folder, "bundled.json")
if not os.path.exists(build_path):
    shutil.copy(os.path.join(os.path.dirname(os.path.abspath(__file__)), "BUILD.gn"), build_path)

crx = f"{name}.crx"
path = os.path.join(folder, crx)
# clients2.google.com menolak request tanpa UA Chrome (balas 400/XML, bukan
# redirect .crx) — penyebab gagal bundle run pertama 24 Des 2026.
url = url.replace("acceptformat=crx2,crx3", "acceptformat=crx3,crx2")
# uBlock Origin MV2 (cjpalhdlnbpafiamejdnhcphjbkeiagm) sudah dicabut dari
# Chrome Web Store: update service balas HTTP 204 kosong (terbukti tes kos
# 25 Des 2026, itu akar gagal bundle). Penggantinya uBlock Origin Lite MV3.
url = url.replace("cjpalhdlnbpafiamejdnhcphjbkeiagm",
                  "ddkjiahejlhfcafbddmgiahcphecmpfh")
headers = {
    "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
                  "AppleWebKit/537.36 (KHTML, like Gecko) "
                  "Chrome/159.0.0.0 Safari/537.36",
    "Accept": "application/x-chrome-extension,*/*",
}
data = None
for attempt in range(1, 4):
    try:
        req = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(req, timeout=120) as resp:
            data = resp.read()
            print(f"{crx}: HTTP {resp.status} final={resp.geturl()} "
                  f"bytes={len(data)} magic={data[:4]!r}")
        break
    except (urllib.error.URLError, TimeoutError) as e:
        print(f"{crx}: percobaan {attempt} gagal: {e}")
        if attempt == 3:
            raise
        time.sleep(10 * attempt)
if not data or data[:4] != b"Cr24":
    sys.exit(f"{crx}: bukan file CRX (bytes={len(data or b'')}, "
             f"awal={data[:200]!r}) — update service menolak request")
open(path, "wb").write(data)
header = data[12:12 + struct.unpack("<I", data[8:12])[0]]
i = 0
while i < len(header):
    key, i = varint(header, i)
    length, i = varint(header, i)
    if key >> 3 == 10000:
        break
    i += length

ext_id = "".join(chr(97 + n) for b in header[i + 2:i + 18] for n in (b >> 4, b & 15))
version = json.load(zipfile.ZipFile(path).open("manifest.json"))["version"]
print(f"{crx}: {ext_id} {version}")

index = json.load(open(index_path)) if os.path.exists(index_path) else {}
index = {k: v for k, v in index.items() if v["external_crx"] != crx}
assert ext_id not in index, f"{crx} shares id {ext_id}, key required"
index[ext_id] = {"external_crx": crx, "external_version": version}
open(index_path, "w").write(json.dumps(index, indent=2) + "\n")

build = open(build_path).read()
for line, entry in [("renaming_sources = [", crx),
                    ("renaming_destinations = [", f"extensions/{crx}")]:
    head, rest = build.split(line, 1)
    body, tail = rest.split("  ]", 1)
    if f'"{entry}",' not in body:
        body += f'    "{entry}",\n'
    build = head + line + body + "  ]" + tail
open(build_path, "w").write(build)
