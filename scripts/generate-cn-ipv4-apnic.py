#!/usr/bin/env python3
"""
Generate CN IPv4 CIDR list directly from official APNIC delegated statistics.
Eliminates any dependency on CC-BY-SA third-party route lists.

Usage:
  python3 scripts/generate-cn-ipv4-apnic.py
  python3 scripts/generate-cn-ipv4-apnic.py --input /path/to/delegated-apnic-latest --output Resources/split-net/data/cn-ipv4.txt
"""
from __future__ import annotations

import argparse
import ipaddress
import sys
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

APNIC_URL = "https://ftp.apnic.net/stats/apnic/delegated-apnic-latest"


def parse_apnic_cn_ipv4(lines: list[str]) -> list[ipaddress.IPv4Network]:
    nets: list[ipaddress.IPv4Network] = []
    for raw in lines:
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split("|")
        if len(parts) < 7:
            continue
        registry, cc, kind, start_ip, value, _date, status = parts[:7]
        if registry != "apnic" or cc != "CN" or kind != "ipv4":
            continue
        if status not in ("allocated", "assigned"):
            continue
        try:
            start = ipaddress.IPv4Address(start_ip)
            count = int(value)
        except ValueError:
            continue
        if count <= 0:
            continue
        end = ipaddress.IPv4Address(int(start) + count - 1)
        nets.extend(ipaddress.summarize_address_range(start, end))
    return list(ipaddress.collapse_addresses(nets))


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate cn-ipv4.txt from APNIC delegated stats.")
    parser.add_argument("--input", type=Path, help="Local delegated-apnic-latest file (optional; fetches APNIC URL if omitted)")
    parser.add_argument(
        "--output",
        type=Path,
        default=Path(__file__).resolve().parents[1] / "Resources/split-net/data/cn-ipv4.txt",
        help="Destination path for cn-ipv4.txt",
    )
    args = parser.parse_args()

    if args.input:
        text = args.input.read_text(encoding="utf-8")
    else:
        with urllib.request.urlopen(APNIC_URL, timeout=30) as resp:
            text = resp.read().decode("utf-8", errors="replace")

    networks = parse_apnic_cn_ipv4(text.splitlines())
    if not networks:
        print("Error: no CN IPv4 networks parsed from APNIC data.", file=sys.stderr)
        return 1

    args.output.parent.mkdir(parents=True, exist_ok=True)
    generated_at = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    header = [
        "# Generated from official APNIC delegated statistics (delegated-apnic-latest)",
        f"# Source: {APNIC_URL}",
        f"# Generated-At: {generated_at}",
        f"# Total-CIDRs: {len(networks)}",
    ]
    body = [str(net) for net in networks]
    args.output.write_text("\n".join(header + body) + "\n", encoding="utf-8")
    print(f"Wrote {len(networks)} CN IPv4 CIDRs to {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
