#!/usr/bin/env bash
set -euo pipefail

work=$GITHUB_WORKSPACE
alarm=$RUNNER_TEMP/alarm
target=$RUNNER_TEMP/asphalt-rootfs
tarball=$RUNNER_TEMP/ArchLinuxARM-aarch64-latest.tar.gz
mirror=https://ca.us.mirror.archlinuxarm.org/os
archive=${tarball##*/}
fingerprint=68B3537F39A313B3E574D06777193F152BDBE6A6

cd "$work"
mkdir -p "$alarm" release-assets
curl --fail --location --retry 4 --output "$tarball" "$mirror/$archive"
curl --fail --location --retry 4 --output "$tarball.sig" "$mirror/$archive.sig"
curl --fail --location --retry 4 --output "$RUNNER_TEMP/alarm-signing-key.gpg" \
    "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x$fingerprint"
gpg --batch --show-keys --with-colons "$RUNNER_TEMP/alarm-signing-key.gpg" |
    awk -F: -v fingerprint="$fingerprint" '$1 == "fpr" { print $10; exit }' |
    grep -Fx "$fingerprint"
gpg --batch --dearmor --output "$RUNNER_TEMP/alarm-keyring.gpg" "$RUNNER_TEMP/alarm-signing-key.gpg"
gpgv --keyring "$RUNNER_TEMP/alarm-keyring.gpg" "$tarball.sig" "$tarball"

sudo bsdtar -xpf "$tarball" -C "$alarm"
sudo mkdir -p "$alarm$work"
sudo mount --bind "$alarm" "$alarm"
trap 'sudo umount "$alarm"' EXIT
sudo mount --bind "$work" "$alarm$work"
trap 'sudo umount "$alarm$work"; sudo umount "$alarm"' EXIT
sudo arch-chroot "$alarm" pacman-key --init
sudo arch-chroot "$alarm" pacman-key --populate archlinuxarm
sudo arch-chroot "$alarm" pacman -Syu --needed --noconfirm base-devel git
sudo arch-chroot "$alarm" bash -c 'cd "$1"; MAKEFLAGS="-j$(nproc)" ASPHALT_FIRMWARE_DIR="$1/firmware" scripts/build-packages.sh --kernel "$1/kernel-out"' bash "$work"
sudo umount "$alarm$work"
trap 'sudo umount "$alarm"' EXIT
sudo umount "$alarm"
trap - EXIT
sudo find "$alarm" -xdev -depth -delete
df -h "$work"

sudo scripts/build-rootfs.sh --target "$target" --tarball "$tarball" \
    --user alarm --desktop hyprland
sudo find "$target/var/cache/pacman/pkg" -maxdepth 1 -type f -delete
rm -- "$tarball"
root_uuid=$(jq -er .loader.identity.ROOT_UUID kernel-out/flash/manifest.json)
root_bytes=$(sudo du -sb "$target" | cut -f1)
size_mib=$(( (root_bytes + 1048575) / 1048576 + 1024 ))
if (( size_mib < 8192 )); then size_mib=8192; fi
df -h "$target" "$work"
sudo mkfs.ext4 -q -L asphalt-arch -U "$root_uuid" -E root_owner=0:0 \
    -d "$target" "$RUNNER_TEMP/asphalt-root.img" "${size_mib}M"
sudo e2fsck -fn "$RUNNER_TEMP/asphalt-root.img"
test "$(sudo blkid -p -s UUID -o value "$RUNNER_TEMP/asphalt-root.img")" = "$root_uuid"
du -h "$RUNNER_TEMP/asphalt-root.img"
sudo find "$target" -xdev -depth -delete

zstd -T2 -6 -c "$RUNNER_TEMP/asphalt-root.img" |
    split --bytes=1900M --numeric-suffixes - release-assets/asphalt-root.img.zst.part-
if [[ ! -e release-assets/asphalt-root.img.zst.part-01 ]]; then
    mv release-assets/asphalt-root.img.zst.part-00 release-assets/asphalt-root.img.zst
fi
cat release-assets/asphalt-root.img.zst* | zstd -t
tar -cf release-assets/asphalt-packages.tar -C pkgbuilds/out -- .
df -h "$work"
