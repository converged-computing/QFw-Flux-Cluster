#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
    cat <<EOF
Usage: $(basename "$0") [--jobs N] [--clean] [--skip-venv] [--container NAME]

Build and install a QFw + DEFw developer override inside the running cluster,
out of the shared mount. The cluster image's official installation remains
unchanged.

Everything lands on the shared mount, so every node sees the same install and
the tree being built is your own shared-dir/QFw checkout:

  source              \${QFW_BASE}/QFw
  python venv         \${QFW_BASE}/qfw-venv
  build tree          \${QFW_BASE}/qfw-build
  install tree        \${QFW_BASE}/qfw-install

Activate the result inside a container with:

  source \${QFW_PREFIX}/bin/qfw-activate --venv \${QFW_VENV}

Options:
  --jobs N          Parallel build jobs (default: nproc in the container)
  --clean           Remove the build and install trees first
  --skip-venv       Reuse the existing venv, skip all pip installs
  --container NAME  Container to build in (default: flux-lead)
  -h, --help        Show this help
EOF
}

JOBS=""
CLEAN=false
SKIP_VENV=false
CONTAINER=flux-lead

while [ "$#" -gt 0 ]; do
    case "$1" in
        --jobs)
            [ "$#" -ge 2 ] || { echo "--jobs requires a number" >&2; exit 2; }
            JOBS="$2"; shift 2 ;;
        --clean)   CLEAN=true; shift ;;
        --skip-venv) SKIP_VENV=true; shift ;;
        --container)
            [ "$#" -ge 2 ] || { echo "--container requires a name" >&2; exit 2; }
            CONTAINER="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

if ! docker ps --format '{{.Names}}' | grep -qx "${CONTAINER}"; then
    echo "Container ${CONTAINER} is not running. Start the cluster with ./do_startup.sh first." >&2
    exit 1
fi

# The image exports QRMI_VERSION so the bindings match the C ABI it ships.
# Older images predate that ENV, so fall back to the Dockerfile's pinned ARG.
QRMI_VERSION_HOST="$(sed -n 's/^ARG QRMI_VERSION=//p' "${SCRIPT_DIR}/Dockerfile" | head -1)"

# The host path behind the shared mount, so the preflight checks below can name
# the directory the user actually has to fix rather than the container path.
QFW_HOST_BASE="$(sed -n 's/^QFW_CONTAINER_BASE=//p' "${SCRIPT_DIR}/qfw-install.env" 2>/dev/null | head -1)"
[ -n "${QFW_HOST_BASE}" ] || QFW_HOST_BASE="shared-dir"

echo "Building QFw + DEFw inside ${CONTAINER}"

docker exec -i \
    -e QFW_VERSION_FALLBACK="${QRMI_VERSION_HOST}" \
    -e QFW_BUILD_JOBS_OVERRIDE="${JOBS}" \
    -e QFW_DO_CLEAN="${CLEAN}" \
    -e QFW_SKIP_VENV="${SKIP_VENV}" \
    -e QFW_HOST_BASE="${QFW_HOST_BASE}" \
    -e QFW_CONTAINER_NAME="${CONTAINER}" \
    "${CONTAINER}" bash -s <<'REMOTE'
set -euo pipefail

QFW_BASE="${QFW_BASE:-/workspace/qfw-container-base}"
QFW_SRC="${QFW_SRC:-${QFW_DEV_SRC:-${QFW_BASE}/QFw}}"
QFW_VENV="${QFW_VENV:-${QFW_DEV_VENV:-${QFW_BASE}/qfw-venv}}"
QFW_BUILD="${QFW_BUILD:-${QFW_DEV_BUILD:-${QFW_BASE}/qfw-build}}"
QFW_PREFIX="${QFW_PREFIX:-${QFW_DEV_PREFIX:-${QFW_BASE}/qfw-install}}"
QFW_HOST_BASE="${QFW_HOST_BASE:-shared-dir}"
QFW_CONTAINER_NAME="${QFW_CONTAINER_NAME:-flux-lead}"

jobs="${QFW_BUILD_JOBS_OVERRIDE:-}"
[ -n "${jobs}" ] || jobs="$(nproc)"

# Preflight. These conditions all used to surface as "No CMakeLists.txt",
# because a [ -f ] test is false whether a file is absent or merely unreadable.
# An unlabelled SELinux bind mount therefore reported a missing checkout, which
# sends you looking in the wrong place entirely.
if [ ! -d "${QFW_BASE}" ]; then
    echo "The shared mount ${QFW_BASE} does not exist in this container." >&2
    echo "Check QFW_CONTAINER_BASE in qfw-install.env, then re-run ./do_startup.sh." >&2
    exit 1
fi

if ! ls "${QFW_BASE}" >/dev/null 2>&1; then
    echo "The shared mount ${QFW_BASE} exists but its contents cannot be read." >&2
    echo "On an SELinux host this is the bind-mount label, not a missing checkout." >&2
    echo "Compare the host against the container:" >&2
    echo "    ls -l ${QFW_HOST_BASE}" >&2
    echo "    docker exec ${QFW_CONTAINER_NAME} ls -l ${QFW_BASE}" >&2
    echo "If the host can read it and the container cannot, relabel it:" >&2
    echo "    chcon -Rt container_file_t ${QFW_HOST_BASE}" >&2
    exit 1
fi

if [ ! -d "${QFW_SRC}" ]; then
    echo "No QFw checkout at ${QFW_SRC}." >&2
    echo "QFw is a separate repository, not a submodule of the cluster repo, so" >&2
    echo "clone it onto the shared mount from the host:" >&2
    echo "    git clone --recursive https://github.com/openQSE/QFw.git ${QFW_HOST_BASE}/QFw" >&2
    exit 1
fi

if [ ! -f "${QFW_SRC}/CMakeLists.txt" ]; then
    echo "No CMakeLists.txt in ${QFW_SRC}." >&2
    echo "This build needs a QFw checkout on the v0.1 release line or later." >&2
    echo "Check what the checkout is on with:" >&2
    echo "    git -C ${QFW_HOST_BASE}/QFw log --oneline -1" >&2
    exit 1
fi

if [ "${QFW_DO_CLEAN}" = "true" ]; then
    echo "== removing ${QFW_BUILD} and ${QFW_PREFIX}"
    rm -rf "${QFW_BUILD}" "${QFW_PREFIX}"
fi

if [ "${QFW_SKIP_VENV}" != "true" ]; then
    echo "== python venv: ${QFW_VENV}"
    [ -d "${QFW_VENV}" ] || python3 -m venv "${QFW_VENV}"
    # shellcheck disable=SC1091
    source "${QFW_VENV}/bin/activate"
    # The shim's QRMI/QDMI dependencies come from QFw's own shared pin files
    # (setup/qdmi-requirements.txt with setup/overrides.txt as --override),
    # the same files the image venv resolves at build time, so the two
    # installs stay in step by construction. The hardcoded iqm-qdmi/mqt-core
    # pins this replaces had drifted from QFw main (its qdmi-requirements.txt
    # asks for mqt-core 4.2.1). uv rather than pip because pip has no
    # --override; the image bakes uv into /usr/local/bin.
    if ! command -v uv >/dev/null 2>&1; then
        echo "No uv in this container; rebuild the cluster image first." >&2
        exit 1
    fi
    if [ ! -f "${QFW_SRC}/setup/qdmi-requirements.txt" ]; then
        echo "No QDMI requirements at ${QFW_SRC}/setup/qdmi-requirements.txt." >&2
        echo "Select a QFw checkout containing the shared QDMI requirements." >&2
        exit 1
    fi
    if [ ! -f "${QFW_SRC}/setup/overrides.txt" ]; then
        echo "No dependency overrides at ${QFW_SRC}/setup/overrides.txt." >&2
        echo "This file may be empty but must exist for do_qfw_build.sh to work." >&2
        exit 1
    fi
    uv pip install --python "${QFW_VENV}" --upgrade pip setuptools wheel

    # The C ABI in ${QRMI_PREFIX}/lib is built at image build time, so the
    # Python bindings are pinned to the same QRMI_VERSION the image exported.
    qrmi_pin="${QRMI_VERSION:-${QFW_VERSION_FALLBACK:-}}"
    if [ -n "${qrmi_pin}" ]; then
        echo "== qrmi bindings pinned to ${qrmi_pin}"
        qrmi_requirement="qrmi==${qrmi_pin}"
    else
        echo "No QRMI version pin available; installing unpinned qrmi" >&2
        qrmi_requirement="qrmi"
    fi
    pulser_requirements=
    if [ -f "${QFW_SRC}/setup/pulser-requirements.txt" ]; then
        pulser_requirements="-r ${QFW_SRC}/setup/pulser-requirements.txt"
    fi
    # shellcheck disable=SC2086
    uv pip install --python "${QFW_VENV}" \
        -r "${QFW_SRC}/setup/build-requirements.txt" \
        -r "${QFW_SRC}/setup/requirements.txt" \
        "${qrmi_requirement}" \
        -r "${QFW_SRC}/setup/qdmi-requirements.txt" \
        ${pulser_requirements} \
        --override "${QFW_SRC}/setup/overrides.txt"
else
    # shellcheck disable=SC1091
    source "${QFW_VENV}/bin/activate"
fi

# DEFw finds libfabric through pkg-config, and nothing in the image puts
# libfabric's .pc file on the search path. Without it DEFw builds a TCP-only
# transport, and a run that asks for DEFW_TRANSPORT=ofi carries on over tcp.
LIBFABRIC_PREFIX="${LIBFABRIC_PREFIX:-/opt/qfw/libfabric}"
export PKG_CONFIG_PATH="${LIBFABRIC_PREFIX}/lib/pkgconfig${PKG_CONFIG_PATH:+:${PKG_CONFIG_PATH}}"

echo "== cmake configure"
cmake -S "${QFW_SRC}" -B "${QFW_BUILD}" \
    -DCMAKE_BUILD_TYPE=RelWithDebInfo \
    -DCMAKE_INSTALL_PREFIX="${QFW_PREFIX}" \
    -DQFW_BUILD_BUNDLED_DEFW=ON

echo "== cmake build (-j ${jobs})"
cmake --build "${QFW_BUILD}" -j "${jobs}"

echo "== cmake install"
cmake --install "${QFW_BUILD}"

echo
echo "QFw installed to ${QFW_PREFIX}"
echo "Activate with: source ${QFW_PREFIX}/bin/qfw-activate --venv ${QFW_VENV}"
REMOTE
