#!/usr/bin/env bash
# Append a new asset only. The existing tag, release body and other assets are shared.
set -euo pipefail
tag=Autobuild-x86-64
version=${1:?missing firmware version}
source_file=${2:?missing firmware file}
if [[ ! $version =~ ^(24\.10|25\.12)\.[0-9]+$ || ! $GITHUB_RUN_ID =~ ^[0-9]+$ || ! $GITHUB_RUN_ATTEMPT =~ ^[0-9]+$ ]]; then
    echo "::error::固件版本或构建编号无效" >&2
    exit 1
fi
if [[ ! -f $source_file || ! -s $source_file || -L $source_file ]]; then
    echo "::error::缺少非空固件文件：$source_file" >&2
    exit 1
fi
case "${source_file##*/}" in
    "immortalwrt-$version-x86-64-generic-squashfs-combined-efi.img.gz") ext=img.gz ;;
    custom-installer-x86_64.iso) ext=iso ;;
    *) echo "::error::固件名称或实际版本与选择不符：$source_file" >&2; exit 1 ;;
esac

stamp=$(TZ=Asia/Shanghai date +%Y%m%d-%H%M%S)
name="ImmortalWrt-$version-x86_64-$stamp-r$GITHUB_RUN_ID-a$GITHUB_RUN_ATTEMPT.$ext"
stage=$(mktemp -d)
cp -- "$source_file" "$stage/$name"
digest=$(sha256sum "$stage/$name")
# gh rejects duplicate names. Never delete an old asset or edit this shared release.
gh release upload "$tag" "$stage/$name" --repo "$GITHUB_REPOSITORY"
url="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/releases/download/$tag/$name"
printf '### x86-64 · %s\n\n[%s](%s)\n\nSHA-256: `%s`\n' \
    "$tag" "$name" "$url" "${digest%% *}" | tee -a "$GITHUB_STEP_SUMMARY"
