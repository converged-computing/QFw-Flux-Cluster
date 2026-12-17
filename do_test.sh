#!/bin/bash
# Run the live-cluster tests inside flux-lead. Needs a started cluster
# (./do_startup.sh). Uses the mock QPM backend unless FLUX_QFW_BACKEND=defw
# is exported and the site service plane is up.
#
#   ./do_test.sh            cluster-level hybrid scheduling assertions
#   ./do_test.sh --plugins  also run flux-qfw's own t/ suite inside flux-lead
#                           (each test starts a nested single-broker instance)

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGINS=false
for arg in "$@"; do
    case "$arg" in
        --plugins) PLUGINS=true ;;
        -h|--help) sed -n 2,9p "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown argument: $arg" >&2; exit 1 ;;
    esac
done
docker ps --format '{{.Names}}' | grep -qx flux-lead || { echo "flux-lead is not running; ./do_startup.sh first" >&2; exit 1; }

echo "== cluster: hybrid scheduling against the live instance"
docker cp "${SCRIPT_DIR}/test_scripts/test_hybrid_live.sh" flux-lead:/tmp/test_hybrid_live.sh
docker exec -e FLUX_QFW_BACKEND="${FLUX_QFW_BACKEND:-mock}" flux-lead bash /tmp/test_hybrid_live.sh

if ${PLUGINS}; then
    echo "== flux-qfw: unit and integration tests (nested instances)"
    # the image has flux-qfw installed as a package, without its tests; use
    # the sibling checkout do_configure.sh detected, else clone
    src="$(sed -n 's/^FLUX_QFW_SOURCE=//p' "${SCRIPT_DIR}/qfw-install.env" 2>/dev/null | head -1)"
    docker exec flux-lead rm -rf /tmp/flux-qfw-src
    if [ -n "${src}" ] && [ -f "${src}/Makefile" ]; then
        docker cp "${src}" flux-lead:/tmp/flux-qfw-src
    else
        docker exec flux-lead git clone -q --depth=1 \
            https://github.com/converged-computing/flux-qfw.git /tmp/flux-qfw-src
    fi
    docker exec -w /tmp/flux-qfw-src flux-lead make test
fi
echo "do_test: all passed"
