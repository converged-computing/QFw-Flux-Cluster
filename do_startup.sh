#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/qfw-install.env"
COMPOSE=(docker compose --env-file "${ENV_FILE}")
DRY_RUN=false

usage() {
    cat <<EOF
Usage: $(basename "$0") [--dry-run]

Options:
  --dry-run   Print the compose startup sequence without running it
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [ ! -f "${ENV_FILE}" ]; then
    echo "Missing ${ENV_FILE}. Run ./do_configure.sh first." >&2
    exit 1
fi

wait_for_flux_ready() {
   while true; do
    if docker exec flux-lead flux resource list >/dev/null 2>&1 ; then
        echo "Flux ready!"
        break
    else
        echo "Waiting on Flux..."
        sleep 2
    fi
   done
}

qfw_container_base() {
    awk -F= '$1 == "QFW_CONTAINER_BASE" {
        print substr($0, index($0, "=") + 1)
    }' "${ENV_FILE}" | tail -n 1
}

if ${DRY_RUN}; then
    echo "Would run startup sequence:"
    printf '  %q' "${COMPOSE[@]}"
    printf ' %q %q\n' up -d
    echo "  wait for: flux resource list to succeed in flux-lead"
    echo "  ./tools/provision-qfw-cluster.sh"
    echo "  docker exec flux-lead flux resource list"
    exit 0
fi

set -xe

QFW_CONTAINER_BASE="$(qfw_container_base)"
if [[ "${QFW_CONTAINER_BASE}" != /* ]]; then
    echo "QFW_CONTAINER_BASE must be an absolute path in ${ENV_FILE}" >&2
    exit 1
fi
install -d -m 0755 "${QFW_CONTAINER_BASE}/home"

"${COMPOSE[@]}" up -d

wait_for_flux_ready

"${SCRIPT_DIR}/tools/provision-qfw-cluster.sh"

docker exec flux-lead flux resource list
