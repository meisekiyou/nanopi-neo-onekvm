#!/bin/bash
# 由 Armbian 在目标系统的 chroot 中执行，任何一步失败都会中止构建
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
SRC=/tmp/overlay

echo ">>> One-KVM"
install -d -m 755 /etc/one-kvm
install -m 600 "$SRC/one-kvm.db" /etc/one-kvm/one-kvm.db
install -m 755 "$SRC/ttyd" /usr/bin/ttyd
apt-get update
apt-get install -y --no-install-recommends "$SRC/one-kvm.deb" device-tree-compiler
if [ -f "$SRC/libyuv.so" ]; then
  install -m 644 "$SRC/libyuv.so" /usr/lib/arm-linux-gnueabihf/libyuv.so
  ldconfig
fi
systemctl enable one-kvm.service
# 在 qemu 下真正运行一次；LD_BIND_NOW 会检查所有符号，提前发现缺库或版本不匹配
LD_BIND_NOW=1 /usr/bin/one-kvm --version

echo ">>> USB OTG"
# Armbian 默认加载 g_serial，会独占唯一的 UDC，One-KVM 就无法创建键鼠设备
echo libcomposite > /etc/modules
echo "blacklist g_serial" > /etc/modprobe.d/one-kvm-otg.conf
# 主线设备树已把 NEO 的 OTG 口设为 peripheral，这里只做校验
dtb=$(find /boot/ -name sun8i-h3-nanopi-neo.dtb | head -n 1)
test -n "$dtb"
node=/soc/usb@1c19000
test "$(fdtget -t s "$dtb" "$node" dr_mode)" = peripheral
test "$(fdtget -t s "$dtb" "$node" status)" = okay

# OTG 口还接着 EHCI0/OHCI0。Armbian v26.11 的内核里，EHCI0 启动时会把 PHY 抢成
# host 模式（dmesg: "Changing dr_mode to 1"），被控机就识别不到键鼠，所以禁用这两个控制器。
# 不影响 USB-A 口（1c1d000）
install -d /boot/overlay-user
dtc -@ -q -I dts -O dtb -o /boot/overlay-user/neo-otg-only.dtbo "$SRC/neo-otg-only.dts"
fdtoverlay -i "$dtb" -o /tmp/neo-check.dtb /boot/overlay-user/neo-otg-only.dtbo
test "$(fdtget -t s /tmp/neo-check.dtb /soc/usb@1c1a000 status)" = disabled
test "$(fdtget -t s /tmp/neo-check.dtb /soc/usb@1c1a400 status)" = disabled
rm -f /tmp/neo-check.dtb
echo "user_overlays=neo-otg-only" >> /boot/armbianEnv.txt

echo ">>> 256MB RAM tuning"
# 默认 CMA 会预留约 20% 内存；无显示输出，32M 足够
echo "extraargs=cma=32M" >> /boot/armbianEnv.txt
# /run 默认是内存的 10%，过小时 systemd 会拒绝 daemon-reload
install -d /etc/initramfs-tools/conf.d
echo "RUNSIZE=32M" > /etc/initramfs-tools/conf.d/one-kvm-lowmem.conf
# 避免后台 apt 任务和 KVM 抢内存（仍可手动 apt update）
systemctl mask apt-daily.timer apt-daily-upgrade.timer
install -d /etc/systemd/system/one-kvm.service.d
printf '[Service]\nEnvironment=MALLOC_ARENA_MAX=2\nOOMScoreAdjust=-800\n' \
  > /etc/systemd/system/one-kvm.service.d/lowmem.conf

echo ">>> Check kernel patch"
# 确认 patches/kernel/ 里的虚拟 U 盘修复确实编进了内核
grep -q musb_ep_rx_kick /boot/System.map-*

echo ">>> Hold kernel packages"
# 锁定内核、设备树和 U-Boot，apt upgrade 不会升级它们；其他软件包照常更新
# 解锁：apt-mark unhold $(apt-mark showhold)
mapfile -t kernel_pkgs < <(dpkg-query -W -f '${db:Status-Status} ${Package}\n' \
  | awk '$1 == "installed" && $2 ~ /^linux-(image|dtb|u-boot)-/ { print $2 }')
printf '%s\n' "${kernel_pkgs[@]}" | grep -q '^linux-image-'
printf '%s\n' "${kernel_pkgs[@]}" | grep -q '^linux-dtb-'
apt-mark hold "${kernel_pkgs[@]}"

apt-get clean
echo ">>> customization finished"
