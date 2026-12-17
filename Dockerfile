ARG FLUX_BASE_IMAGE=fluxrm/flux-core:noble
FROM ${FLUX_BASE_IMAGE}

LABEL org.opencontainers.image.source="https://github.com/openQSE/QFw-Flux-Cluster" \
      org.opencontainers.image.title="qfw-flux-cluster" \
      org.opencontainers.image.description="QFw development cluster on Flux Framework (Ubuntu noble)" \
      org.label-schema.docker.cmd="docker compose up -d"

# The fluxrm images end as the unprivileged `fluxuser` with an entrypoint
# that runs munged and `flux start /bin/bash`. This image installs system
# software and runs its own multi-container system instance, so switch back
# to root for the whole build and replace the entrypoint at the end.
USER root
WORKDIR /root
ENV DEBIAN_FRONTEND=noninteractive

# flux-core is already installed under /usr by the base image (configured
# with --prefix=/usr --sysconfdir=/etc --localstatedir=/var), so broker
# config lives in /etc/flux and state in /var/lib/flux. flux-sched is built
# below from a fork branch, because hybrid jobs need its coschedule queue
# policy. Everything else adds the QFw stack, the
# same set the Slurm variant builds on Rocky, using the Ubuntu package names.
RUN set -ex \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
       autoconf \
       automake \
       bison \
       bzip2 \
       ca-certificates \
       cmake \
       curl \
       diffutils \
       environment-modules \
       file \
       findutils \
       flex \
       g++ \
       gcc \
       gfortran \
       git \
       gnupg \
       gzip \
       hwloc \
       iproute2 \
       less \
       libbz2-dev \
       libcurl4-openssl-dev \
       libevent-dev \
       libexpat1-dev \
       libffi-dev \
       libgdbm-dev \
       libhwloc-dev \
       libboost-dev \
       libboost-graph-dev \
       libjansson-dev \
       liblzma-dev \
       libncurses-dev \
       libopenblas-dev \
       libpmix-dev \
       libreadline-dev \
       libsqlite3-dev \
       libssl-dev \
       libtool \
       libyaml-cpp-dev \
       libedit-dev \
       libuuid1 \
       m4 \
       make \
       ninja-build \
       nlohmann-json3-dev \
       openssh-client \
       openssh-server \
       openssl \
       patch \
       perl \
       pkg-config \
       procps \
       psmisc \
       python3 \
       python3-dev \
       python3-pip \
       python3-venv \
       python3-yaml \
       python3-jsonschema \
       jq \
       rsync \
       swig \
       tar \
       uuid-dev \
       vim \
       wget \
       xz-utils \
       zlib1g-dev \
    && rm -rf /var/lib/apt/lists/*

# ----------------------------------------------------------------------
# Fluxion (flux-sched) from the fork branch that carries the hold RPC and
# the coschedule queue policy (branch hold, rebased on current master;
# coschedule is the older cut on v0.53.0), and flux-qfw,
# the CLI and job shell plugins that put QFw QPMs into Fluxion's graph. The
# device vertices are plain JGF written by flux-qfw, so the graph itself
# needs nothing from the fork. Either may come from a
# local checkout staged by do_build.sh under vendor/ (for work that is not
# on GitHub yet); otherwise it is cloned.
#
# sysconfdir must be /etc: flux-sched drops its modprobe definition there,
# which is what makes Fluxion replace sched-simple at broker start.
# ----------------------------------------------------------------------
ARG FLUX_SCHED_REPOSITORY=https://github.com/vsoch/flux-sched.git
ARG FLUX_SCHED_REF=hold
# flux-sched reads its version from flux-sched.ver, or else runs git describe
# in the directory cmake starts from, which is not the source tree. So we
# always write flux-sched.ver. It comes from git describe inside the source
# when there is a .git, and from this value when there is not.
ARG FLUX_SCHED_VERSION=0.53.0
ARG FLUX_QFW_REPOSITORY=https://github.com/converged-computing/flux-qfw.git
ARG FLUX_QFW_REF=main
COPY vendor /tmp/vendor
RUN set -ex \
    && if [ -f /tmp/vendor/flux-sched/CMakeLists.txt ]; then \
         mv /tmp/vendor/flux-sched /tmp/flux-sched; \
       else \
         git clone --branch "${FLUX_SCHED_REF}" "${FLUX_SCHED_REPOSITORY}" /tmp/flux-sched; \
       fi \
    && if [ -d /tmp/flux-sched/.git ]; then \
         git -C /tmp/flux-sched describe --always | sed 's/^v//' > /tmp/flux-sched/flux-sched.ver; \
       elif [ ! -f /tmp/flux-sched/flux-sched.ver ]; then \
         echo "${FLUX_SCHED_VERSION}" > /tmp/flux-sched/flux-sched.ver; \
       fi \
    && cat /tmp/flux-sched/flux-sched.ver \
    && cmake -S /tmp/flux-sched -B /tmp/flux-sched/build -G Ninja \
        -DCMAKE_BUILD_TYPE=RelWithDebInfo \
        -DCMAKE_INSTALL_PREFIX=/usr \
        -DCMAKE_INSTALL_SYSCONFDIR=/etc \
        -DCMAKE_INSTALL_LOCALSTATEDIR=/var \
    && ninja -C /tmp/flux-sched/build \
    && ninja -C /tmp/flux-sched/build install \
    && rm -rf /tmp/flux-sched \
    && test -f /usr/lib/flux/modules/sched-fluxion-qmanager.so \
    && test -f /etc/flux/modprobe/modprobe.d/fluxion.toml \
    && test -f /usr/lib/flux/modules/sched-fluxion-resource.so

RUN set -ex \
    && if [ -f /tmp/vendor/flux-qfw/pyproject.toml ]; then \
         mv /tmp/vendor/flux-qfw /tmp/flux-qfw; \
       else \
         git clone --depth=1 --branch "${FLUX_QFW_REF}" "${FLUX_QFW_REPOSITORY}" /tmp/flux-qfw; \
       fi \
    && python3 -m pip install --break-system-packages /tmp/flux-qfw \
    && install -d -m 0755 /etc/flux/cli/plugins \
    && install -m 0644 /tmp/flux-qfw/cli-plugins/qfw.py /etc/flux/cli/plugins/qfw.py \
    && rm -rf /tmp/flux-qfw /tmp/vendor \
    && flux-qfw --help >/dev/null \
    && python3 -c 'import flux_qfw.cli_plugin'

ARG LIBFABRIC_REF=v2.3.1
ARG LIBFABRIC_PREFIX=/opt/qfw/libfabric
ARG OMPI_VERSION=5.0.9
ARG OMPI_PREFIX=/opt/qfw/openmpi
ARG OSU_OMB_VERSION=7.5.2
ARG OSU_OMB_PREFIX=/opt/qfw/osu-micro-benchmarks
ARG FLUX_PMIX_REF=v0.7.1

RUN set -ex \
    && git clone https://github.com/ofiwg/libfabric.git /tmp/libfabric \
    && cd /tmp/libfabric \
    && git checkout "${LIBFABRIC_REF}" \
    && ./autogen.sh \
    && ./configure --prefix="${LIBFABRIC_PREFIX}" \
    && make -j"$(nproc)" all \
    && make install \
    && rm -rf /tmp/libfabric

# Open MPI 5 with its bundled PRRTE. There is no --with-slurm here; PRTE's
# DVM is launched over ssh (the path QFw's local allocation mode already uses)
# and MPI jobs started with `flux run` bootstrap through PMIx, which the
# flux-pmix shell plugin below provides.
#
# PMIx, hwloc, and libevent come from Ubuntu (external) rather than Open
# MPI's bundled copies. flux-pmix links against Ubuntu's libpmix, and the
# image-wide LD_LIBRARY_PATH puts ${OMPI_PREFIX}/lib first, so a bundled
# libpmix.so.2 there would shadow the one flux-pmix was built against. One
# PMIx for both sides is what flux-pmix's own CI images do as well.
#
# The release tarball, not a git checkout: a checkout has no pre-built man
# pages and its docs target needs Sphinx, which fails the build here.
RUN set -ex \
    && export PKG_CONFIG_PATH="${LIBFABRIC_PREFIX}/lib/pkgconfig:${PKG_CONFIG_PATH}" \
    && export CPPFLAGS="-I${LIBFABRIC_PREFIX}/include ${CPPFLAGS}" \
    && export LDFLAGS="-L${LIBFABRIC_PREFIX}/lib ${LDFLAGS}" \
    && ( curl -fsSL -o /tmp/openmpi.tar.bz2 \
           "https://download.open-mpi.org/release/open-mpi/v${OMPI_VERSION%.*}/openmpi-${OMPI_VERSION}.tar.bz2" \
         || curl -fsSL -o /tmp/openmpi.tar.bz2 \
           "https://github.com/open-mpi/ompi/releases/download/v${OMPI_VERSION}/openmpi-${OMPI_VERSION}.tar.bz2" ) \
    && mkdir -p /tmp/ompi \
    && tar --no-same-owner -xjf /tmp/openmpi.tar.bz2 -C /tmp/ompi --strip-components=1 \
    && rm -f /tmp/openmpi.tar.bz2 \
    && cd /tmp/ompi \
    && ./configure --prefix="${OMPI_PREFIX}" --with-libfabric="${LIBFABRIC_PREFIX}" \
        --with-pmix=external --with-hwloc=external --with-libevent=external \
        --with-prrte=internal \
    && make -j"$(nproc)" all \
    && make install \
    && rm -rf /tmp/ompi

# flux-pmix: the Flux shell plugin that serves PMIx to Open MPI 5 processes
# launched with `flux run -o pmi=pmix`. It must install into the same prefix
# as flux-core (/usr in the fluxrm images) so the shell finds it on its
# default plugin path. Built against Ubuntu's OpenPMIx (libpmix-dev); PMIx
# is wire-compatible across versions, so Open MPI's bundled client can talk
# to it.
RUN set -ex \
    && git clone --depth=1 --branch "${FLUX_PMIX_REF}" \
        https://github.com/flux-framework/flux-pmix.git /tmp/flux-pmix \
    && cd /tmp/flux-pmix \
    && ./autogen.sh \
    && ./configure --prefix=/usr \
    && make -j"$(nproc)" \
    && make install \
    && rm -rf /tmp/flux-pmix \
    && find /usr/lib/flux -name 'pmix*.so' | grep -q .

RUN set -ex \
    && export PATH="${OMPI_PREFIX}/bin:${PATH}" \
    && export LD_LIBRARY_PATH="${OMPI_PREFIX}/lib:${LIBFABRIC_PREFIX}/lib:${LD_LIBRARY_PATH}" \
    && cd /tmp \
    && curl -L -o osu-micro-benchmarks-${OSU_OMB_VERSION}.tar.gz \
        https://mvapich.cse.ohio-state.edu/download/mvapich/osu-micro-benchmarks-${OSU_OMB_VERSION}.tar.gz \
    && tar --no-same-owner -xzf osu-micro-benchmarks-${OSU_OMB_VERSION}.tar.gz \
    && cd osu-micro-benchmarks-${OSU_OMB_VERSION} \
    && ./configure CC=mpicc CXX=mpicxx --prefix="${OSU_OMB_PREFIX}" \
    && make -j"$(nproc)" all \
    && make install \
    && rm -rf /tmp/osu-micro-benchmarks-${OSU_OMB_VERSION} /tmp/osu-micro-benchmarks-${OSU_OMB_VERSION}.tar.gz

ARG QFW_BUILD_JOBS=4

# The image contains a complete release installation. A checkout mounted under
# QFW_BASE remains an optional developer override built by do_qfw_build.sh.
#
# QFW_REF is pinned to the same commit the Slurm variant builds from (QFw main
# with the OpenTelemetry 1.46 fix, merged 2026-12-09) rather than floating on
# main, so a rebuild is reproducible and moves deliberately.
ARG QFW_REPOSITORY=https://github.com/openQSE/QFw.git
ARG QFW_REF=94256a27fd7244a5961b8abe29e33aae1a7ebe30
ARG QFW_DEFW_REPOSITORY=
ARG QFW_IMAGE_SOURCE=/tmp/qfw-source
ARG QFW_IMAGE_BUILD=/tmp/qfw-build
ARG QFW_IMAGE_PREFIX=/opt/openqse/qfw
ARG QFW_IMAGE_VENV=/opt/openqse/qfw-venv
ARG NWQSIM_PREFIX=/opt/openqse/nwqsim
ARG TNQVM_PREFIX=/opt/openqse/tnqvm
ARG SIMULATOR_WORK_ROOT=/tmp/qfw-simulator-build

ENV QFW_BASE=/workspace/qfw-container-base \
    QFW_BUILD_JOBS=${QFW_BUILD_JOBS}

ENV PATH=${OMPI_PREFIX}/bin:${LIBFABRIC_PREFIX}/bin:${PATH}

ENV LD_LIBRARY_PATH=${OMPI_PREFIX}/lib:${LIBFABRIC_PREFIX}/lib

# ----------------------------------------------------------------------
# QRMI / QDMI shim dependencies
#
# Lower-level interface libraries the QFw front-end shim will route to.
# ----------------------------------------------------------------------

ARG RUST_VERSION=1.91.0
ENV CARGO_HOME=/opt/qfw/rust/cargo \
    RUSTUP_HOME=/opt/qfw/rust/rustup
RUN set -ex \
    && mkdir -p "${CARGO_HOME}" "${RUSTUP_HOME}" \
    && curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
        | sh -s -- -y --no-modify-path --profile minimal \
            --default-toolchain "${RUST_VERSION}" \
    && chmod -R a+rwX /opt/qfw/rust
ENV PATH=${CARGO_HOME}/bin:${PATH}

# QRMI: build the C library (libqrmi.so + qrmi.h) from source, then install
# the matching Python bindings from PyPI. A single QRMI_VERSION drives both,
# so the C ABI loaded by C/C++ shim consumers matches the bindings loaded
# into the QFw venv.
#
# The Slurm variant also built QRMI's SPANK plugin from
# qiskit-community/spank-plugins. SPANK is a Slurm plugin interface, so it
# has no place here. See the Slurm variant's Dockerfile for the full QRMI
# version history. 0.26.0 (in step with the Slurm variant) carries two fixes
# reported from this project: S3 settings resolve into a struct field at
# construction, so concurrent reservations no longer read another user's key
# pair from process-wide variables (qrmi#288), and the health field is
# nullable with is_accessible() back on the vendor's own method, closing the
# flat-response trap against the ORNL q20 (qrmi#287). QFw still never calls
# is_accessible() itself.
#
# NOTE: upstream changed tag convention around the 0.14 release from
# "vX.Y.Z" to "X.Y.Z" (no leading v). Use the unprefixed form for any
# release >= 0.14.0; older releases need the "v" prefix.
ARG QRMI_REPO=https://github.com/qiskit-community/qrmi.git
ARG QRMI_VERSION=0.26.0
ARG QRMI_PREFIX=/opt/qfw/qrmi
RUN set -ex \
    && git clone --depth=1 --branch "${QRMI_VERSION}" "${QRMI_REPO}" /tmp/qrmi \
    && cd /tmp/qrmi \
    && cargo build --locked --release --lib \
    && mkdir -p "${QRMI_PREFIX}/lib" "${QRMI_PREFIX}/include" \
    && cp target/release/libqrmi.so "${QRMI_PREFIX}/lib/" \
    && (cp target/release/libqrmi.a "${QRMI_PREFIX}/lib/" 2>/dev/null || true) \
    && cp qrmi.h "${QRMI_PREFIX}/include/" \
    && rm -rf /tmp/qrmi

# Obtain QFw solely as the versioned source for the independent simulator
# builders and the official QFw installation. QFw's CMake install does not
# invoke either simulator builder.
ARG QFW_SOURCE_REVISION
RUN set -ex \
    && git -c url.https://github.com/.insteadOf=git@github.com: \
        clone "${QFW_REPOSITORY}" "${QFW_IMAGE_SOURCE}" \
    && git -C "${QFW_IMAGE_SOURCE}" fetch origin "${QFW_REF}" \
    && git -C "${QFW_IMAGE_SOURCE}" switch --detach FETCH_HEAD \
    && if [ -n "${QFW_SOURCE_REVISION}" ]; then \
        test "$(git -C "${QFW_IMAGE_SOURCE}" rev-parse HEAD)" = \
            "${QFW_SOURCE_REVISION}"; \
       fi \
    && if [ -n "${QFW_DEFW_REPOSITORY}" ]; then \
        git -C "${QFW_IMAGE_SOURCE}" config submodule.DEFw.url \
            "${QFW_DEFW_REPOSITORY}"; \
       fi \
    && git -C "${QFW_IMAGE_SOURCE}" \
        -c url.https://github.com/.insteadOf=git@github.com: \
        submodule update --init --recursive

RUN set -ex \
    && "${QFW_IMAGE_SOURCE}/tools/dependencies/nwqsim/build.sh" \
        --work-dir "${SIMULATOR_WORK_ROOT}/nwqsim" \
        --prefix "${NWQSIM_PREFIX}" \
        --jobs "${QFW_BUILD_JOBS}" \
        --rocm off \
    && test -x "${NWQSIM_PREFIX}/bin/circuit_runner.nwqsim"

RUN set -ex \
    && "${QFW_IMAGE_SOURCE}/tools/dependencies/tnqvm/build.sh" \
        --work-dir "${SIMULATOR_WORK_ROOT}/tnqvm" \
        --prefix "${TNQVM_PREFIX}" \
        --mpi-prefix "${OMPI_PREFIX}" \
        --jobs "${QFW_BUILD_JOBS}" \
        --rocm off \
    && test -x "${TNQVM_PREFIX}/bin/circuit_runner.tnqvm" \
    && test -f "${TNQVM_PREFIX}/xacc/plugins/libtnqvm.so"

# SWIG 4.3 or newer: DEFw's typemaps use $isvoid, a SWIG 4.3 variable that
# Ubuntu noble's swig4.0 package (4.2.0) leaves unexpanded, which then fails
# to compile. Rocky 10 ships 4.3, which is why the Slurm image never hit it.
# Built from source into /usr/local; the distro package is deliberately not
# kept, because CMake's FindSWIG tries the name swig4.0 before swig and
# would pick the old one regardless of PATH order. This step sits just
# before the QFw build so the cached simulator layers above stay valid.
ARG SWIG_VERSION=4.3.1
RUN set -ex \
    && apt-get update \
    && apt-get install -y --no-install-recommends libpcre2-dev \
    && apt-get remove -y swig swig4.0 \
    && rm -rf /var/lib/apt/lists/* \
    && curl -fsSL -o /tmp/swig.tar.gz \
        "https://github.com/swig/swig/archive/refs/tags/v${SWIG_VERSION}.tar.gz" \
    && mkdir -p /tmp/swig \
    && tar --no-same-owner -xzf /tmp/swig.tar.gz -C /tmp/swig --strip-components=1 \
    && cd /tmp/swig \
    && ./autogen.sh \
    && ./configure --prefix=/usr/local \
    && make -j"$(nproc)" \
    && make install \
    && rm -rf /tmp/swig /tmp/swig.tar.gz \
    && swig -version | grep -q "SWIG Version ${SWIG_VERSION}" \
    && test ! -e /usr/bin/swig4.0


# The shim's QRMI/QDMI dependencies, taken from QFw's own shared pin files
# (setup/qdmi-requirements.txt, setup/overrides.txt) as the Slurm variant now
# does, so the image and do_qfw_build.sh's developer build stay in step by
# construction. The hardcoded iqm-qdmi/mqt-core/jsonschema pins this replaces
# had already drifted from QFw main (its qdmi-requirements.txt asks for
# mqt-core 4.2.1 against the old 3.9.2 here). The Pulser frontend's
# requirements resolve in the same invocation when the QFw ref has them.
# uv rather than pip because the install passes setup/overrides.txt as
# --override, which pip has no equivalent for; the file must exist even when
# it lists nothing.
#
# DEFw finds libfabric through pkg-config. Without libfabric's .pc file on
# the search path it still builds, as a TCP-only transport, so the ldd check
# makes sure the installed library links libfabric.
COPY --from=ghcr.io/astral-sh/uv:0.12.17 /uv /uvx /usr/local/bin/
RUN set -ex \
    && uv venv --python python3 "${QFW_IMAGE_VENV}" \
    && uv pip install --python "${QFW_IMAGE_VENV}" --upgrade \
        pip setuptools wheel \
    && pulser_requirements= \
    && if [ -f "${QFW_IMAGE_SOURCE}/setup/pulser-requirements.txt" ]; then \
        pulser_requirements="-r ${QFW_IMAGE_SOURCE}/setup/pulser-requirements.txt"; \
    fi \
    && uv pip install --python "${QFW_IMAGE_VENV}" \
        -r "${QFW_IMAGE_SOURCE}/setup/build-requirements.txt" \
        -r "${QFW_IMAGE_SOURCE}/setup/requirements.txt" \
        "qrmi==${QRMI_VERSION}" \
        -r "${QFW_IMAGE_SOURCE}/setup/qdmi-requirements.txt" \
        ${pulser_requirements} \
        --override "${QFW_IMAGE_SOURCE}/setup/overrides.txt" \
    && export PKG_CONFIG_PATH="${LIBFABRIC_PREFIX}/lib/pkgconfig:${PKG_CONFIG_PATH}" \
    && PATH="${QFW_IMAGE_VENV}/bin:${PATH}" cmake \
        -S "${QFW_IMAGE_SOURCE}" \
        -B "${QFW_IMAGE_BUILD}" \
        -DCMAKE_BUILD_TYPE=RelWithDebInfo \
        -DCMAKE_INSTALL_PREFIX="${QFW_IMAGE_PREFIX}" \
        -DQFW_BUILD_BUNDLED_DEFW=ON \
    && cmake --build "${QFW_IMAGE_BUILD}" \
        --parallel "${QFW_BUILD_JOBS}" \
    && cmake --install "${QFW_IMAGE_BUILD}" \
    && test -x "${QFW_IMAGE_PREFIX}/bin/qfw-activate" \
    && ldd "${QFW_IMAGE_PREFIX}/lib/libdefw.so" | grep -q libfabric \
    && rm -rf "${QFW_IMAGE_SOURCE}" "${QFW_IMAGE_BUILD}" \
        "${SIMULATOR_WORK_ROOT}"

ENV QFW_IMAGE_PREFIX=${QFW_IMAGE_PREFIX} \
    QFW_IMAGE_VENV=${QFW_IMAGE_VENV} \
    QFW_PREFIX=${QFW_IMAGE_PREFIX} \
    QFW_VENV=${QFW_IMAGE_VENV} \
    NWQSIM_PREFIX=${NWQSIM_PREFIX} \
    TNQVM_PREFIX=${TNQVM_PREFIX} \
    QRMI_PREFIX=${QRMI_PREFIX} \
    QRMI_VERSION=${QRMI_VERSION} \
    MODULEPATH=/etc/modulefiles:/usr/share/modules/modulefiles \
    LD_LIBRARY_PATH=${OMPI_PREFIX}/lib:${OMPI_PREFIX}/lib64:${QRMI_PREFIX}/lib:${LD_LIBRARY_PATH}

COPY modulefiles /etc/modulefiles
# Ubuntu's environment-modules ships its shell init under /usr/share/modules
# and takes its default MODULEPATH from /etc/environment-modules/modulespath.
# Register /etc/modulefiles there so login shells and the modules init see
# the QFw modulefiles without the image ENV (ssh sessions do not get ENV).
RUN echo /etc/modulefiles >> /etc/environment-modules/modulespath \
    && bash -ex -c '. /usr/share/modules/init/bash \
    && module load libfabric openmpi nwqsim \
    && command -v prte \
    && command -v pterm \
    && command -v circuit_runner.nwqsim'

# Flux system-instance configuration. docker-compose.yml bind-mounts the
# repository copy of flux/conf.d over this directory, so the baked copy only
# matters when the image is run outside this compose file. The CURVE
# certificate is generated at first start by docker-entrypoint.sh into the
# flux_system volume, never baked into the image.
COPY flux/conf.d /etc/flux/system/conf.d
RUN set -ex \
    && install -d -m 0700 /etc/flux/system/shared \
    && install -d -m 0755 /run/flux \
    && install -d -m 0700 /var/lib/flux \
    && printf 'export FLUX_URI=local:///run/flux/local\nexport FLUX_MODULE_PATH_PREPEND=/usr/local/lib/flux/modules\nexport QFW_DEVICE_ACCESS_CFG="${HOME}/.qfw/device-access.yaml"\n' \
        > /etc/profile.d/qfw-flux.sh \
    && python3 -c 'import glob, tomllib; [tomllib.load(open(p, "rb")) for p in glob.glob("/etc/flux/system/conf.d/*.toml")]' \
    && flux version

# Site drop-ins for flux-core, both also bind-mounted by docker-compose.yml so
# an edit applies on recreate without a rebuild:
# - flux-core brings named queues up stopped, and nothing in rc1 starts them.
#   The rc1.d task starts every configured queue on rank 0 at broker boot.
# - The job shell's cpu-affinity plugin fails on the synthetic core ids R
#   carries (noverify); the lua.d file defaults it to off.
COPY flux/modprobe/rc1.d/qfw-start-queues.py /etc/flux/modprobe/rc1.d/qfw-start-queues.py
COPY flux/shell/lua.d/qfw-cpu-affinity.lua /etc/flux/shell/lua.d/qfw-cpu-affinity.lua
# The QFw service plane as a Python broker module. The module lives in this
# cluster's own module directory, found through FLUX_MODULE_PATH_PREPEND
# (set below for the broker and every shell) rather than in flux-core's
# /usr/lib/flux/modules; its modprobe description and the rc1 drop-in that
# loads it go in the documented site directory /etc/flux/modprobe. The
# launch agent lets a QPM's PRTE DVM start its daemons with flux exec.
COPY flux/modules/qfw-service.py /usr/local/lib/flux/modules/qfw-service.py
COPY flux/modprobe/modprobe.d/qfw.toml /etc/flux/modprobe/modprobe.d/qfw.toml
COPY flux/modprobe/rc1.d/qfw-service-load.py /etc/flux/modprobe/rc1.d/qfw-service-load.py
COPY flux/flux-launch-agent /usr/local/libexec/flux-qfw-cluster/flux-launch-agent
ENV FLUX_MODULE_PATH_PREPEND=/usr/local/lib/flux/modules
RUN python3 -m py_compile /etc/flux/modprobe/rc1.d/qfw-start-queues.py \
        /etc/flux/modprobe/rc1.d/qfw-service-load.py /usr/local/lib/flux/modules/qfw-service.py \
    && rm -rf /etc/flux/modprobe/rc1.d/__pycache__ /usr/local/lib/flux/modules/__pycache__ \
    && chmod 0755 /usr/local/libexec/flux-qfw-cluster/flux-launch-agent \
    && bash -n /usr/local/libexec/flux-qfw-cluster/flux-launch-agent

# Every shell inside a container, login or not, talks to the local broker.
ENV FLUX_URI=local:///run/flux/local

# The QFw site configuration. It names no credentials: device access and
# keys are per user, under ~/.qfw, which tools/provision-qfw-cluster.sh seeds
# from config/ for the test users and root (0600, never overwritten).
COPY config/site.yaml /etc/openqse/qfw/site.yaml
RUN chmod 0755 /etc/openqse/qfw && chmod 0644 /etc/openqse/qfw/site.yaml

COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
COPY flux/generate-scheduling.py /usr/local/libexec/flux-qfw-cluster/generate-scheduling.py
COPY tools/qfw-site-services /usr/local/sbin/qfw-site-services
COPY man/man8/qfw-site-services.8 /usr/local/share/man/man8/qfw-site-services.8
RUN chmod 0755 /usr/local/bin/docker-entrypoint.sh /usr/local/sbin/qfw-site-services \
        /usr/local/libexec/flux-qfw-cluster/generate-scheduling.py \
    && chmod 0644 /usr/local/share/man/man8/qfw-site-services.8 \
    && /usr/local/libexec/flux-qfw-cluster/generate-scheduling.py --help >/dev/null \
    && flux R parse-config /etc/flux/system/conf.d/system.toml >/dev/null
ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]

CMD ["flux-lead"]
