#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_BASE_DIR="./shared-dir"
DEFAULT_IMAGE_NAME="qfw-flux-cluster"
DEFAULT_IMAGE_TAG="noble"
DEFAULT_FLUX_BASE_IMAGE="fluxrm/flux-core:noble"
DEFAULT_QFW_BUILD_JOBS="4"
DEFAULT_QFW_REPOSITORY="https://github.com/openQSE/QFw.git"
# Pinned to the same commit the Slurm variant builds from (QFw main with the
# OpenTelemetry 1.46 fix, merged 2026-12-09); pass --qfw-ref to move it.
DEFAULT_QFW_REF="94256a27fd7244a5961b8abe29e33aae1a7ebe30"
DEFAULT_FLUX_SCHED_REPOSITORY="https://github.com/vsoch/flux-sched.git"
DEFAULT_FLUX_SCHED_REF="hold"

# A sibling flux-sched checkout (../flux-sched, e.g. the hold branch
# with local commits) is staged into the image the same way as flux-qfw.
DEFAULT_FLUX_SCHED_SOURCE=""
_candidate_flux_sched_source="${SCRIPT_DIR}/../flux-sched"
if [ -f "${_candidate_flux_sched_source}/CMakeLists.txt" ] && [ -d "${_candidate_flux_sched_source}/etc/modprobe" ]; then
    DEFAULT_FLUX_SCHED_SOURCE="$(python3 -c "import os,sys; print(os.path.realpath(sys.argv[1]))" "${_candidate_flux_sched_source}")"
fi
DEFAULT_FLUX_QFW_REPOSITORY="https://github.com/converged-computing/flux-qfw.git"
DEFAULT_FLUX_QFW_REF="main"

# Auto-detect a sibling flux-qfw checkout staged next to this repo so local
# development doesn't require cloning from GitHub before flux-qfw is public.
DEFAULT_FLUX_QFW_SOURCE=""
_candidate_flux_qfw_source="${SCRIPT_DIR}/../flux-qfw"
if [ -d "${_candidate_flux_qfw_source}" ] && [ -f "${_candidate_flux_qfw_source}/pyproject.toml" ]; then
    DEFAULT_FLUX_QFW_SOURCE="$(python3 -c "import os,sys; print(os.path.realpath(sys.argv[1]))" "${_candidate_flux_qfw_source}")"
fi
unset _candidate_flux_qfw_source

ENV_FILE="${SCRIPT_DIR}/qfw-install.env"
COMPOSE_ENV_FILE="${SCRIPT_DIR}/.env"

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --prefix PATH        Host workspace root to mount into the containers
                       Default: ${DEFAULT_BASE_DIR}
  --image NAME:TAG     Docker image repository and tag in one argument
  --image-name NAME    Docker image repository name
                       Default: ${DEFAULT_IMAGE_NAME}
  --image-tag TAG      Docker image tag
                       Default: ${DEFAULT_IMAGE_TAG}
  --flux-base-image IMAGE
                       Flux base image used at image build time
                       Default: ${DEFAULT_FLUX_BASE_IMAGE}
  --qfw-build-jobs N   Parallel build jobs for the image-contained QFw build
                       Default: ${DEFAULT_QFW_BUILD_JOBS}
  --qfw-repository URL QFw repository used for the official image install
                       Default: ${DEFAULT_QFW_REPOSITORY}
  --qfw-ref REF        QFw branch, tag, or commit used by the image build
                       Default: ${DEFAULT_QFW_REF}
  --flux-sched-repository URL
                       flux-sched repository cloned at image build time
                       Default: ${DEFAULT_FLUX_SCHED_REPOSITORY}
  --flux-sched-ref REF flux-sched branch, tag, or commit used by the image build
                       Default: ${DEFAULT_FLUX_SCHED_REF}
  --flux-sched-source PATH
                       Local flux-sched checkout staged into the docker build
                       context instead of cloning --flux-sched-repository
                       Default: (none; clone from --flux-sched-repository)
  --flux-qfw-repository URL
                       flux-qfw repository cloned at image build time
                       Default: ${DEFAULT_FLUX_QFW_REPOSITORY}
  --flux-qfw-ref REF   flux-qfw branch, tag, or commit used by the image build
                       Default: ${DEFAULT_FLUX_QFW_REF}
  --flux-qfw-source PATH
                       Local flux-qfw checkout staged into the docker build
                       context instead of cloning --flux-qfw-repository
                       Default: ../flux-qfw relative to this script, when that
                       directory exists and contains a pyproject.toml
                       (currently: ${DEFAULT_FLUX_QFW_SOURCE:-none})
  --dry-run            Print the resolved settings without creating anything
  -h, --help           Show this help text

This command prepares the mounted host workspace and writes the defaults used
by the helper scripts and docker compose into:
  ${ENV_FILE}

flux-sched and flux-qfw may not be published on GitHub yet. When
--flux-sched-source or --flux-qfw-source point at a local checkout,
./do_build.sh stages that checkout into vendor/ and the image build uses it
in place of cloning --flux-sched-repository / --flux-qfw-repository.

Release builds should pass matching flux-sched, flux-qfw, and QFw release
refs explicitly, for example:
  ./do_configure.sh --qfw-ref v0.1.0-rc.1 --flux-sched-ref v0.1.0-rc.1 \\
      --flux-qfw-ref v0.1.0-rc.1 --image ghcr.io/openqse/qfw-flux-cluster:v0.1.0-rc.1
EOF
}

BASE_DIR=""
IMAGE_NAME="${DEFAULT_IMAGE_NAME}"
IMAGE_TAG="${DEFAULT_IMAGE_TAG}"
FLUX_BASE_IMAGE="${DEFAULT_FLUX_BASE_IMAGE}"
QFW_BUILD_JOBS="${DEFAULT_QFW_BUILD_JOBS}"
QFW_REPOSITORY="${DEFAULT_QFW_REPOSITORY}"
QFW_REF="${DEFAULT_QFW_REF}"
FLUX_SCHED_REPOSITORY="${DEFAULT_FLUX_SCHED_REPOSITORY}"
FLUX_SCHED_REF="${DEFAULT_FLUX_SCHED_REF}"
FLUX_SCHED_SOURCE="${DEFAULT_FLUX_SCHED_SOURCE}"
FLUX_QFW_REPOSITORY="${DEFAULT_FLUX_QFW_REPOSITORY}"
FLUX_QFW_REF="${DEFAULT_FLUX_QFW_REF}"
FLUX_QFW_SOURCE="${DEFAULT_FLUX_QFW_SOURCE}"
DRY_RUN=false

while [ "$#" -gt 0 ]; do
    case "$1" in
        --prefix)
            BASE_DIR="${2:?missing value for --prefix}"
            shift 2
            ;;
        --image)
            IMAGE_SPEC="${2:?missing value for --image}"
            if [[ "${IMAGE_SPEC}" != *:* ]]; then
                echo "--image must look like NAME:TAG" >&2
                exit 1
            fi
            IMAGE_NAME="${IMAGE_SPEC%%:*}"
            IMAGE_TAG="${IMAGE_SPEC#*:}"
            shift 2
            ;;
        --image-name)
            IMAGE_NAME="${2:?missing value for --image-name}"
            shift 2
            ;;
        --image-tag)
            IMAGE_TAG="${2:?missing value for --image-tag}"
            shift 2
            ;;
        --flux-base-image)
            FLUX_BASE_IMAGE="${2:?missing value for --flux-base-image}"
            shift 2
            ;;
        --qfw-build-jobs)
            QFW_BUILD_JOBS="${2:?missing value for --qfw-build-jobs}"
            shift 2
            ;;
        --qfw-repository)
            QFW_REPOSITORY="${2:?missing value for --qfw-repository}"
            shift 2
            ;;
        --qfw-ref)
            QFW_REF="${2:?missing value for --qfw-ref}"
            shift 2
            ;;
        --flux-sched-repository)
            FLUX_SCHED_REPOSITORY="${2:?missing value for --flux-sched-repository}"
            shift 2
            ;;
        --flux-sched-ref)
            FLUX_SCHED_REF="${2:?missing value for --flux-sched-ref}"
            shift 2
            ;;
        --flux-sched-source)
            FLUX_SCHED_SOURCE="${2:?missing value for --flux-sched-source}"
            shift 2
            ;;
        --flux-qfw-repository)
            FLUX_QFW_REPOSITORY="${2:?missing value for --flux-qfw-repository}"
            shift 2
            ;;
        --flux-qfw-ref)
            FLUX_QFW_REF="${2:?missing value for --flux-qfw-ref}"
            shift 2
            ;;
        --flux-qfw-source)
            FLUX_QFW_SOURCE="${2:?missing value for --flux-qfw-source}"
            shift 2
            ;;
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

if [ -z "${BASE_DIR}" ]; then
    BASE_DIR="${DEFAULT_BASE_DIR}"
fi

BASE_DIR="$(python3 -c "import os,sys; print(os.path.realpath(sys.argv[1]))" "${BASE_DIR}")"

resolve_optional_path() {
    local value="$1"

    if [ -z "${value}" ]; then
        return
    fi
    python3 -c "import os,sys; print(os.path.realpath(sys.argv[1]))" "${value}"
}

FLUX_SCHED_SOURCE="$(resolve_optional_path "${FLUX_SCHED_SOURCE}")"
FLUX_QFW_SOURCE="$(resolve_optional_path "${FLUX_QFW_SOURCE}")"

validate_image_settings() {
    local image_name_pattern='^[a-z0-9]+([._-][a-z0-9]+)*(\/[a-z0-9]+([._-][a-z0-9]+)*)*$'

    if ! [[ "${IMAGE_NAME}" =~ ${image_name_pattern} ]]; then
        cat <<EOF >&2
Invalid IMAGE_NAME: ${IMAGE_NAME}

Docker image repository names must be lowercase and may contain path
components separated by '/', using only letters, digits, '.', '_' and '-'.

Examples:
  qfw-flux-env
  openqse/qfw-flux-env
EOF
        exit 1
    fi

    if [[ -z "${IMAGE_TAG}" ]]; then
        echo "IMAGE_TAG must not be empty." >&2
        exit 1
    fi
}

validate_qfw_build_jobs() {
    if ! [[ "${QFW_BUILD_JOBS}" =~ ^[1-9][0-9]*$ ]]; then
        echo "QFW_BUILD_JOBS must be a positive integer." >&2
        exit 1
    fi
}

print_settings() {
    echo "Resolved install settings:"
    echo "  ENV_FILE=${ENV_FILE}"
    echo "  COMPOSE_ENV_FILE=${COMPOSE_ENV_FILE}"
    echo "  IMAGE_NAME=${IMAGE_NAME}"
    echo "  IMAGE_TAG=${IMAGE_TAG}"
    echo "  FLUX_BASE_IMAGE=${FLUX_BASE_IMAGE}"
    echo "  QFW_BUILD_JOBS=${QFW_BUILD_JOBS}"
    echo "  QFW_REPOSITORY=${QFW_REPOSITORY}"
    echo "  QFW_REF=${QFW_REF}"
    echo "  FLUX_SCHED_REPOSITORY=${FLUX_SCHED_REPOSITORY}"
    echo "  FLUX_SCHED_REF=${FLUX_SCHED_REF}"
    echo "  FLUX_SCHED_SOURCE=${FLUX_SCHED_SOURCE}"
    echo "  FLUX_QFW_REPOSITORY=${FLUX_QFW_REPOSITORY}"
    echo "  FLUX_QFW_REF=${FLUX_QFW_REF}"
    echo "  FLUX_QFW_SOURCE=${FLUX_QFW_SOURCE}"
    echo "  QFW_CONTAINER_BASE=${BASE_DIR}"
}

validate_image_settings
validate_qfw_build_jobs

if ${DRY_RUN}; then
    print_settings
    cat <<EOF

Dry run only. No directories were created and ${ENV_FILE} was not written.
EOF
    exit 0
fi

mkdir -p "${BASE_DIR}"

cat > "${ENV_FILE}" <<EOF
FLUX_BASE_IMAGE=${FLUX_BASE_IMAGE}
QFW_BUILD_JOBS=${QFW_BUILD_JOBS}
QFW_REPOSITORY=${QFW_REPOSITORY}
QFW_REF=${QFW_REF}
FLUX_SCHED_REPOSITORY=${FLUX_SCHED_REPOSITORY}
FLUX_SCHED_REF=${FLUX_SCHED_REF}
FLUX_SCHED_SOURCE=${FLUX_SCHED_SOURCE}
FLUX_QFW_REPOSITORY=${FLUX_QFW_REPOSITORY}
FLUX_QFW_REF=${FLUX_QFW_REF}
FLUX_QFW_SOURCE=${FLUX_QFW_SOURCE}
IMAGE_NAME=${IMAGE_NAME}
IMAGE_TAG=${IMAGE_TAG}
QFW_CONTAINER_BASE=${BASE_DIR}
EOF

cp "${ENV_FILE}" "${COMPOSE_ENV_FILE}"

echo "Prepared host workspace at: ${BASE_DIR}"
echo "Wrote helper defaults to: ${ENV_FILE}"
echo "Wrote compose defaults to: ${COMPOSE_ENV_FILE}"
echo "  IMAGE_NAME=${IMAGE_NAME}"
echo "  IMAGE_TAG=${IMAGE_TAG}"
echo "  FLUX_BASE_IMAGE=${FLUX_BASE_IMAGE}"
echo "  QFW_BUILD_JOBS=${QFW_BUILD_JOBS}"
echo "  QFW_REPOSITORY=${QFW_REPOSITORY}"
echo "  QFW_REF=${QFW_REF}"
echo "  FLUX_SCHED_REPOSITORY=${FLUX_SCHED_REPOSITORY}"
echo "  FLUX_SCHED_REF=${FLUX_SCHED_REF}"
echo "  FLUX_SCHED_SOURCE=${FLUX_SCHED_SOURCE}"
echo "  FLUX_QFW_REPOSITORY=${FLUX_QFW_REPOSITORY}"
echo "  FLUX_QFW_REF=${FLUX_QFW_REF}"
echo "  FLUX_QFW_SOURCE=${FLUX_QFW_SOURCE}"
echo "  QFW_CONTAINER_BASE=${BASE_DIR}"
echo "Optional QFw development directories are created only when needed."
