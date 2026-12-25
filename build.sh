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
export CCACHE_MAXSIZE="${CCACHE_MAXSIZE:-5G}"
export CCACHE_COMPRESS="${CCACHE_COMPRESS:-true}"
export CCACHE_SLOPPINESS="${CCACHE_SLOPPINESS:-file_macro,time_macro,include_file_ctime,include_file_mtime,locale}"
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

BUDGET="${COMPILE_BUDGET_MIN:-150}"
echo "::notice::compile mulai $(date -u +%H:%M:%SZ), budget ${BUDGET} menit"
set +e
timeout --signal=TERM --kill-after=120 "${BUDGET}m" autoninja -C out/Default chrome_public_apk
RC=$?
set -e
if command -v ccache >/dev/null; then echo "::notice::ccache sesudah compile: $(ccache -s 2>/dev/null | tr '\n' ' ' | cut -c1-400)"; fi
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
