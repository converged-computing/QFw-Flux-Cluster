FROM fluxrm/flux-core:noble

LABEL maintainer="Vanessasaurus <@vsoch>"

# Match the default user id for a single system so we aren't root
ARG USERNAME=vscode
ARG USER_UID=1000
ARG USER_GID=1000
ENV USERNAME=${USERNAME}
ENV USER_UID=${USER_UID}
ENV USER_GID=${USER_GID}
USER root

# Install extra buildrequires for flux-sched:
RUN sudo apt-get update && \
    sudo apt-get -qq install -y --no-install-recommends \
        libboost-graph-dev \
        libboost-system-dev \
        libboost-filesystem-dev \
        libboost-regex-dev \
        python3-yaml \
        python3-pip \
        libyaml-cpp-dev \
        libedit-dev \
        ninja-build \
        cmake \
        curl

# Assuming installing to /usr/local
ENV LD_LIBRARY_PATH=/usr/lib:/usr/local/lib

# Install Go for the flux-sched Go bindings. Go tarballs are per-arch:
# TARGETARCH (amd64|arm64) is set by BuildKit for the platform being built,
# with a dpkg fallback for non-BuildKit builds. Both match Go's naming.
ARG TARGETARCH
RUN ARCH="${TARGETARCH:-$(dpkg --print-architecture)}" && \
    wget -q "https://go.dev/dl/go1.26.0.linux-${ARCH}.tar.gz" && \
    tar -xf "go1.26.0.linux-${ARCH}.tar.gz" && \
    mv go /usr/local && rm "go1.26.0.linux-${ARCH}.tar.gz"
ENV PATH=$PATH:/usr/local/go/bin:/home/vscode/go/bin

# extra interactive utilities
RUN sudo apt-get update \
 && sudo apt-get -qq install -y --no-install-recommends \
    fd-find \
    less \
    bats \
    ripgrep \
    lsof \
    libczmq-dev

# Add the group and user that match our ids
RUN groupadd -g ${USER_GID} ${USERNAME} && \
    adduser --disabled-password --uid ${USER_UID} --gid ${USER_GID} --gecos "" ${USERNAME} && \
    echo "${USERNAME} ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers

# This branch of flux-sched has the bindings we need!
RUN ln -s /usr/local/go/bin/go /usr/bin/go && \
    export FLUX_SCHED_VERSION=0.53.0 && \
    git clone https://github.com/flux-framework/flux-sched /opt/flux-sched && \
    # git clone -b https://github.com/flux-framework/flux-sched /opt/flux-sched && \
    cd /opt/flux-sched && \
    export WITH_GO=yes && \
    ./configure --prefix=/usr && \
    mkdir build && \
    cd build && \
    cmake ../ && \
    cd ../ && \
    make && make install

ENV LD_LIBRARY_PATH=/usr/lib:/opt/flux-sched/resource:/opt/flux-sched/resource/reapi/bindings:/opt/flux-sched/resource/libjobspec
#USER $USERNAME
