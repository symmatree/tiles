#!/usr/bin/env python3
"""Build Helm charts from upstream CRD YAML listed in sources.yaml.

Third-party CRD YAML is never committed to this repo. This fetches it at build
time and emits one chart per source group under the output directory, ready for
`helm package` / `helm push` (see .github/workflows/publish-crd-charts.yaml).

The CRD documents are written to the chart's templates/, deliberately not to
crds/: Helm does not upgrade or delete anything in crds/, so a CRD placed there
could only ever be created once and would then silently age.
"""

import argparse
import pathlib
import sys
import time
import urllib.request

import yaml

# Some CRD schemas use a bare `=` key, which PyYAML maps to the (undocumented)
# 'value' tag and then refuses to construct. We only inspect these documents, so
# treat it as the plain scalar it is.
yaml.SafeLoader.add_constructor(
    "tag:yaml.org,2002:value", lambda loader, node: loader.construct_scalar(node)
)

HERE = pathlib.Path(__file__).resolve().parent

# Every chart is built from main and published under this one floating version;
# tf/nodes/k8s-bootstrap.tf tells content apart by a hash of its sources.yaml entry.
VERSION = "0.0.0-branch-main"


def fetch(url: str) -> bytes:
    for delay in (5, 15, None):
        try:
            with urllib.request.urlopen(url, timeout=60) as response:
                return response.read()
        except OSError as error:  # includes HTTPError and URLError
            if delay is None:
                raise
            print(f"{url}: {error}; retrying in {delay}s", file=sys.stderr)
            time.sleep(delay)


def check_all_crds(url: str, body: bytes) -> int:
    """Every document must be a CRD. Returns the document count.

    This is the load-bearing check: it is what catches an upstream file that has
    grown a Namespace or Deployment, a moved URL that now returns an HTML error
    body, or a ref that no longer exists. Installing any of those as a "CRD
    chart" would put unowned workloads into the cluster.
    """
    kinds = [doc.get("kind") for doc in yaml.safe_load_all(body) if doc]
    if not kinds:
        sys.exit(f"{url}: no YAML documents")
    unexpected = sorted({k for k in kinds if k != "CustomResourceDefinition"})
    if unexpected:
        sys.exit(f"{url}: expected only CustomResourceDefinition, got {unexpected}")
    return len(kinds)


def build_chart(chart: dict, out_root: pathlib.Path) -> None:
    name = chart["name"]
    ref = chart["ref"]
    chart_dir = out_root / name
    templates = chart_dir / "templates"
    templates.mkdir(parents=True, exist_ok=True)

    metadata = {
        "apiVersion": "v2",
        "name": name,
        "description": chart["description"],
        "type": "application",
        "version": VERSION,
        "appVersion": ref,
    }
    (chart_dir / "Chart.yaml").write_text(yaml.safe_dump(metadata, sort_keys=False))
    # Helm 4 requires the file to exist even when a chart takes no values.
    (chart_dir / "values.yaml").write_text("{}\n")

    total = 0
    for template in chart["urls"]:
        url = template.format(ref=ref)
        body = fetch(url)
        total += check_all_crds(url, body)
        (templates / pathlib.Path(url).name).write_bytes(body)

    print(f"{name} {VERSION} (appVersion {ref}): {total} CRDs")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--out",
        type=pathlib.Path,
        default=HERE.parents[1] / "build" / "crd-charts",
        help="directory to write chart directories into (default: build/crd-charts)",
    )
    parser.add_argument(
        "--sources",
        type=pathlib.Path,
        default=HERE / "sources.yaml",
        help="source manifest (default: sources.yaml next to this script)",
    )
    args = parser.parse_args()

    sources = yaml.safe_load(args.sources.read_text())
    args.out.mkdir(parents=True, exist_ok=True)
    for chart in sources["charts"]:
        build_chart(chart, args.out)


if __name__ == "__main__":
    main()
