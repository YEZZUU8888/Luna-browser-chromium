#!/bin/bash
# Luna Browser Chromium: arm64 saja (Galaxy A07), tanpa armeabi/aab biar muat
# waktu dan disk runner GitHub publik.
source common.sh
set -eE
# Log Actions tidak bisa Luna baca tanpa admin; annotation ini jalan keluarnya.
trap 'echo "::error::build gagal di $0 baris $LINENO perintah: $BASH_COMMAND"' ERR
echo "::notice::VERSION=$VERSION"
# git am patch Vanadium butuh identitas committer; workflow upstream Titanium
# memasangnya, workflow kita terlewat (akar gagal build 24 Des 2026).
git config --global user.name 'github-actions[bot]'
git config --global user.email 'github-actions[bot]@users.noreply.github.com'
set_keys
install_deps
sudo dpkg --add-architecture i386; sudo apt-get update; sudo apt-get install -y libgcc-s1:i386

fetch_chromium
sync_chromium
./build/install-build-deps.sh --no-prompt

source $SCRIPT_DIR/patch.sh
cp $SCRIPT_DIR/args.gn out/Default/args.gn
gn gen out/Default
mkdir -p out/tmp out/release

autoninja -C out/Default chrome_public_apk
mv $(find out/Default/apks -name 'Chrome*.apk') out/tmp/$VERSION-arm64-v8a.apk

export PATH=$PWD/third_party/jdk/current/bin/:$PATH
export ANDROID_HOME=$PWD/third_party/android_sdk/public
sign_apk out/tmp/$VERSION-arm64-v8a.apk out/release/$VERSION-arm64-v8a.apk
rm -rf $SCRIPT_DIR/keys
df -h /
