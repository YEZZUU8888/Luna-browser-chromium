#!/bin/bash
# Luna Browser Chromium: arm64 saja (Galaxy A07), tanpa armeabi/aab biar muat
# waktu dan disk runner GitHub publik.
# Jalan 1: ccache antar-run. Compile dibatasi COMPILE_BUDGET_MIN menit
# (default 225) supaya job tidak dibatalkan GitHub di 350 menit dan ccache
# sempat disimpan workflow, lalu run berikutnya melanjutkan dari cache.
source common.sh
set -eE
# Log Actions tidak bisa Luna baca tanpa admin; annotation ini jalan keluarnya.
trap 'echo "::error::build gagal di $0 baris $LINENO perintah: $BASH_COMMAND"' ERR
echo "::notice::VERSION=$VERSION attempt=${ATTEMPT:-0}"
# git am patch Vanadium butuh identitas committer; workflow upstream Titanium
# memasangnya, workflow kita terlewat (akar gagal build 24 Des 2026).
git config --global user.name 'github-actions[bot]'
git config --global user.email 'github-actions[bot]@users.noreply.github.com'

# ccache: env dari workflow, fallback lokal.
export CCACHE_DIR="${CCACHE_DIR:-$SCRIPT_DIR/.ccache}"
# Cacheable beneran bakal GB-an, 5G risiko evict objek awal.
export CCACHE_MAXSIZE=8G
export CCACHE_COMPRESS="${CCACHE_COMPRESS:-true}"
# Attempt 5: level 1 cuma format simpan, tidak mengubah hash/hits,
# hemat CPU simpan-pulih cache yang sekarang sudah 0,9 GB.
export CCACHE_COMPRESSLEVEL=1
# Attempt 2: 80,76% panggilan uncacheable. pch_defines+time_macros standar
# Chromium/PCH, dipaksa (env workflow tidak boleh menimpa diam-diam).
# Attempt 3 bukti: uncacheable 82,78% = Clang modules Chromium 159.
# Manual ccache: sloppiness modules + direct mode + depend mode.
export CCACHE_SLOPPINESS="file_macro,time_macro,time_macros,pch_defines,include_file_ctime,include_file_mtime,locale,modules"
export CCACHE_DEPEND=true
export CCACHE_NOHASHDIR="${CCACHE_NOHASHDIR:-true}"
export CCACHE_COMPILERCHECK="${CCACHE_COMPILERCHECK:-content}"
export CCACHE_BASEDIR="${CCACHE_BASEDIR:-$SCRIPT_DIR}"
export ATTEMPT="$(cat $SCRIPT_DIR/attempt.txt 2>/dev/null || echo 0)"
echo "::notice::attempt=$ATTEMPT cache-env: ACTIONS_CACHE_URL=${ACTIONS_CACHE_URL:+ada} ACTIONS_RUNTIME_TOKEN=${ACTIONS_RUNTIME_TOKEN:+ada}"
mkdir -p "$CCACHE_DIR"
if command -v ccache >/dev/null; then
  ccache -M "$CCACHE_MAXSIZE" >/dev/null || true
  ccache -z >/dev/null || true
  echo "::notice::ccache awal: $(ccache -s | grep -E 'cache size|files in cache' | tr '\n' ' ')"
fi

set_keys
install_deps
sudo dpkg --add-architecture i386; sudo apt-get update; sudo apt-get install -y libgcc-s1:i386 ccache zstd
# Pulih ccache run sebelumnya (aset release, workflow lama tidak bisa diedit).
python3 $SCRIPT_DIR/ccache_store.py restore || echo "::warning::restore ccache gagal, lanjut dingin"
if command -v ccache >/dev/null; then ccache -s || true; fi

fetch_chromium
sync_chromium
./build/install-build-deps.sh --no-prompt

source $SCRIPT_DIR/patch.sh
cp $SCRIPT_DIR/args.gn out/Default/args.gn
gn gen out/Default
mkdir -p out/tmp out/release

# Attempt 2 bukti: setup 17m + compile 150m + simpan cache 0,07GB hitungan
# detik, job cuma 172m dari batas 350m. Budget 270m: setup 17 + 270 +
# simpan cache besar pun masih di bawah 350m, frontier per ronde hampir 2x.
# Attempt 4 bukti: job total 289m (compile 270m + overhead 19m), ninja
# 35513/65216=54,5%, ccache 0,9/8,0GB hits 24,13%. Attempt 5 budget 295m:
# overhead sama = job 314m, margin 36m dari batas 350m buat restore/save
# cache yang membesar. args.gn/sloppiness/compilercheck TIDAK diubah biar
# hits cache attempt 4 tidak invalid.
# Attempt 5 bukti (run #12, 40468ca): job 316,5m, compile 295m habis di
# ninja 63134/65216=96,8% (attempt 4: 54,5%), hits 35985/84087=42,79%,
# cache 1,9/8,0GB tersimpan 2 part 1.714.540.753 byte, belum ada APK.
# Attempt 6 config DIBEKUKAN sama persis (args.gn, sloppiness,
# compilercheck, clang modules, is_official_build, budget 295m) biar
# 84087 cacheable attempt 5 jadi hits; sisa kerja utama 41746 panggilan
# modul C++20 uncacheable + link chrome_public_apk.
BUDGET=295
echo "::notice::compile mulai $(date -u +%H:%M:%SZ), budget ${BUDGET} menit"
set +e
timeout --signal=TERM --kill-after=120 "${BUDGET}m" autoninja -C out/Default chrome_public_apk 2>&1 | tee /tmp/compile.log
RC=${PIPESTATUS[0]}
echo "::notice::progres ninja terakhir: $(grep -oE '\[[0-9]+/[0-9]+\]' /tmp/compile.log | tail -1) rc=$RC"
set -e
if command -v ccache >/dev/null; then
  echo "::notice::ccache sesudah compile: $(ccache -s 2>/dev/null | tr '\n' ' ' | cut -c1-500)"
  echo "::notice::ccache counters: $(ccache --print-stats 2>/dev/null | grep -iE 'uncacheable|unsupported|module|preprocess|link' | tr '\n' ' ' | cut -c1-900)"
  echo "::notice::ccache alasan uncacheable: $((ccache --show-stats --verbose 2>/dev/null || ccache -s -v 2>/dev/null) | grep -iE 'unsupported|precompiled|no input|linking|multiple source|too hard|disabled|error|cacheable|uncacheable' | tr '\n' ' ' | cut -c1-900)"
fi
if [ "$RC" -eq 124 ] || [ "$RC" -eq 137 ]; then
  echo "::notice::compile belum selesai dalam ${BUDGET} menit, simpan ccache buat run berikutnya"
  python3 $SCRIPT_DIR/ccache_store.py save || echo "::error::simpan ccache gagal"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "incomplete=true" >> "$GITHUB_OUTPUT"; fi
  # Set step sesudah ini akan gagal karena APK belum ada, itu penanda
  # incomplete buat Luna memicu run berikutnya dengan commit pemicu.
  exit 0
fi
if [ "$RC" -ne 0 ]; then
  echo "::error::autoninja gagal rc=$RC, simpan ccache dulu biar progres tidak hilang"
  python3 $SCRIPT_DIR/ccache_store.py save || true
  exit "$RC"
fi
echo "::notice::compile selesai $(date -u +%H:%M:%SZ)"
if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "incomplete=false" >> "$GITHUB_OUTPUT"; fi

mv $(find out/Default/apks -name 'Chrome*.apk') out/tmp/$VERSION-arm64-v8a.apk

export PATH=$PWD/third_party/jdk/current/bin/:$PATH
export ANDROID_HOME=$PWD/third_party/android_sdk/public
sign_apk out/tmp/$VERSION-arm64-v8a.apk out/release/$VERSION-arm64-v8a.apk
rm -rf $SCRIPT_DIR/keys
df -h /
