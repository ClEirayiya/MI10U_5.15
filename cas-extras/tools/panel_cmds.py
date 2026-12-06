#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""panel_cmds.py - 从 dtc 反编译的 DTS 抽取 Qualcomm MDSS DSI 命令序列。

用法（在 E:\\cas-linux 下）：
    python tools/panel_cmds.py --dts dts/cas-merged.dts --outdir dts --summary docs/03-panel-sequences.md

仅用标准库。十六进制 token 原样输出（大小写与 dts 一致），不做任何舍入/截断。

vendor 私有格式（Qualcomm struct dsi_cmd_desc，7 字节定长头）：
    <dtype> <last> <vc> <ack> <wait> <len_hi> <len_lo> <payload[len]>
    payload_len = (len_hi << 8) | len_lo
"""
import argparse
import os
import re
import sys

TARGETS = [
    "dsi_j1s_42_02_0a_dsc_cmd",
    "dsi_j2_42_02_0b_dsc_cmd",
    "dsi_l10a_36_02_0a_dsc_cmd",
    "dsi_l10a_42_02_0a_dsc_cmd",
    "dsi_l3a_mp_42_02_0a_dsc_cmd",
    "dsi_j2s_mp_42_02_0a_dsc_cmd",
    "dsi_k11a_38_08_0a_dsc_cmd",
]

CMD_PROPS = [
    "qcom,mdss-dsi-on-command",
    "qcom,mdss-dsi-pre-on-command",
    "qcom,mdss-dsi-post-on-command",
    "qcom,mdss-dsi-post-panel-on-command",
    "qcom,mdss-dsi-off-command",
    "qcom,mdss-dsi-timing-switch-command",
    "qcom,mdss-dsi-nolp-command",
    "qcom,mdss-dsi-aod-on-command",
    "qcom,mdss-dsi-aod-off-command",
]

STATE_PROPS = [
    "qcom,mdss-dsi-on-command-state",
    "qcom,mdss-dsi-off-command-state",
    "qcom,mdss-dsi-timing-switch-command-state",
]

GEO_PROPS = [
    ("width", "qcom,mdss-dsi-panel-width"),
    ("height", "qcom,mdss-dsi-panel-height"),
    ("hfp", "qcom,mdss-dsi-h-front-porch"),
    ("hbp", "qcom,mdss-dsi-h-back-porch"),
    ("hpw", "qcom,mdss-dsi-h-pulse-width"),
    ("vfp", "qcom,mdss-dsi-v-front-porch"),
    ("vbp", "qcom,mdss-dsi-v-back-porch"),
    ("vpw", "qcom,mdss-dsi-v-pulse-width"),
    ("hskew", "qcom,mdss-dsi-h-sync-skew"),
    ("framerate", "qcom,mdss-dsi-panel-framerate"),
    ("bpp", "qcom,mdss-dsi-bpp"),
    ("clockrate", "qcom,mdss-dsi-panel-clockrate"),
    ("type", "qcom,mdss-dsi-panel-type"),
    ("traffic", "qcom,mdss-dsi-traffic-mode"),
    ("phy", "qcom,mdss-dsi-panel-phy-timings"),
]

DTYPE_DESC = {
    0x05: "DCS short read",
    0x15: "DCS short write",
    0x39: "DCS long write",
    0x03: "generic short write",
    0x29: "generic long write",
    0x13: "generic short read",
    0x23: "generic long read",
}

NODE_RE = re.compile(r"(?:([A-Za-z0-9_\-]+)\s*:\s*)?(qcom,mdss_dsi_[A-Za-z0-9_]+)\s*\{")


def strip_comments(text):
    out = []
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c == '"':
            j = i + 1
            while j < n:
                if text[j] == "\\":
                    j += 2
                    continue
                if text[j] == '"':
                    break
                j += 1
            out.append(text[i:j + 1])
            i = j + 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "*":
            j = text.find("*/", i + 2)
            i = n if j < 0 else j + 2
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "/":
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        out.append(c)
        i += 1
    return "".join(out)


def iter_nodes(text):
    """yield (label, name, block_text) for every `[label:] qcom,mdss_dsi_xxx { ... }`."""
    for m in NODE_RE.finditer(text):
        start = text.index("{", m.start())
        depth = 0
        i = start
        in_str = False
        while i < len(text):
            ch = text[i]
            if in_str:
                if ch == "\\":
                    i += 2
                    continue
                if ch == '"':
                    in_str = False
            elif ch == '"':
                in_str = True
            elif ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    break
            i += 1
        yield (m.group(1) or "", m.group(2), text[start + 1:i])


def scan_stmts(block):
    """yield (path_tuple, prop_name, raw_value) for every `name = value;`."""
    stmts = []
    stack = []
    buf = []
    i, n = 0, len(block)
    while i < n:
        ch = block[i]
        if ch == '"':
            j = i + 1
            while j < n:
                if block[j] == "\\":
                    j += 2
                    continue
                if block[j] == '"':
                    break
                j += 1
            buf.append(block[i:j + 1])
            i = j + 1
            continue
        if ch == "{":
            head = "".join(buf).strip()
            last = head.splitlines()[-1] if head else ""
            stack.append(last.split(":", 1)[-1].strip())
            buf = []
            i += 1
            continue
        if ch == "}":
            if stack:
                stack.pop()
            buf = []
            i += 1
            continue
        if ch == ";":
            stmt = "".join(buf).strip()
            buf = []
            i += 1
            if "=" in stmt:
                k, v = stmt.split("=", 1)
                stmts.append((tuple(stack), k.strip(), v.strip()))
            continue
        buf.append(ch)
        i += 1
    return stmts


def byte_tokens(value):
    """hex byte tokens from every [...] group (order preserved, text untouched).

    兼容两种 dtc 输出形态：
      1) 字节数组  [39 01 00 00 00 00 05 ff aa 55 a5 81]
      2) 单元数组  <0x39010000 0x5ff 0xaa55a581 ...>   → 每单元按 4 字节大端展开
    厂商 overlay 里同一属性可能被编成 u32 cells（见 j1s/k11a 的 on-command），
    必须展开否则会得到 0 字节。
    """
    out = []
    for grp in re.findall(r"\[([^\]]*)\]", value):
        for tok in grp.replace("\n", " ").split():
            tok = tok.strip(",")
            if re.fullmatch(r"[0-9A-Fa-f]{1,2}", tok):
                out.append(tok)
    if out:
        return out
    for grp in re.findall(r"<([^>]*)>", value):
        for tok in grp.replace("0x", " 0x").split():
            tok = tok.strip(",").strip()
            if not tok:
                continue
            try:
                v = int(tok, 0) if tok.lower().startswith("0x") else int(tok, 10)
            except ValueError:
                continue
            v &= 0xFFFFFFFF
            out.extend(["%02x" % ((v >> s) & 0xFF) for s in (24, 16, 8, 0)])
    return out


def cell_tokens(value):
    out = []
    for grp in re.findall(r"<([^>]*)>", value):
        for tok in grp.replace(",", " ").split():
            if tok.strip():
                out.append(tok.strip())
    return out


def as_int(tok):
    try:
        return int(tok, 16) if tok.lower().startswith("0x") else int(tok, 0)
    except ValueError:
        return None


def decode(tokens):
    """7-byte header decode; returns list of readable lines."""
    vals = [int(t, 16) for t in tokens]
    lines = []
    i = 0
    n = len(vals)
    while i + 7 <= n:
        dt, last, vc, ack, wait = vals[i:i + 5]
        ln = (vals[i + 5] << 8) | vals[i + 6]
        body = i + 7
        if body + ln > n:
            lines.append("  !! truncated at 0x%x: need %d payload bytes, have %d"
                         % (i, ln, n - body))
            i = n
            break
        payload = tokens[body:body + ln]
        lines.append("  %02x cmd len=%3d wait=%3d last=%d vc=%d ack=%d [%s]"
                     % (dt, ln, wait, last, vc, ack, " ".join(payload)))
        i = body + ln
    if i < n:
        lines.append("  !! residual %d bytes: %s" % (n - i, " ".join(tokens[i:])))
    return lines


def collect(text):
    text = strip_comments(text)
    hits = {}
    for label, name, block in iter_nodes(text):
        tail = name.split("mdss_dsi_", 1)[-1]
        keys = {label, name, tail, "dsi_" + tail}
        for target in TARGETS:
            if target in hits:
                continue
            if target in keys:
                hits[target] = {"label": label or ("dsi_" + tail),
                                "name": name, "block": block}
    return hits


def build(panel):
    stmts = scan_stmts(panel["block"])
    order = []
    groups = {}
    for path, prop, val in stmts:
        if path not in groups:
            groups[path] = []
            order.append(path)
        groups[path].append((prop, val))
    return order, groups


def ptext(path):
    return "/".join(path) if path else "(panel)"


def first_of(groups, order, prop):
    for path in order:
        for p, v in groups[path]:
            if p == prop:
                return v
    return None


def write_txt(path_out, panel, order, groups):
    lines = []
    pid = first_of(groups, order, "mi,panel-id")
    pid_s = pid.replace("<", "").replace(">", "").replace(";", "") if pid else ""
    lines.append("# node: %s   mi,panel-id: %s" % (panel["label"], pid_s.strip()))
    lines.append("## geometry")
    kept = []
    for short, prop in GEO_PROPS:
        raw = first_of(groups, order, prop)
        if raw is None:
            continue
        cells = cell_tokens(raw)
        if short in ("type", "traffic"):
            kept.append("%s=%s" % (short, raw.strip().strip('"')))
        elif cells:
            v = as_int(cells[0])
            kept.append("%s=%s" % (short, v if v is not None else cells[0]))
    lines.append(" ".join(k for k in kept if "=" in k and k.split("=")[0] in
                          ("width", "height", "bpp", "framerate", "type", "traffic")))
    lines.append(" ".join(k for k in kept if "=" in k and k.split("=")[0] in
                          ("hfp", "hbp", "hpw", "vfp", "vbp", "vpw", "hskew", "clockrate", "phy")))
    lines.append("## dsc")
    for path in order:
        for prop, val in groups[path]:
            if "dsc" in prop:
                lines.append("%s = %s   [%s]" % (prop, val.strip(";").strip(), ptext(path)))
    for prop in list(CMD_PROPS) + list(STATE_PROPS):
        for path in order:
            for p, v in groups[path]:
                if p != prop:
                    continue
                if prop in STATE_PROPS:
                    lines.append("## %s = %s   [%s]" % (prop, v.strip('"').strip(), ptext(path)))
                    continue
                toks = byte_tokens(v)
                lines.append("## %s  (%d bytes)   [%s]" % (prop, len(toks), ptext(path)))
                if len(toks) > 4096:
                    lines.append("BYTES: (wrapped, 32 bytes/line)")
                    for i in range(0, len(toks), 32):
                        lines.append("  " + " ".join(toks[i:i + 32]))
                else:
                    lines.append("BYTES: " + " ".join(toks))
                lines.append("DECODED:")
                lines.extend(decode(toks))
    with open(path_out, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(lines) + "\n")
    return lines


def main():
    ap = argparse.ArgumentParser(description="extract panel DSI command sequences from a dts")
    ap.add_argument("--dts", required=True)
    ap.add_argument("--outdir", required=True)
    ap.add_argument("--summary", required=True)
    args = ap.parse_args()

    with open(args.dts, "r", encoding="utf-8", errors="replace") as fh:
        text = fh.read()

    hits = collect(text)
    rows = []
    fam = {}
    for target in TARGETS:
        panel = hits.get(target)
        if panel is None:
            rows.append((target, "MISSING", "-", "-", "-", "-", "-", "-"))
            print("[MISS] %s" % target)
            continue
        order, groups = build(panel)
        out = os.path.join(args.outdir, "panel-%s-cmds.txt" % panel["label"])
        lines = write_txt(out, panel, order, groups)

        def total(prop):
            return sum(len(byte_tokens(v)) for path in order for p, v in groups[path] if p == prop)

        on_bytes = total("qcom,mdss-dsi-on-command")
        off_bytes = total("qcom,mdss-dsi-off-command")
        ts_bytes = total("qcom,mdss-dsi-timing-switch-command")
        nolp_bytes = total("qcom,mdss-dsi-nolp-command")
        n_on = sum(1 for path in order for p, v in groups[path] if p == "qcom,mdss-dsi-on-command")
        pid = first_of(groups, order, "mi,panel-id") or ""
        on1 = None
        for path in order:
            for p, v in groups[path]:
                if p == "qcom,mdss-dsi-on-command":
                    on1 = byte_tokens(v)
                    break
            if on1:
                break
        first16 = " ".join(on1[:16]) if on1 else "(none)"
        fam.setdefault(first16, []).append(panel["label"])
        rows.append((panel["label"], pid.replace("<", "").replace(">", "").strip(),
                     n_on, on_bytes, off_bytes, ts_bytes, nolp_bytes, first16))
        print("[OK] %-30s on=%d bytes off=%d ts=%d nolp=%d file=%s"
              % (panel["label"], on_bytes, off_bytes, ts_bytes, nolp_bytes, out))

    md = []
    md.append("# 03 · 面板 DSI 命令序列（cas / 小米10至尊版官方包）")
    md.append("")
    md.append("来源：`dts/cas-merged.dts`（dtc 反编译，37807 行）。由 `tools/panel_cmds.py` 生成，"
              "字节与 dts 原文逐字节一致。")
    md.append("")
    md.append("## vendor 私有命令数组格式")
    md.append("")
    md.append("```")
    md.append("<dtype> <last> <vc> <ack> <wait> <len_hi> <len_lo> <payload[len]> ...")
    md.append("```")
    md.append("")
    md.append("固定 7 字节头（Qualcomm `struct dsi_cmd_desc`），长度为 **16 位大端**："
              "`len = (len_hi << 8) | len_lo`，其后紧跟 `len` 个 payload 字节。")
    md.append("")
    md.append("| dtype | 含义 |")
    md.append("| --- | --- |")
    for k in (0x39, 0x15, 0x05, 0x29, 0x03, 0x13, 0x23):
        md.append("| 0x%02x | %s |" % (k, DTYPE_DESC[k]))
    md.append("")
    md.append("示例：`39 01 00 00 00 00 05 ff aa 55 a5 81` → DCS long write, last=1, len=5, "
              "payload=`ff aa 55 a5 81`。")
    md.append("")
    md.append("## 每面板统计")
    md.append("")
    md.append("| node | mi,panel-id | on 条数 | on 字节 | off 字节 | timing-switch 字节 | nolp 字节 |")
    md.append("| --- | --- | --- | --- | --- | --- | --- |")
    for r in rows:
        md.append("| %s | %s | %s | %s | %s | %s | %s |" % r[:7])
    md.append("")
    md.append("## on-command 前 16 字节分组（同族判定）")
    md.append("")
    for first16, names in fam.items():
        md.append("- `%s` → %s" % (first16, ", ".join(sorted(names))))
    md.append("")
    with open(args.summary, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(md) + "\n")
    print("[OK] summary -> %s" % args.summary)
    return 0


if __name__ == "__main__":
    sys.exit(main())
