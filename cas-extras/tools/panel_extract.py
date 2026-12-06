#!/usr/bin/env python3
"""Extract all DSI panel definitions from the merged cas DTS into a CSV.

Usage: python tools/panel_extract.py dts/cas-merged.dts docs/cas-panels.csv
Each row: node_label, panel_name, mi,panel-id(3 cells), qcom,dsi-panel-id,
width, height, dsc(0/1), fps list, dsi lanes, cmd/video mode,
has_hbm, has_dc_dimming, has_fod, status.
"""
import csv
import re
import sys


def main() -> int:
    src = sys.argv[1] if len(sys.argv) > 1 else r"E:\cas-linux\dts\cas-merged.dts"
    dst = sys.argv[2] if len(sys.argv) > 2 else r"E:\cas-linux\docs\cas-panels.csv"

    node_re = re.compile(r"^\s*([A-Za-z0-9_]+):\s*(qcom,mdss_dsi_[A-Za-z0-9_]+)\s*\{")
    prop_re = re.compile(r"^\s*([A-Za-z0-9_,\.\-]+)\s*(?:=\s*(.+?))?;\s*$")

    props_of_interest = {
        "qcom,mdss-dsi-panel-name",
        "qcom,mdss-dsi-panel-id",
        "mi,panel-id",
        "mi,dsc-panel-id",
        "qcom,mdss-dsi-panel-width",
        "qcom,mdss-dsi-panel-height",
        "qcom,mdss-dsi-panel-framerate",
        "qcom,mdss-dsi-panel-clockrate",
        "qcom,mdss-dsi-traffic-mode",
        "qcom,mdss-dsi-panel-type",
        "qcom,mdss-dsi-panel-phy-timings",
        "qcom,mdss-dsi-display-timings",
        "qcom,mdss-dsi-t-clk-post",
        "qcom,mdss-dsi-t-clk-pre",
        "qcom,mdss-dsi-bpp",
        "qcom,mdss-dsi-h-front-porch",
        "qcom,mdss-dsi-v-front-porch",
        "qcom,mdss-dsi-panel-supplier",
        "status",
    }

    rows = []
    cur = None
    depth = 0
    with open(src, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            m = node_re.match(line)
            if m:
                if cur:
                    rows.append(cur)
                cur = {
                    "node": m.group(1),
                    "compatible_node": m.group(2),
                    "props": {},
                    "dsc": 0,
                    "fps": [],
                    "hbm": 0,
                    "dc": 0,
                    "fod": 0,
                }
                depth = 1
                continue
            if cur is None:
                continue
            stripped = line.strip()
            if stripped.endswith("{"):
                depth += 1
                continue
            if "dsc" in stripped.lower():
                cur["dsc"] += 1
            if "fps" in stripped.lower():
                for mm in re.finditer(r"(?:fps|framerate)[^0-9]{0,6}(0x[0-9a-fA-F]+|\d+)", stripped):
                    v = int(mm.group(1), 0)
                    if 10 < v < 300:
                        cur["fps"].append(v)
            if stripped == "};":
                depth -= 1
                if depth <= 0:
                    rows.append(cur)
                    cur = None
                continue
            pm = prop_re.match(line)
            if not pm:
                continue
            key = pm.group(1)
            val = (pm.group(2) or "").strip()
            low = (key + " " + val).lower()
            if "hbm" in low:
                cur["hbm"] = 1
            if "dc-" in low or "dcs-dimming" in low:
                cur["dc"] = 1
            if "fod" in low or "fingerprint" in low:
                cur["fod"] = 1
            if key in props_of_interest or key.startswith("mi,mdss-dsi-panel") or key.startswith("mi,panel"):
                if key not in cur["props"]:
                    cur["props"][key] = val
    if cur:
        rows.append(cur)

    def prop(r, k, default=""):
        v = r["props"].get(k, default)
        return v.replace(";", "").strip()

    with open(dst, "w", newline="", encoding="utf-8-sig") as fh:
        w = csv.writer(fh)
        w.writerow([
            "node_label", "panel_name", "mi,panel-id", "qcom,panel-id",
            "width", "height", "bpp", "dsc", "mode", "fps_variants",
            "hbm", "dc_dimming", "fod_hint", "supplier_hint", "status",
        ])
        for r in rows:
            name = prop(r, "qcom,mdss-dsi-panel-name")
            mode = "cmd" if "cmd mode" in name.lower() else ("video" if "video" in name.lower() else "")
            # supplier guess: node label prefix dsi_<supplier>_<...>
            sup = r["node"]
            if sup.startswith("dsi_"):
                sup = sup[4:]
            rows_txt = [
                r["node"],
                name,
                prop(r, "mi,panel-id"),
                prop(r, "qcom,mdss-dsi-panel-id"),
                prop(r, "qcom,mdss-dsi-panel-width"),
                prop(r, "qcom,mdss-dsi-panel-height"),
                prop(r, "qcom,mdss-dsi-bpp"),
                r["dsc"],
                mode,
                "/".join(str(x) for x in sorted(set(r["fps"]))),
                r["hbm"],
                r["dc"],
                r["fod"],
                sup.split("_")[0],
                prop(r, "status"),
            ]
            w.writerow(rows_txt)

    print(f"panels written: {len(rows)} -> {dst}")
    fps_all = sorted({x for r in rows for x in r["fps"]})
    print(f"fps variants seen: {fps_all}")
    print(f"cmd mode: {sum(1 for r in rows if 'cmd mode' in prop(r,'qcom,mdss-dsi-panel-name').lower())}"
          f"  video mode: {sum(1 for r in rows if 'video' in prop(r,'qcom,mdss-dsi-panel-name').lower())}")
    print(f"with DSC: {sum(1 for r in rows if r['dsc'])}  with HBM: {sum(1 for r in rows if r['hbm'])}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
