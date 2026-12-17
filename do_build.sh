#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/qfw-install.env"

usage() {
    cat <<EOF
Usage: $(basename "$0") [--dry-run] [--force] [--no-cache]

Build the configured container image. If ${ENV_FILE} does not exist yet,
run ./do_configure.sh first with its default settings.

Options:
  --dry-run   Print the install/bootstrap and docker build steps without running them
  --force     Stop and remove the current compose stack, then rebuild with --no-cache
  --no-cache  Rebuild every image layer without removing containers or named volumes
EOF
}

DRY_RUN=false
FORCE=false
NO_CACHE=false

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        --force)
            FORCE=true
            NO_CACHE=true
            shift
            ;;
        --no-cache)
            NO_CACHE=true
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
    if ${DRY_RUN}; then
        echo "Would run:"
        echo "  ./do_configure.sh"
    else
        echo "Missing ${ENV_FILE}. Running ./do_configure.sh with defaults."
        "${SCRIPT_DIR}/do_configure.sh"
    fi
fi

if ${FORCE}; then
    if ${DRY_RUN}; then
        echo "Would run:"
        echo "  ./do_stop.sh delete"
    else
        "${SCRIPT_DIR}/do_stop.sh" delete
    fi
fi

VENDOR_DIR="${SCRIPT_DIR}/vendor"

# Stage local flux-sched / flux-qfw checkouts into the docker build context.
# The Dockerfile COPYs vendor/ into the image build and prefers a staged tree
# over cloning, since both projects may not be published on GitHub yet.
stage_source() {
    local src="$1"
    local dest="$2"
    shift 2
    local excludes=("$@")

    if [ -z "${src}" ]; then
        return
    fi

    if [ ! -d "${src}" ]; then
        echo "Configured source path does not exist: ${src}" >&2
        exit 1
    fi

    mkdir -p "${dest}"

    if command -v rsync >/dev/null 2>&1; then
        local rsync_excludes=()
        local exclude
        for exclude in "${excludes[@]}"; do
            rsync_excludes+=(--exclude "${exclude}")
        done
        rsync -a "${rsync_excludes[@]}" "${src}/" "${dest}/"
    else
        local tar_excludes=()
        for exclude in "${excludes[@]}"; do
            tar_excludes+=(--exclude "${exclude}")
        done
        tar -C "${src}" "${tar_excludes[@]}" -cf - . | tar -C "${dest}" -xf -
    fi

    echo "Staged ${src} -> ${dest}"
}

stage_vendor_sources() {
    rm -rf "${VENDOR_DIR}/flux-sched" "${VENDOR_DIR}/flux-qfw"
    mkdir -p "${VENDOR_DIR}"
    touch "${VENDOR_DIR}/.gitkeep"

    if [ -n "${FLUX_SCHED_SOURCE:-}" ]; then
        stage_source "${FLUX_SCHED_SOURCE}" "${VENDOR_DIR}/flux-sched" \
            build .git __pycache__
    fi

    if [ -n "${FLUX_QFW_SOURCE:-}" ]; then
        stage_source "${FLUX_QFW_SOURCE}" "${VENDOR_DIR}/flux-qfw" \
            .git build dist __pycache__ '*.egg-info'
    fi
}

if ${DRY_RUN}; then
    if [ -f "${ENV_FILE}" ]; then
        set -a
        source "${ENV_FILE}"
        set +a
        QFW_BUILD_JOBS="${QFW_BUILD_JOBS:-4}"
        QFW_REPOSITORY="${QFW_REPOSITORY:-https://github.com/openQSE/QFw.git}"
        QFW_REF="${QFW_REF:-main}"
        FLUX_SCHED_REPOSITORY="${FLUX_SCHED_REPOSITORY:-https://github.com/vsoch/flux-sched.git}"
        FLUX_SCHED_REF="${FLUX_SCHED_REF:-add-hold}"
        FLUX_SCHED_SOURCE="${FLUX_SCHED_SOURCE:-}"
        FLUX_QFW_REPOSITORY="${FLUX_QFW_REPOSITORY:-https://github.com/converged-computing/flux-qfw.git}"
        FLUX_QFW_REF="${FLUX_QFW_REF:-main}"
        FLUX_QFW_SOURCE="${FLUX_QFW_SOURCE:-}"

        if [ -n "${FLUX_SCHED_SOURCE}" ]; then
            echo "Would stage flux-sched from ${FLUX_SCHED_SOURCE} -> ${VENDOR_DIR}/flux-sched"
        else
            echo "Would clone flux-sched from ${FLUX_SCHED_REPOSITORY} (ref ${FLUX_SCHED_REF})"
        fi
        if [ -n "${FLUX_QFW_SOURCE}" ]; then
            echo "Would stage flux-qfw from ${FLUX_QFW_SOURCE} -> ${VENDOR_DIR}/flux-qfw"
        else
            echo "Would clone flux-qfw from ${FLUX_QFW_REPOSITORY} (ref ${FLUX_QFW_REF})"
        fi

        echo "Would run:"
        if ${NO_CACHE}; then
            echo "  docker build \\"
            echo "    --no-cache \\"
        else
            echo "  docker build \\"
        fi
        echo "    -t ${IMAGE_NAME}:${IMAGE_TAG} \\"
        echo "    --build-arg FLUX_BASE_IMAGE=${FLUX_BASE_IMAGE} \\"
        echo "    --build-arg QFW_BUILD_JOBS=${QFW_BUILD_JOBS} \\"
        echo "    --build-arg QFW_REPOSITORY=${QFW_REPOSITORY} \\"
        echo "    --build-arg QFW_REF=${QFW_REF} \\"
        echo "    --build-arg FLUX_SCHED_REPOSITORY=${FLUX_SCHED_REPOSITORY} \\"
        echo "    --build-arg FLUX_SCHED_REF=${FLUX_SCHED_REF} \\"
        echo "    --build-arg FLUX_QFW_REPOSITORY=${FLUX_QFW_REPOSITORY} \\"
        echo "    --build-arg FLUX_QFW_REF=${FLUX_QFW_REF} \\"
        echo "    ${SCRIPT_DIR}"
    else
        cat <<EOF
Dry run only. ${ENV_FILE} does not exist yet, so the final image values would
come from ./do_configure.sh defaults unless you create the file first.
EOF
    fi
    exit 0
fi

set -a
source "${ENV_FILE}"
set +a

QFW_BUILD_JOBS="${QFW_BUILD_JOBS:-4}"
QFW_REPOSITORY="${QFW_REPOSITORY:-https://github.com/openQSE/QFw.git}"
QFW_REF="${QFW_REF:-main}"
FLUX_SCHED_REPOSITORY="${FLUX_SCHED_REPOSITORY:-https://github.com/vsoch/flux-sched.git}"
FLUX_SCHED_REF="${FLUX_SCHED_REF:-add-hold}"
FLUX_SCHED_SOURCE="${FLUX_SCHED_SOURCE:-}"
FLUX_QFW_REPOSITORY="${FLUX_QFW_REPOSITORY:-https://github.com/converged-computing/flux-qfw.git}"
FLUX_QFW_REF="${FLUX_QFW_REF:-main}"
FLUX_QFW_SOURCE="${FLUX_QFW_SOURCE:-}"

stage_vendor_sources

resolve_remote_ref() {
    local repository="$1"
    local ref="$2"
    local revision

    if [[ "${ref}" =~ ^[0-9a-fA-F]{40}$ ]]; then
        printf '%s\n' "${ref}"
        return
    fi
    revision="$(git ls-remote "${repository}" "refs/tags/${ref}^{}" |
        awk 'NR == 1 { print $1 }')"
    if [ -n "${revision}" ]; then
        printf '%s\n' "${revision}"
        return
    fi
    if [[ "${ref}" == refs/tags/* ]]; then
        revision="$(git ls-remote "${repository}" "${ref}^{}" |
            awk 'NR == 1 { print $1 }')"
        if [ -n "${revision}" ]; then
            printf '%s\n' "${revision}"
            return
        fi
    fi
    revision="$(git ls-remote "${repository}" "${ref}" |
        awk 'NR == 1 { print $1 }')"
    if [ -z "${revision}" ]; then
        echo "Unable to resolve ${ref} from ${repository}" >&2
        exit 1
    fi
    printf '%s\n' "${revision}"
}

QFW_SOURCE_REVISION="$(resolve_remote_ref "${QFW_REPOSITORY}" "${QFW_REF}")"

echo "Building ${IMAGE_NAME}:${IMAGE_TAG} with FLUX_BASE_IMAGE=${FLUX_BASE_IMAGE}"
echo "Building image-contained QFw with QFW_BUILD_JOBS=${QFW_BUILD_JOBS}"
echo "Using QFw ${QFW_REF} from ${QFW_REPOSITORY}"
echo "Resolved QFw revision ${QFW_SOURCE_REVISION}"
if [ -n "${FLUX_SCHED_SOURCE}" ]; then
    echo "Using flux-sched staged from ${FLUX_SCHED_SOURCE}"
else
    echo "Using flux-sched ${FLUX_SCHED_REF} from ${FLUX_SCHED_REPOSITORY}"
fi
if [ -n "${FLUX_QFW_SOURCE}" ]; then
    echo "Using flux-qfw staged from ${FLUX_QFW_SOURCE}"
else
    echo "Using flux-qfw ${FLUX_QFW_REF} from ${FLUX_QFW_REPOSITORY}"
fi

if ${NO_CACHE}; then
    docker build \
        --no-cache \
        -t "${IMAGE_NAME}:${IMAGE_TAG}" \
        --build-arg "FLUX_BASE_IMAGE=${FLUX_BASE_IMAGE}" \
        --build-arg "QFW_BUILD_JOBS=${QFW_BUILD_JOBS}" \
        --build-arg "QFW_REPOSITORY=${QFW_REPOSITORY}" \
        --build-arg "QFW_REF=${QFW_REF}" \
        --build-arg "QFW_SOURCE_REVISION=${QFW_SOURCE_REVISION}" \
        --build-arg "FLUX_SCHED_REPOSITORY=${FLUX_SCHED_REPOSITORY}" \
        --build-arg "FLUX_SCHED_REF=${FLUX_SCHED_REF}" \
        --build-arg "FLUX_QFW_REPOSITORY=${FLUX_QFW_REPOSITORY}" \
        --build-arg "FLUX_QFW_REF=${FLUX_QFW_REF}" \
        "${SCRIPT_DIR}"
else
    docker build \
        -t "${IMAGE_NAME}:${IMAGE_TAG}" \
        --build-arg "FLUX_BASE_IMAGE=${FLUX_BASE_IMAGE}" \
        --build-arg "QFW_BUILD_JOBS=${QFW_BUILD_JOBS}" \
        --build-arg "QFW_REPOSITORY=${QFW_REPOSITORY}" \
        --build-arg "QFW_REF=${QFW_REF}" \
        --build-arg "QFW_SOURCE_REVISION=${QFW_SOURCE_REVISION}" \
        --build-arg "FLUX_SCHED_REPOSITORY=${FLUX_SCHED_REPOSITORY}" \
        --build-arg "FLUX_SCHED_REF=${FLUX_SCHED_REF}" \
        --build-arg "FLUX_QFW_REPOSITORY=${FLUX_QFW_REPOSITORY}" \
        --build-arg "FLUX_QFW_REF=${FLUX_QFW_REF}" \
        "${SCRIPT_DIR}"
fi
