#!/usr/bin/env python3
"""Query OSV (Pub ecosystem) for every package in the SBOM.

Usage: python3 tool/cve_osv_scan.py [sbom.json] [out.json]
Defaults: docs/validation/sbom.spdx.json -> docs/investigation/cve-osv-results.json

This is a development-audit tool only; the SDK itself performs no
network access. An empty OSV response means no *known* advisories
for that name+version in the Pub ecosystem index — it is not proof
of absence of vulnerabilities (see
docs/investigation/cve-audit-2026-12-10.md for the full procedure).
"""

import json
import sys
import urllib.request

OSV_URL = "https://api.osv.dev/v1/query"


def query(name: str, version: str) -> dict:
    payload = json.dumps(
        {"package": {"name": name, "ecosystem": "Pub"}, "version": version}
    ).encode()
    req = urllib.request.Request(
        OSV_URL,
        data=payload,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=30) as resp:  # noqa: S310
        return json.loads(resp.read().decode())


def main() -> int:
    sbom_path = sys.argv[1] if len(sys.argv) > 1 else "docs/validation/sbom.spdx.json"
    out_path = (
        sys.argv[2]
        if len(sys.argv) > 2
        else "docs/investigation/cve-osv-results.json"
    )
    with open(sbom_path) as f:
        sbom = json.load(f)

    results = []
    errors = []
    for pkg in sbom["packages"]:
        name, version = pkg["name"], pkg["versionInfo"]
        if name.startswith("schnee_audio_"):
            continue
        try:
            resp = query(name, version)
            vulns = resp.get("vulns", [])
            results.append(
                {
                    "name": name,
                    "version": version,
                    "vulnerabilityCount": len(vulns),
                    "ids": [v.get("id") for v in vulns],
                }
            )
        except Exception as exc:  # noqa: BLE001 - record and continue
            errors.append({"name": name, "version": version, "error": str(exc)})

    total_vulns = sum(r["vulnerabilityCount"] for r in results)
    summary = {
        "queried": len(results),
        "errors": errors,
        "totalVulnerabilities": total_vulns,
        "results": results,
    }
    with open(out_path, "w") as f:
        json.dump(summary, f, indent=2)
    print(
        f"queried={len(results)} errors={len(errors)} "
        f"totalVulnerabilities={total_vulns} -> {out_path}"
    )
    return 0 if (total_vulns == 0 and not errors) else 1


if __name__ == "__main__":
    sys.exit(main())
