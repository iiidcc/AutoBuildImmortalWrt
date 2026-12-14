#!/usr/bin/env bash
# ImageBuilder runs this inside the target-specific container (not on the router).
# The form selects names, not shell commands or arbitrary package strings.
wrt_has() { [[ " ${WRT_PLUGINS:-} " == *" $1 "* ]]; }

wrt_plan() {
    local series=$1 target=$2 flag name
    WRT_FORMAT=ipk
    [[ $series == 25 || ${WRT_TARGET:-} == *-snapshot ]] && WRT_FORMAT=apk
    WRT_PORTABLE_ONLY=no
    WRT_CORE=arm64
    WRT_FEED=arm64
    WRT_VENDOR=no
    [[ -n ${CUSTOM_PACKAGES:-} ]] && WRT_VENDOR=yes
    case "$target" in
        x86) WRT_CORE=amd64-v1; WRT_FEED=x86 ;;
        arm64) ;;
        a53|wireless)
            case "${WRT_TARGET:-}" in
                ramips-mt7621-*) WRT_CORE=mipsle-softfloat; WRT_PORTABLE_ONLY=yes ;;
                bcm53xx-*|ipq40xx-*) WRT_CORE=armv7; WRT_PORTABLE_ONLY=yes ;;
                *) [[ $WRT_FORMAT != apk ]] || WRT_FEED=arm64-a53 ;;
            esac ;;
        *) echo "未识别的目标平台：$target" >&2; return 1 ;;
    esac

    # Do not inject ARM64 binaries into BCM53xx, IPQ40xx or MT7621 images.
    if [[ $WRT_PORTABLE_ONLY == yes ]]; then
        for flag in quickstart ssr_plus passwall2; do
            if wrt_has "$flag"; then
                echo "当前第三方源不提供 $WRT_TARGET 对应的 $flag 依赖，请取消该勾选。" >&2
                return 1
            fi
        done
        if [[ $WRT_CORE == mipsle-softfloat && ${INCLUDE_DOCKER:-no} == yes ]]; then
            echo "MT7621 源不提供 Dockerman，请取消 Docker。" >&2
            return 1
        fi
    fi

    local -a extra=()
    if [[ ${INCLUDE_DOCKER:-no} == yes ]]; then
        extra+=(luci-app-dockerman luci-i18n-dockerman-zh-cn)
    fi
    if wrt_has enable_store || wrt_has quickstart; then
        WRT_VENDOR=yes
        extra+=(luci-app-store)
    fi
    if wrt_has advancedplus; then
        extra+=(luci-app-advancedplus luci-i18n-advancedplus-zh-cn)
    else
        extra+=(luci-app-argon-config luci-i18n-argon-config-zh-cn)
    fi
    for flag in quickstart smartdns mosdns zerotier ddns_go samba4 upnp wol passwall passwall2 homeproxy ssr_plus; do
        wrt_has "$flag" || continue
        name=${flag//_/-}
        extra+=("luci-app-$name" "luci-i18n-$name-zh-cn")
        case "$flag" in
            quickstart) WRT_VENDOR=yes ;;
            mosdns) [[ $WRT_PORTABLE_ONLY == yes ]] || WRT_VENDOR=yes ;;
            passwall2)
                WRT_VENDOR=yes
                extra+=(geoview xray-core sing-box hysteria kmod-nft-socket kmod-nft-tproxy) ;;
            ssr_plus)
                WRT_VENDOR=yes
                extra+=(kmod-nft-tproxy kmod-nft-socket xray-core naiveproxy) ;;
        esac
    done
    if wrt_has adguardhome; then
        [[ $WRT_FORMAT == apk ]] || WRT_VENDOR=yes
        extra+=(adguardhome luci-app-adguardhome)
    fi
    if wrt_has tailscale; then
        [[ $WRT_FORMAT == apk ]] || WRT_VENDOR=yes
        extra+=(tailscale luci-app-tailscale-community luci-i18n-tailscale-community-zh-cn)
    fi
    if wrt_has openclash; then
        extra+=(luci-app-openclash luci-compat kmod-tun kmod-inet-diag kmod-nft-tproxy bash ip-full unzip)
    fi
    WRT_EXPECTED=()
    for flag in "${extra[@]}"; do
        if [[ $flag == luci-app-* && $flag != luci-app-argon-config ]]; then WRT_EXPECTED+=("$flag"); fi
    done
    # Keep manual additions and exclusions; avoid duplicate dependencies with multiple choices.
    local -a list
    local -A seen=()
    read -ra list <<< "$PACKAGES ${CUSTOM_PACKAGES:-} ${extra[*]}"
    PACKAGES=""
    for name in "${list[@]}"; do
        if [[ -z ${seen[$name]:-} ]]; then
            PACKAGES+="${PACKAGES:+ }$name"
            seen[$name]=1
        fi
    done
}

# Use the same feeds as upstream, pinned to the tested layouts.
wrt_vendor_packages() {
    local repo=store rev=7d68c85c1236d9482b867737eaff425d224b2e79 prepare=prepare-packages.sh
    if [[ $WRT_FORMAT == apk ]]; then
        repo=apk; rev=e287f885d30c76dac82d18ef7565147e6140a541; prepare=apk-prepare-packages.sh
    fi
    local tmp feed
    tmp=$(mktemp -d)
    git init -q "$tmp"
    git -C "$tmp" fetch -q --depth=1 --no-tags "https://github.com/wukongdaily/$repo.git" "$rev"
    git -C "$tmp" checkout -q FETCH_HEAD -- "run/$WRT_FEED"
    feed="$tmp/run/$WRT_FEED"
    mkdir -p extra-packages
    if [[ $WRT_PORTABLE_ONLY == yes ]]; then
        # Only the architecture-independent iStore and LuCI components are copied below.
        if wrt_has enable_store || wrt_has quickstart; then cp "$feed"/luci-app-store-*.run extra-packages/; fi
        if [[ $WRT_FORMAT == ipk ]]; then
            if wrt_has adguardhome; then cp "$feed"/AdGuardHome*.run extra-packages/; fi
            if wrt_has tailscale; then cp -r "$feed/tailscale-community" extra-packages/; fi
        fi
        mkdir "$tmp/portable"
        cp -r extra-packages "$tmp/portable/"
        (cd "$tmp/portable"; sh "/home/build/immortalwrt/shell/$prepare")
        local pkg
        for pkg in "$tmp"/portable/packages/*; do
            case "${pkg##*/}" in
                luci-app-store[-_]*|luci-lib-taskd[-_]*|luci-lib-xterm[-_]*|taskd[-_]*|luci-app-adguardhome*.ipk|luci-*-tailscale-community*.ipk)
                    cp "$pkg" packages/ ;;
            esac
        done
    else
        local part
        for part in "$feed"/*; do
            # AdvancedPlus is injected at a fixed version with its matching translation below.
            if [[ ${part##*/} == luci-app-advancedplus ]] && wrt_has advancedplus; then continue; fi
            cp -r "$part" extra-packages/
        done
        sh "shell/$prepare"
    fi
}

wrt_get() {
    local url=$1 file=$2
    curl -fsSL --retry 3 --connect-timeout 20 -o "$file" "$url"
    test -s "$file"
    if [[ -n ${3:-} ]]; then printf '%s  %s\n' "$3" "$file" | sha256sum -c -; fi
}

wrt_mosdns32() {
    # Native packages for the three architectures absent from the ARM64 feed.
    local arch major=24.10 archive sha
    case "$WRT_TARGET" in
        ramips-mt7621-*) arch=mipsel_24kc ;;
        bcm53xx-*) arch=arm_cortex-a9 ;;
        ipq40xx-*) arch=arm_cortex-a7_neon-vfpv4 ;;
        *) return 1 ;;
    esac
    if [[ $WRT_FORMAT == apk ]]; then major=25.12; fi
    archive="$arch-openwrt-$major"
    case "$archive" in
        arm_cortex-a7_neon-vfpv4-openwrt-24.10) sha=b7c93c6894e2da41a2e90fb030ca3e78f67fae670a3f31f5b8b0f02602923dd3 ;;
        arm_cortex-a7_neon-vfpv4-openwrt-25.12) sha=93732a5476e6b14e67c9a341778080fa5245bf7fe7415680ea0a8eca47d4c9a2 ;;
        arm_cortex-a9-openwrt-24.10) sha=3bc8bf3632fa2d9c372cfc02375c20dba91a294d107606f402d3635caefb80c1 ;;
        arm_cortex-a9-openwrt-25.12) sha=8398fe01452a0308c1e0ad3c79e7c31e8d07bc49183729b2f3123852cc3d6bad ;;
        mipsel_24kc-openwrt-24.10) sha=592e6815358d2338f7e41129358053ad0196ce8a736a41c8900d1f0e5ad5a907 ;;
        mipsel_24kc-openwrt-25.12) sha=80277c5ecc6de13e9d9c157a7c0752635b405f34a43b11d0bb907688e6e625f5 ;;
        *) return 1 ;;
    esac
    wrt_get "https://github.com/sbwml/luci-app-mosdns/releases/download/v5.3.4-r15/$archive.tar.gz" /tmp/mosdns.tar.gz "$sha"
    tar -xzf /tmp/mosdns.tar.gz --strip-components=1 -C packages --wildcards "packages_ci/*.$WRT_FORMAT"
}

wrt_advanced() {
    local base=https://github.com/sirpdboy/luci-app-advancedplus/releases/download/v1.8.7
    local app lang app_sha lang_sha
    if [[ $WRT_FORMAT == apk ]]; then
        app=luci-app-advancedplus-1.8.7-r20251116.apk
        app_sha=23a22f421e3f36a8278286044ec6ca5d44a7a42620a095d9c0e6081e8b13f7a3
        lang=luci-i18n-advancedplus-zh-cn-0.apk
        lang_sha=48487e23e40b3b32acdad911caed71b3f7a858d39d308afa179aaa222c6c882e
    else
        app=luci-app-advancedplus_1.8.7-r20251116_all.ipk
        app_sha=9ff1a6c58c7d41067fbaa968a0f3401708d615c6ac18fcd77c35e04edd3a9a6d
        lang=luci-i18n-advancedplus-zh-cn_0_all.ipk
        lang_sha=ab2ec3b0ec433725be7244e4b79fe6b8e91360c04f3aa0e7578a1093f8df7eec
    fi
    wrt_get "$base/$app" "packages/$app" "$app_sha"
    wrt_get "$base/$lang" "packages/$lang" "$lang_sha"
}

wrt_prepare() {
    mkdir -p packages
    if [[ $WRT_VENDOR == yes ]]; then
        if [[ $WRT_FORMAT == ipk && $WRT_FEED == arm64 && $WRT_PORTABLE_ONLY == no ]]; then
            # The IPK feed mixes ARM64 generic and Cortex-A53; never enable these on ARMv7/MIPS.
            if ! grep -q '^arch aarch64_cortex-a53 ' repositories.conf; then
                sed -i '1iarch aarch64_cortex-a53 15' repositories.conf
            fi
            if ! grep -q '^arch aarch64_generic ' repositories.conf; then
                sed -i '1iarch aarch64_generic 10' repositories.conf
            fi
        fi
        wrt_vendor_packages
    fi
    if [[ $WRT_PORTABLE_ONLY == yes ]] && wrt_has mosdns; then wrt_mosdns32; fi
    # prepare-packages re-creates packages/, so fetch supplementary packages afterwards.
    if wrt_has advancedplus; then wrt_advanced; fi
    if [[ " $PACKAGES " == *" luci-app-openclash "* ]]; then
        local base=https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download
        mkdir -p files/etc/openclash/core
        wrt_get "https://raw.githubusercontent.com/vernesong/OpenClash/core/master/meta/clash-linux-$WRT_CORE.tar.gz" /tmp/clash-meta.tar.gz
        tar -xOzf /tmp/clash-meta.tar.gz > files/etc/openclash/core/clash_meta
        test -s files/etc/openclash/core/clash_meta
        chmod +x files/etc/openclash/core/clash_meta
        wrt_get "$base/geoip.dat" files/etc/openclash/GeoIP.dat
        wrt_get "$base/geosite.dat" files/etc/openclash/GeoSite.dat
    fi
    if [[ " $PACKAGES " == *" luci-app-ssr-plus "* ]]; then
        local mihomo=${WRT_CORE/amd64-v1/amd64-compatible}
        mkdir -p files/usr/bin
        wrt_get "https://github.com/MetaCubeX/mihomo/releases/download/v1.19.24/mihomo-linux-$mihomo-v1.19.24.gz" /tmp/mihomo.gz
        gzip -dc /tmp/mihomo.gz > files/usr/bin/mihomo
        test -s files/usr/bin/mihomo
        chmod +x files/usr/bin/mihomo
    fi
}

# Verify every selected application if the target emits a package manifest.
wrt_verify_image() {
    local app manifest missing=0
    local -a manifests=()
    for manifest in bin/targets/*/*/*.manifest; do
        if [[ -s $manifest ]]; then manifests+=("$manifest"); fi
    done
    if (( ${#manifests[@]} == 0 )); then
        echo "::warning::目标未输出软件包清单，请核对 ImageBuilder 安装日志。"
        return 0
    fi
    for app in "${WRT_EXPECTED[@]}"; do
        if ! awk -v pkg="$app" '$1 == pkg { found=1 } END { exit !found }' "${manifests[@]}"; then
            echo "::error::镜像清单缺少勾选的插件 $app"
            missing=1
        fi
    done
    return "$missing"
}
