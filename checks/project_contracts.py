#!/usr/bin/env python3
"""Check repository contracts without building or launching the app."""
from pathlib import Path
import hashlib
import plistlib
import re

ROOT = Path(__file__).resolve().parents[1]
AX_LITERAL = re.compile(r'\.accessibilityIdentifier\(\s*"([A-Za-z][A-Za-z0-9_.-]*)"\s*\)')


def literal_identifiers(root: Path) -> set[str]:
    identifiers = set()
    for source in (root / "Sources/MacOptimizer").rglob("*.swift"):
        text = "\n".join(line for line in source.read_text().splitlines()
                         if not line.lstrip().startswith("//"))
        identifiers.update(AX_LITERAL.findall(text))
    return identifiers


def check(root: Path) -> dict[str, list[str]]:
    results = {"macOS minimum": [], "helper inputs": [], "UI identifiers": []}
    info = plistlib.loads((root / "Info.plist").read_bytes())
    package = (root / "Package.swift").read_text()
    match = re.search(r'\bplatforms\s*:\s*\[\s*\.macOS\(\.v(\d+(?:_\d+)*)\)', package)
    minimum = info.get("LSMinimumSystemVersion")
    swiftpm = match.group(1).replace("_", ".") if match else None
    if swiftpm and "." not in swiftpm:
        swiftpm += ".0"
    if not swiftpm or swiftpm != minimum:
        results["macOS minimum"].append(f"Info.plist={minimum}，Package.swift={swiftpm}")

    manifest = (root / "checks/helper-inputs.sha256").read_text().splitlines()
    for line in manifest:
        expected, path = line.split(maxsplit=1)
        file = root / path
        if not file.is_file() or hashlib.sha256(file.read_bytes()).hexdigest() != expected:
            results["helper inputs"].append(f"{path} 已缺失或变动，需验证后台授权与升级路径")

    expected = set((root / "checks/ax-identifiers.txt").read_text().split())
    results["UI identifiers"] = [
        f"{identifier} 的字面量声明已缺失或改名"
        for identifier in sorted(expected - literal_identifiers(root))
    ]
    return results


def main() -> int:
    results = check(ROOT)
    for name, errors in results.items():
        if errors:
            for error in errors:
                print(f"  ✗ {name} · {error}")
        else:
            print(f"  ✓ {name}")
    passed = sum(not errors for errors in results.values())
    print(f"project-contracts: {passed} 通过, {len(results)-passed} 失败")
    return 0 if passed == len(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
