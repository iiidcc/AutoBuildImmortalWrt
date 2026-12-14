#!/usr/bin/env python3
"""Translate only the allowlisted checkboxes, never the rest of a dispatch payload."""
import json
import os
import re
import sys
from pathlib import Path

# Input names are shared by every build. GitHub requires literal fields in each YAML.
PLUGINS = {
    "enable_store": "iStore 软件商店",
    "plugin_quickstart": "QuickStart 首页与网络向导（含 iStore）",
    "include_docker": "Docker + Dockerman 容器管理",
    "plugin_advancedplus": "进阶设置 AdvancedPlus（替代 Argon 设置）",
    "plugin_wol": "WOL 网络唤醒",
    "plugin_upnp": "UPnP 自动端口映射",
    "plugin_samba4": "Samba 4 文件共享",
    "plugin_ddns_go": "DDNS-GO 动态域名",
    "plugin_zerotier": "ZeroTier 组网",
    "plugin_tailscale": "Tailscale 组网",
    "plugin_adguardhome": "AdGuard Home 广告过滤",
    "plugin_smartdns": "SmartDNS",
    "plugin_mosdns": "MosDNS",
    "plugin_openclash": "OpenClash",
    "plugin_passwall": "PassWall",
    "plugin_passwall2": "PassWall 2",
    "plugin_ssr_plus": "SSR Plus+",
    "plugin_homeproxy": "HomeProxy",
}


def enabled(value):
    return str(value).lower() in ("true", "yes")


def selection(inputs):
    keys = {k for k in PLUGINS if enabled(inputs.get(k))}
    if "plugin_quickstart" in keys:
        keys.add("enable_store")
    return [k for k in PLUGINS if k in keys]


def form(store, docker, wireless=False):
    fields = []
    for key, label in PLUGINS.items():
        default = {"enable_store": store, "include_docker": docker}.get(key, False)
        if wireless and key == "include_docker":
            label = "Docker + Dockerman（MT7621 不支持）"
        if wireless and key in ("plugin_quickstart", "plugin_ssr_plus", "plugin_passwall2"):
            label += " · 仅 ARM64"
        fields.append(f'      {key}:\n        description: "{label}"\n'
                      f'        type: boolean\n        default: {str(default).lower()}\n')
    return "".join(fields)


def dispatch():
    inputs = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text(encoding="utf-8"))["inputs"]
    if enabled(inputs.get("skip_imagebuilder")):
        message = "预制底包：不重新打包，插件选择和首次启动署名不应用。"
        print("::warning::" + message)
    else:
        selected = selection(inputs)
        flags = " ".join(k.removeprefix("plugin_") for k in selected)
        docker = "yes" if "include_docker" in selected else "no"
        with open(os.environ["GITHUB_ENV"], "a", encoding="utf-8") as env:
            print(f"WRT_PLUGINS={flags}\nINCLUDE_DOCKER={docker}", file=env)
        labels = "、".join(PLUGINS[k] for k in selected) or "无额外插件"
        message = f"申请预装（含自动关联）：{labels}"
        print(message)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
        print("### 自用固件 · 小钢炮博客\n\n" + message, file=summary)


if __name__ == "__main__":
    if sys.argv[1:] == ["--sync"]:
        # Regenerate the repeated input blocks without touching other workflow options.
        for p in sorted(Path(".github/workflows").glob("build-*.yml")):
            text = p.read_text(encoding="utf-8")
            before, tail = text.split("      # plugins:begin\n")
            current, after = tail.split("      # plugins:end\n")

            def checked(key):
                return re.search(rf"^      {key}:\n(?:        .*\n)*?        default: (true|false)",
                                 current, re.M)[1] == "true"

            block = form(checked("enable_store"), checked("include_docker"), "wireless-router" in p.name)
            p.write_bytes((before + "      # plugins:begin\n" + block +
                           "      # plugins:end\n" + after).encode())
    else:
        dispatch()
