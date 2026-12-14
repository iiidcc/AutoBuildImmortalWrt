#!/usr/bin/env python3
"""Offline checks: run from repo root with Python 3.9+, PyYAML and Bash."""
import contextlib
import io
import json
import os
import runpy
import subprocess
import tempfile
from pathlib import Path

import yaml

app = runpy.run_path(".github/scripts/plugins.py")
fields = set(app["PLUGINS"])
bash = os.environ.get("TEST_BASH", "bash")
cases = []
names = {
    "enable_store": "store", "include_docker": "dockerman",
    "plugin_tailscale": "tailscale-community",
}


def env_for(inputs):
    with tempfile.TemporaryDirectory() as d:
        base = Path(d)
        event, output, summary = [base / name for name in ("event", "env", "summary")]
        event.write_text(json.dumps({"inputs": inputs}), encoding="utf-8")
        os.environ.update(GITHUB_EVENT_PATH=str(event), GITHUB_ENV=str(output),
                          GITHUB_STEP_SUMMARY=str(summary))
        with contextlib.redirect_stdout(io.StringIO()):
            app["dispatch"]()
        result = output.read_text(encoding="utf-8") if output.exists() else ""
        assert "test-private" not in result + summary.read_text(encoding="utf-8")
        return dict(line.split("=", 1) for line in result.splitlines())


def check(version, platform, inputs, target="", unsupported=False):
    env = env_for(dict(inputs, pppoe_account="test-private", plugin_unknown="true"))
    selected = {k for k in fields if str(inputs.get(k)).lower() == "true"}
    if "plugin_quickstart" in selected:
        selected.add("enable_store")
    want = {"luci-app-" + names.get(k, k[7:].replace("_", "-")) for k in selected}
    cases.append((version, platform, target, env, want, unsupported))


workflows = sorted(Path(".github/workflows").glob("build-*.yml"))
assert len(workflows) == 15
for path in workflows:
    text = path.read_text(encoding="utf-8")
    spec = yaml.load(text, Loader=yaml.BaseLoader)
    inputs = spec["on"]["workflow_dispatch"]["inputs"]
    assert fields <= inputs.keys() and len(inputs) <= 25, path
    assert all(inputs[k]["type"] == "boolean" for k in fields)
    assert text.count("python3 .github/scripts/plugins.py") == 1
    assert text.count("-e WRT_PLUGINS -e INCLUDE_DOCKER") == 1
    script = next(line.split('}}/')[1].split(':')[0] for line in text.splitlines()
                  if '-v "' in line and '/build.sh"' in line)
    build = Path(script).read_text(encoding="utf-8")
    version, platform = next(s.split()[1:] for s in build.splitlines() if s.startswith("wrt_plan "))
    assert build.index("wrt_prepare") < build.index("make image") < build.index("wrt_verify_image")
    check(version, platform, {k: v.get("default", "") for k, v in inputs.items()})
    for key in sorted(fields):
        check(version, platform, {key: "true"})
    check(version, platform, dict.fromkeys(fields, False))
    check(version, platform, dict.fromkeys(fields, True))

assert env_for({"skip_imagebuilder": True, "enable_store": True}) == {}
for version in ("24", "25"):
    for target in ("ramips-mt7621", "bcm53xx-generic", "ipq40xx-generic"):
        check(version, "wireless", {"plugin_mosdns": True, "plugin_openclash": True}, target+"-openwrt")
        for flag in ("plugin_quickstart", "plugin_ssr_plus", "plugin_passwall2"):
            check(version, "wireless", {flag: True}, target+"-openwrt", True)
    check(version, "wireless", {"include_docker": True}, "ramips-mt7621-openwrt", True)
    check(version, "wireless", {"plugin_homeproxy": True}, "qualcommax-ipq60xx-snapshot")
check("23", "wireless", {}, "mediatek-filogic-openwrt-23.05.4")

# One shell process; no package downloads, Docker, or release steps.
script = """set -eo pipefail
source shell/firmware-plugins.sh
while IFS='|' read -r version platform WRT_TARGET INCLUDE_DOCKER WRT_PLUGINS; do
    PACKAGES='curl luci-theme-argon'
    if wrt_plan "$version" "$platform" 2>/dev/null; then
        echo "$WRT_FORMAT|$WRT_CORE|$PACKAGES"
    else
        echo "unsupported"
    fi
done
"""
payload = "".join(f"{v}|{p}|{t}|{e['INCLUDE_DOCKER']}|{e['WRT_PLUGINS']}\n"
                  for v, p, t, e, _, _ in cases)
run = subprocess.run([bash, "--noprofile", "--norc", "-c", script],
                     input=payload.encode(), stdout=subprocess.PIPE, check=True)
results = run.stdout.decode().splitlines()
assert len(results) == len(cases)
for case, result in zip(cases, results):
    version, platform, target, _, want, unsupported = case
    if unsupported:
        assert result == "unsupported", case
        continue
    fmt, core, packages = result.split("|")
    assert fmt == ("apk" if version == "25" or target.endswith("snapshot") else "ipk")
    if target.startswith("ramips"):
        assert core == "mipsle-softfloat"
    if target.startswith(("bcm53xx", "ipq40xx")):
        assert core == "armv7"
    if "luci-app-advancedplus" not in want:
        want.add("luci-app-argon-config")
    got = packages.split()
    assert len(set(got)) == len(got)
    assert {n for n in got if n.startswith("luci-app-")} == want, (case, got)
print(f"PASS: {len(workflows)} forms, {len(cases)} selections, prebuilt path and log redaction")
