#!/bin/bash
# VERSION: 4 (Flux)
set -e

FLUX_CONF_DIR="${FLUX_CONF_DIR:-/etc/flux/system/conf.d}"
FLUX_SHARED_DIR="${FLUX_SHARED_DIR:-/etc/flux/system/shared}"
FLUX_CURVE_DIR="${FLUX_CURVE_DIR:-${FLUX_SHARED_DIR}}"
FLUX_CURVE_CERT="${FLUX_CURVE_DIR}/curve.cert"
FLUX_SCHEDULING_FILE="${FLUX_SCHEDULING_FILE:-${FLUX_SHARED_DIR}/scheduling.json}"
# QFW_QPUS: optional space-separated "service_id[=count][:qubits]" list that
# replaces the generator's default QPMs, e.g. QFW_QPUS="nwqsim=1:32 fake-iqm=2:20".
# QFW_RACKS: optional space-separated hostlists, one per rack, e.g.
# QFW_RACKS="c[1-4] flux-lead,c[5-8]" (default: one rack).
# QFW_SOCKETS_PER_NODE: sockets a node's cores are split into; 0 (default)
# means none, which is what plain flux-core requests need (see the generator).
QFW_QPUS="${QFW_QPUS:-}"
QFW_RACKS="${QFW_RACKS:-}"
QFW_SOCKETS_PER_NODE="${QFW_SOCKETS_PER_NODE:-0}"
FLUX_RUNDIR="${FLUX_RUNDIR:-/run/flux}"
FLUX_STATEDIR="${FLUX_STATEDIR:-/var/lib/flux}"
FLUX_LEAD_HOST="${FLUX_LEAD_HOST:-flux-lead}"
FLUX_LEAD_PORT="${FLUX_LEAD_PORT:-8050}"

ensure_root_ssh() {
    install -d -m 0700 /root/.ssh

    if [ ! -f /root/.ssh/id_ed25519 ]; then
        ssh-keygen -q -t ed25519 -N "" -f /root/.ssh/id_ed25519
    fi

    cat > /root/.ssh/config <<'EOC'
Host *
    StrictHostKeyChecking no
    UserKnownHostsFile /dev/null
    LogLevel ERROR
EOC

    cp /root/.ssh/id_ed25519.pub /root/.ssh/authorized_keys
    chmod 0600 /root/.ssh/id_ed25519 /root/.ssh/authorized_keys /root/.ssh/config
    chmod 0644 /root/.ssh/id_ed25519.pub
}

ensure_sshd_host_keys() {
    if [ ! -f /etc/ssh/ssh_host_ed25519_key ]; then
        ssh-keygen -A
    fi

    install -d -m 0755 /run/sshd
    install -d -m 0755 /etc/ssh/sshd_config.d
    # qfw-site-services starts the QPMs over ssh, and an ssh session does not
    # see the image's ENV. The QPM loads its simulator through environment
    # modules, so give every ssh session the module path (SetEnv, OpenSSH
    # 8.0+), or modulecmd fails with "No module path defined".
    cat > /etc/ssh/sshd_config.d/qfw-cluster.conf <<'EOC'
PermitRootLogin yes
PasswordAuthentication no
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
SetEnv MODULEPATH=/etc/modulefiles:/usr/share/modules/modulefiles
EOC
}

start_sshd() {
    ensure_root_ssh
    ensure_sshd_host_keys

    if ! pgrep -x sshd >/dev/null 2>&1; then
        /usr/sbin/sshd
    fi
}

# The CURVE certificate is the Flux analogue of the MUNGE key: one secret
# shared by every broker. flux-lead creates it once into the flux_system named
# volume; every other container waits until it appears there.
ensure_curve_cert() {
    install -d -m 0700 "${FLUX_CURVE_DIR}"
    if [ ! -f "${FLUX_CURVE_CERT}" ]; then
        echo "---> Generating the Flux CURVE certificate ..."
        # Write to a temporary name and rename, so a node polling the shared
        # volume never reads a half-written certificate.
        rm -f "${FLUX_CURVE_CERT}.new"
        flux keygen --name qfw-flux-cluster "${FLUX_CURVE_CERT}.new"
        chown root:root "${FLUX_CURVE_CERT}.new"
        chmod 0400 "${FLUX_CURVE_CERT}.new"
        mv "${FLUX_CURVE_CERT}.new" "${FLUX_CURVE_CERT}"
    fi
}

# The scheduling graph. flux-core builds R itself from [[resource.config]]
# in conf.d/system.toml; what it cannot express are the rack and socket
# levels Fluxion's graphs have and the QPM device vertices, so flux-lead
# (rank 0 reads and distributes R) generates the RFC 20 scheduling key at
# every start: cluster -> rack -> node -> [socket ->] core from the
# config-derived nodes, plus one qdevice_<id> -> qpu subtree per QPM
# (flux-qfw's add_devices_to_graph), written where conf.d/scheduling.toml
# points. The generator is given system.toml alone, not the directory, so
# that it does not see that key itself. The cost is well under a second.
ensure_scheduling_file() {
    echo "---> Generating the Flux scheduling graph from ${FLUX_CONF_DIR}/system.toml ..."
    local args=()
    local item
    for item in ${QFW_QPUS}; do
        args+=(--qpu "${item}")
    done
    for item in ${QFW_RACKS}; do
        args+=(--rack "${item}")
    done
    /usr/local/libexec/flux-qfw-cluster/generate-scheduling.py \
        --config-path "${FLUX_CONF_DIR}/system.toml" \
        --sockets-per-node "${QFW_SOCKETS_PER_NODE}" "${args[@]}" "${FLUX_SCHEDULING_FILE}.new"
    chmod 0644 "${FLUX_SCHEDULING_FILE}.new"
    mv "${FLUX_SCHEDULING_FILE}.new" "${FLUX_SCHEDULING_FILE}"
}

wait_for_curve_cert() {
    until [ -r "${FLUX_CURVE_CERT}" ]; do
        echo "-- Flux CURVE certificate is not available yet.  Sleeping ..."
        sleep 2
    done
}

wait_for_lead() {
    echo "---> Waiting for ${FLUX_LEAD_HOST} to accept connections ..."
    until 2>/dev/null >"/dev/tcp/${FLUX_LEAD_HOST}/${FLUX_LEAD_PORT}"; do
        echo "-- ${FLUX_LEAD_HOST} is not available.  Sleeping ..."
        sleep 2
    done
    echo "-- ${FLUX_LEAD_HOST} is now active ..."
}

prepare_flux_dirs() {
    install -d -m 0755 "${FLUX_RUNDIR}"
    install -d -m 0700 "${FLUX_STATEDIR}"
    # qfw-site-services keeps per-service run directories here on every
    # host it manages (flux-lead and the *-head nodes).
    install -d -m 0755 /var/lib/qfw-site-services
}

# One broker command for every rank. The rank comes from the position of this
# container's hostname in [bootstrap.hosts]. broker.rc2_none keeps rank 0 from
# running the default rc2 (an interactive shell) so it stays up as a daemon.
# broker.quorum=1 lets rank 0 finish booting as soon as it is up, instead of
# waiting for every node container; nodes join as they start.
run_broker() {
    echo "---> Starting the Flux broker on $(hostname) ..."
    exec flux broker \
        --config-path="${FLUX_CONF_DIR}" \
        -Srundir="${FLUX_RUNDIR}" \
        -Sstatedir="${FLUX_STATEDIR}" \
        -Slocal-uri="local://${FLUX_RUNDIR}/local" \
        -Slog-stderr-level="${FLUX_LOG_LEVEL:-6}" \
        -Slog-stderr-mode=local \
        -Slog-forward-level=-1 \
        -Sbroker.rc2_none \
        -Sbroker.quorum=1 \
        -Sbroker.quorum-warn=none
}

if [ "$1" = "flux-lead" ]
then
    start_sshd
    ensure_curve_cert
    ensure_scheduling_file
    prepare_flux_dirs
    run_broker
fi

if [ "$1" = "flux-node" ]
then
    start_sshd
    wait_for_curve_cert
    prepare_flux_dirs
    wait_for_lead
    run_broker
fi

start_sshd
exec "$@"
