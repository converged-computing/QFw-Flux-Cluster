#!/bin/bash
# Walk through the Flux cluster in four parts: the resource graph, scheduling
# on a device the site owns, a device behind a second queue (hold and scout),
# and what a job's tasks see. Runs against the live cluster started by
# ./do_startup.sh, as root inside flux-lead, with the mock QPM backend
# unless FLUX_QFW_BACKEND=defw is exported and the site service plane is up.
#
# Every step prints the command it runs so the walkthrough can be repeated
# by hand from ./do_ssh.sh. See docs/walkthrough.md for the explanation.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKEND="${FLUX_QFW_BACKEND:-mock}"
DRY_RUN=false
PAUSE=true

usage() {
    cat <<USAGE
Usage: $(basename "$0") [--dry-run] [--no-pause]

Options:
  --dry-run   Print the commands without running them
  --no-pause  Do not wait for Enter between steps
Environment:
  FLUX_QFW_BACKEND   mock (default) or defw (needs qfw-site-services start)
USAGE
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=true; shift ;;
        --no-pause) PAUSE=false; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown argument: $1" >&2; usage >&2; exit 1 ;;
    esac
done

part() {
    echo
    echo "################################################################"
    echo "## $1"
    echo "################################################################"
}

step() {
    echo
    echo "==== $1"
}

say() {
    # one short line of explanation, before or after a command
    printf '   | %s\n' "$@"
}

run() {
    # run a command inside flux-lead, echoing it first
    echo
    printf '$ %s\n' "$*"
    if ${DRY_RUN}; then return 0; fi
    docker exec -e FLUX_QFW_BACKEND="${BACKEND}" flux-lead bash -lc "$*"
}

pause() {
    if ${PAUSE} && ! ${DRY_RUN}; then
        echo
        read -r -p "[Enter to continue] " _
    fi
}

# active jobs only (pending and running); -a would also list every finished job
JOBS="flux jobs -o '{id.f58:>12} {name:<12} {state:<6} {nnodes:>2} {nodelist}'"

if ! ${DRY_RUN} && ! docker ps --format '{{.Names}}' | grep -qx flux-lead; then
    echo "flux-lead is not running. Start the cluster with ./do_startup.sh first." >&2
    exit 1
fi

step "0. Start fresh"
say "Cancel whatever an earlier run left in the queue (held jobs, sleeps), wait until nothing is active,"
say "and purge the finished jobs from the history, so listings show only this run."
run "flux cancel --all --user=all 2>/dev/null; flux queue idle --timeout=60; flux job purge --force --num-limit=0; rm -f /tmp/demo-*; ${JOBS}"
pause

part "Part I: the resource graph"

step "1. The classical graph"
say "An ordinary Fluxion view: nodes, cores, the normal queue."
run flux resource list
pause

step "2. The quantum devices, beside the nodes"
say "Each QPM is a vertex in the same graph, next to the racks, not under any node."
say "The number is how many jobs may hold the device at once."
run flux-qfw devices
run "flux kvs get resource.R | jq -c '[.scheduling.graph.nodes[].metadata | select(.type==\"qpu\") | .paths.containment]'"
pause

step "3. What a hybrid request looks like"
say "--qfw-qpu adds a second resources entry. Fluxion matches nodes and device in one pass."
say "The envelope (max_qubits etc.) is for the QPM's admission, not for scheduling."
run "flux run --dry-run -N2 -n8 --qfw-qpu=nwqsim --qfw-max-qubits=5 hostname | jq -c '.resources[1], (.attributes.system.qfw | {qpu, scope, queue, max_qubits})'"
pause

part "Part II: a device the site owns (nwqsim): nodes and device are allocated together"

step "4. One hybrid job runs"
say "Nodes and the nwqsim qpu are free, so the job starts at once."
run "flux submit --job-name=A-nwqsim -N2 -n8 -t 5m --qfw-qpu=nwqsim sleep 120 > /tmp/demo-A"
run "flux job wait-event -t 30 \$(cat /tmp/demo-A) start >/dev/null; ${JOBS}"
pause

step "5. A second job on the same device waits"
say "nwqsim has one qpu and A holds it. B waits in SCHED, although 24 cores are free:"
say "it waits on the device exactly as it would on a busy core."
run "flux submit --job-name=B-nwqsim -N1 -n4 -t 5m --qfw-qpu=nwqsim sleep 120 > /tmp/demo-B"
run "sleep 2; ${JOBS}"
pause

step "6. Classical work is not blocked"
say "A job with no device packs around A and B as usual."
run "flux submit --job-name=F-classical -N1 -n1 sleep 120 > /tmp/demo-F"
run "flux job wait-event -t 30 \$(cat /tmp/demo-F) start >/dev/null; ${JOBS}"
pause

step "7. The running job's R carries the qpu"
say "A's own R (not the instance's) names its nodes and the qpu vertex it was granted."
run "flux job info \$(cat /tmp/demo-A) R | jq -c '{nodes: .execution.nodelist, qpu: [.scheduling.graph.nodes[].metadata.paths.containment | select(test(\"qpu\"))]}'"
pause

step "8. Freeing the device starts the waiting job"
say "Cancel A: Fluxion gives the qpu to B immediately. B goes SCHED -> RUN."
run "flux cancel \$(cat /tmp/demo-A); flux job wait-event -t 30 \$(cat /tmp/demo-B) start >/dev/null; ${JOBS}"
pause

part "Part III: a device behind a second queue (fake-iqm): a scout holds the device, the job is held until it is ready"

step "9. One submit becomes a pair"
say "fake-iqm has queue = \"external\" in qfw.toml: a vendor machine the site does not control. A grant from"
say "Fluxion is not readiness there. So --qfw-qpu submits a scout job (one core + the exclusive qpu) and the"
say "user's job, held, with no device entry. The scout queues on the device like any job."
run "flux submit --job-name=C-fake-iqm -N1 -n4 -t 5m --qfw-qpu=fake-iqm --qfw-max-qubits=5 --qfw-max-shots=1024 sh -c 'echo QFW_RESERVATIONS=\$QFW_RESERVATIONS; sleep 15' > /tmp/demo-C"
run "sleep 2; ${JOBS}"
run "flux job info \$(cat /tmp/demo-C) jobspec | jq -c '.attributes.system | {hold, pair: .qfw.pair}'; flux jobs -no 'scout: {user.qfw_scout}' \$(cat /tmp/demo-C)"
say "scout:fake-iqm is RUN (a lease was free). C-fake-iqm is SCHED with free nodes: that is the hold."
pause

step "10. The scout gets a session, then releases its partner"
say "The scout runs as you. It opens a session on the (mock) vendor queue, about 5 s, memos the reservation"
say "onto C, and clears C's hold with the qmanager release RPC."
run "flux-qfw sessions"
run "flux job wait-event -t 60 \$(cat /tmp/demo-C) start >/dev/null; flux job eventlog \$(cat /tmp/demo-C) | grep memo | cut -d' ' -f2-"
say "Two memos: qfw_session (opened), then qfw_reservations + released (ready). C started right after."
say "The scout keeps running beside C: it holds the device and the session for as long as C does."
run "${JOBS}"
pause

step "11. The job received the scout's reservation"
say "The task prints QFW_RESERVATIONS: the session the scout obtained. The shell exported it and reserved nothing."
run "flux job attach \$(cat /tmp/demo-C) 2>&1 | grep -E 'QFW_RESERVATIONS=|flux-qfw' | head -3"
run "flux job info \$(cat /tmp/demo-C) R | jq -c '{qpus_in_C: [.scheduling.graph.nodes[].metadata.type | select(. == \"qpu\")] | length}'"
say "(attach waits for C to finish; the scout then closes the session and exits. C's R has no qpu, the scout's does.)"
pause

part "Part IV: what the job's tasks see"

step "12. A job-scoped device: the job runs the simulator itself"
say "No reservation. Every rank gets the job's own hosts as the simulator hosts, and a launch agent"
say "so the PRRTE DVM starts its daemons with flux exec, not ssh."
run "flux run -N2 -n2 -t 5m --qfw-qpu=shim-ornl-20q sh -c 'echo rank \$FLUX_TASK_RANK: scope=\$QFW_QPU_SCOPE nodes=\$QFW_SIMULATOR_NODES agent=\$(basename \$PRTE_MCA_plm_ssh_agent)'"
pause

step "13. Site scope: the shell registers the job with the site QPM at start and unregisters at exit"
say "Forced with --qfw-scope=site against the mock backend. The two flux-shell lines are the"
say "register (shell.init) and the unregister (shell.exit). The job already holds the device."
run "flux run -N1 -n1 -t 5m --qfw-qpu=shim-ornl-20q --qfw-scope=site --qfw-max-qubits=3 sh -c 'echo QFW_RESERVATIONS=\$QFW_RESERVATIONS'"
pause

step "14. An allocation reserves once; nested steps inherit the reservation"
say "Like salloc --qpu on Slurm: reserve at the allocation, use it from every step inside."
say "Site scope reserves against a QPM, so the envelope (qubits, shots) is part of the request."
run "flux alloc -N1 -n2 -t 5m --qfw-qpu=iqm-ornl-20q --qfw-scope=site --qfw-max-qubits=5 --qfw-max-shots=16 -- sh -c 'flux run -n2 sh -c \"echo step 1: \\\$QFW_RESERVATIONS\"; flux run -n1 sh -c \"echo step 2: \\\$QFW_RESERVATIONS\"' 2>/dev/null"
pause

step "15. Clean up"
run "flux cancel --all; rm -f /tmp/demo-A /tmp/demo-B /tmp/demo-C /tmp/demo-F"
echo
echo "Done. Re-run any step by hand after ./do_ssh.sh, or read docs/walkthrough.md."
