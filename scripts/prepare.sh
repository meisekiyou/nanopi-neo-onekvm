#!/bin/bash
# 准备 Armbian 构建所需的文件：One-KVM、缺失的库、默认配置、定制脚本和内核补丁
# 环境变量：ONEKVM_REF（auto 或 tag）、RELEASE、GH_TOKEN
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
build=$PWD/build
overlay=$build/userpatches/overlay
mkdir -p "$overlay"

echo "::group::One-KVM deb"
# 选出 tag 最新、且带有 armhf deb 的 Release
gh api 'repos/mofeng-git/One-KVM/releases?per_page=50' > releases.json
read -r tag url < <(jq -r --arg want "$ONEKVM_REF" '
  [ .[] | select($want == "auto" or .tag_name == $want)
    | .tag_name as $tag | .assets[]
    | select(.name | test("^one-kvm_.*_armhf\\.deb$"))
    | {tag: $tag, url: .browser_download_url} ]
  | sort_by(.tag) | last // empty | "\(.tag) \(.url)"' releases.json) || {
  echo "::error::没有找到 One-KVM Release ($ONEKVM_REF) 的 armhf deb"; exit 1; }
curl -fsSL --retry 3 -o "$overlay/one-kvm.deb" "$url"
version=$(dpkg-deb -f "$overlay/one-kvm.deb" Version)
printf 'ref=%s\nversion=%s\n' "$tag" "$version" | tee -a "$GITHUB_OUTPUT"
echo "::endgroup::"

echo "::group::libyuv"
# 0.3.0 的 armhf deb 需要 libyuv.so，却没有打包它；发行版自带的又太旧，
# 所以缺的时候用 One-KVM 锁定的版本编译
dpkg-deb -x "$overlay/one-kvm.deb" deb-root
if readelf -d deb-root/usr/bin/one-kvm | grep -q 'NEEDED.*\[libyuv\.so\]' \
  && [ -z "$(find deb-root -name 'libyuv.so*')" ]; then
  sudo apt-get update
  sudo apt-get install -y --no-install-recommends cmake g++-arm-linux-gnueabihf
  git clone --depth 1 --branch "$tag" https://github.com/mofeng-git/One-KVM.git one-kvm-src
  sudo bash one-kvm-src/build/cross/build-native.sh armv7 jpeg
  sudo bash one-kvm-src/build/cross/build-native.sh armv7 yuv
  arm-linux-gnueabihf-strip -o "$overlay/libyuv.so" /usr/arm-linux-gnueabihf/lib/libyuv.so
else
  echo "这个版本不需要补 libyuv"
fi
echo "::endgroup::"

echo "::group::ttyd、默认配置和定制脚本"
curl -fsSL --retry 3 -o "$overlay/ttyd" \
  https://github.com/tsl0922/ttyd/releases/download/1.7.7/ttyd.armhf
echo "8240c8438b68d3b10b0e1a4e7c914d70fca6a7606b516f40bf40adfa1044d801  $overlay/ttyd" | sha256sum -c
python3 "$repo/scripts/default-config.py" "$overlay/one-kvm.db"
cp "$repo/scripts/neo-otg-only.dts" "$overlay/"
install -m 755 "$repo/scripts/customize-image.sh" "$build/userpatches/customize-image.sh"
echo "::endgroup::"

echo "::group::内核补丁"
for dir in "$build"/patch/kernel/archive/sunxi-*; do
  dest=$build/userpatches/kernel/archive/$(basename "$dir")
  mkdir -p "$dest"
  cp -v "$repo"/patches/kernel/*.patch "$dest/"
done
echo "::endgroup::"

echo "::group::预检：在 armhf 容器里运行 One-KVM"
# 花几十分钟做镜像之前，先确认程序在目标系统上能跑
docker run --rm --platform linux/arm/v7 -v "$overlay:/overlay:ro" "debian:$RELEASE-slim" bash -euc '
  export DEBIAN_FRONTEND=noninteractive
  ln -s /bin/true /usr/bin/systemctl
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends /overlay/one-kvm.deb > /dev/null
  if [ -f /overlay/libyuv.so ]; then
    install -m 644 /overlay/libyuv.so /usr/lib/arm-linux-gnueabihf/libyuv.so
  fi
  LD_BIND_NOW=1 /usr/bin/one-kvm --version'
echo "::endgroup::"
