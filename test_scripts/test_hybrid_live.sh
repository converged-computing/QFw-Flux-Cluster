#!/bin/bash
# Assertions for the live cluster, run inside flux-lead by ./do_test.sh:
# the graph has the QPMs flux/generate-scheduling.py adds, hybrid jobs co-allocate
# nodes and a device, a busy device queues the next job while classical
# work packs around it, the shell plugin exports QFW_RESERVATIONS and
# releases, and an allocation reserves once for nested steps.
set -euo pipefail
export FLUX_QFW_BACKEND="${FLUX_QFW_BACKEND:-mock}"
# The mock backend writes its reservation files where the job's rank 0 shell
# runs, which is a compute node, not flux-lead. The final check below reads
# them from here, so the directory has to be on a mount every container
# shares: /data is the flux_jobdir named volume.
export FLUX_QFW_MOCK_DIR="${FLUX_QFW_MOCK_DIR:-/data/flux-qfw-live-test}"
rm -rf "${FLUX_QFW_MOCK_DIR}"; mkdir -p "${FLUX_QFW_MOCK_DIR}"
pass() { echo "ok - $*"; }
fail() { echo "not ok - $*" >&2; flux jobs -a >&2 || true; exit 1; }
cleanup() { flux cancel --all >/dev/null 2>&1 || true; }
trap cleanup EXIT

flux resource list -s free -no '{nodelist}' | grep -q 'c\[1-8\]' || fail "c[1-8] are not all free (is the cluster idle?)"
pass "cluster idle: c[1-8] free"

flux-qfw devices > /tmp/devices.out
for q in 'nwqsim qpus=1 qubits=32' 'fake-iqm qpus=2 qubits=20' 'iqm-ornl-20q qpus=1 qubits=20' 'shim-ornl-20q qpus=1 qubits=20'; do
    grep -qx "$q" /tmp/devices.out || { cat /tmp/devices.out; fail "device missing: $q"; }
done
pass "all four QPMs are in the live graph"

flux run --dry-run -N1 -n1 --qfw-qpu=nwqsim hostname | jq -e '.resources|length==2 and .[1].with[0].exclusive==true' >/dev/null \
    || fail "CLI plugin did not add an exclusive device entry"
pass "flux run --qfw-qpu appends the device entry"

A=$(flux submit -N2 -n8 -t 5m --qfw-qpu=nwqsim --qfw-max-qubits=5 sleep 45)
B=$(flux submit -N1 -n4 -t 5m --qfw-qpu=nwqsim sleep 45)
C=$(flux submit -N1 -n4 -t 5m --qfw-qpu=fake-iqm sleep 45)
D=$(flux submit -N1 -n4 -t 5m --qfw-qpu=fake-iqm sleep 45)
E=$(flux submit -N1 -n4 -t 5m --qfw-qpu=fake-iqm sleep 45)
F=$(flux submit -N1 -n1 sleep 45)
for j in $A $F; do flux job wait-event -t 60 $j start >/dev/null || fail "job $j did not start"; done
pass "hybrid job on nwqsim runs, classical job packs alongside"
sleep 2
[ "$(flux jobs -no '{state}' $B)" = SCHED ] || fail "second nwqsim job should wait on the busy qpu"
pass "a job waits when its (owned) device is held"

# fake-iqm is behind an external queue: each submit became a pair, a scout
# job holding the qpu and the user's job held with no device entry. Two
# leases, so two scouts run and open (mock) sessions, which take
# FLUX_QFW_MOCK_SESSION_DELAY (5 s) to become ready; the third scout waits on
# the device, and its partner stays held with its footprint reserved.
for j in $C $D $E; do [ "$(flux jobs -no '{state}' $j)" = SCHED ] || fail "fake-iqm job $j should be held"; done
flux job info $C jobspec | jq -e '.attributes.system.hold == true and .attributes.system.qfw.pair == "classical" and (.resources | length) == 1' >/dev/null \
    || fail "fake-iqm job is not the held, device-less half of a pair"
# The scout's id is not in the partner's jobspec (the scout is submitted
# after it); it arrives as the qfw_scout memo moments later.
scout_of() {
    flux job wait-event -t 30 "$1" memo >/dev/null || fail "no scout memo on $1"
    flux jobs -no '{user.qfw_scout}' "$1"
}
SC=$(scout_of $C); SD=$(scout_of $D); SE=$(scout_of $E)
for s in $SC $SD; do flux job wait-event -t 30 $s start >/dev/null || fail "scout $s did not start"; done
flux job info $SC R | jq -e '[.scheduling.graph.nodes[].metadata.type] | any(. == "qpu")' >/dev/null || fail "the scout's R has no qpu"
sleep 1
[ "$(flux jobs -no '{state}' $SE)" = SCHED ] || fail "the third scout should wait on the two busy leases"
flux-qfw sessions | grep -q fake-iqm || { flux-qfw sessions; fail "sessions does not list the pairs"; }
pass "each external-queue submit is a pair: two scouts hold the two leases, the third waits; the user's jobs are held"
for j in $C $D; do flux job wait-event -t 60 $j start >/dev/null || { flux-qfw sessions; flux job attach $SC 2>&1 | tail -3; fail "held job $j was not released and started"; }; done
flux job eventlog $C | grep memo | grep -q 'released=' || fail "no released memo on the held job"
flux job eventlog $C | grep memo | grep -q qfw_reservations || fail "no reservation memo on the held job"
flux job info $C R | jq -e '[.scheduling.graph.nodes[].metadata.type] | any(. == "qpu") | not' >/dev/null || fail "the classical job's R should carry no qpu; the scout holds it"
sleep 1
[ "$(flux jobs -no '{state}' $E)" = SCHED ] || fail "the third pair's user job should still be held"
n_open=$(cat "${FLUX_QFW_MOCK_DIR}"/*.json 2>/dev/null | jq -s '[.[]|select(.state=="reserved" or .state=="queued")]|length')
[ "$n_open" = 2 ] || fail "expected two open sessions for two leases, found $n_open"
pass "the scouts obtained sessions and released their partners; only two sessions exist for two leases"

flux job info $A R | jq -e '[.scheduling.graph.nodes[].metadata.type]|any(.=="qpu")' >/dev/null || fail "A's R has no qpu"
[ "$(flux job info $A R | jq -r '.execution.nodelist[0]')" != "null" ] || fail "A's R has no nodes"
pass "a running hybrid job's R carries nodes and the qpu"

flux cancel $A
flux job wait-event -t 60 $B start >/dev/null || fail "B did not start after A freed the qpu"
pass "freeing the qpu starts the waiting job"

# every device is job-scoped by default: the shell exports the job's hosts and reserves nothing
out=$(flux run -N2 -n2 -t 5m --qfw-qpu=shim-ornl-20q sh -c 'echo "$FLUX_TASK_RANK $QFW_QPU_SCOPE $QFW_SIMULATOR_NODES ${QFW_RESERVATIONS:-none} $PRTE_MCA_plm_ssh_agent"' 2>/tmp/shell0.log | sort)
echo "$out" | grep -Eq '^0 job c[0-9],c[0-9] none .*/flux-launch-agent$' && echo "$out" | grep -Eq '^1 job c[0-9],c[0-9] none ' \
    || { echo "$out"; cat /tmp/shell0.log; fail "job-scoped exports: $out"; }
pass "a job-scoped device exports the job's own hosts and the launch agent, no reservation"

# the opt-in site scope reserves through the (mock) QPM
out=$(flux run -N1 -n1 -t 5m --qfw-qpu=shim-ornl-20q --qfw-scope=site --qfw-max-qubits=3 sh -c 'echo "$QFW_RESERVATIONS $QFW_QPU_SERVICE_ID"' 2>/tmp/shell.log)
echo "$out" | grep -Eq '^\[\["shim-ornl-20q","[0-9]+"\]\] shim-ornl-20q$' || { cat /tmp/shell.log; fail "task did not see QFW_RESERVATIONS: $out"; }
grep -q 'flux-qfw: unregistered reservation' /tmp/shell.log || { cat /tmp/shell.log; fail "shell did not unregister"; }
pass "shell plugin reserved, exported QFW_RESERVATIONS, and released"

flux run -N1 -n1 -t 5m --qfw-qpu=shim-ornl-20q --qfw-scope=site sh -c 'exit 3' >/dev/null 2>/tmp/shell2.log || true
grep -q 'flux-qfw: unregistered reservation' /tmp/shell2.log || fail "no unregister after a failing task"
pass "release happens when the task fails"

# iqm-ornl-20q, not fake-iqm: C and D still hold both fake-iqm leases for
# their full 45s and E is queued for the next one, so an allocation on
# fake-iqm would sit in SCHED behind E until they end, looking like a hang.
alloc_out=$(flux alloc -N1 -n2 -t 5m --qfw-qpu=iqm-ornl-20q --qfw-scope=site -- sh -c 'flux run -n2 sh -c "echo \$QFW_RESERVATIONS"; flux run -n1 sh -c "echo \$QFW_RESERVATIONS"' 2>/tmp/alloc.log) \
    || { cat /tmp/alloc.log; fail "flux alloc --qfw-qpu failed"; }
[ "$(echo "$alloc_out" | sort -u | wc -l)" = 1 ] && echo "$alloc_out" | grep -q '"iqm-ornl-20q"' || { echo "$alloc_out"; cat /tmp/alloc.log; fail "nested steps did not share one reservation"; }
pass "flux alloc reserves once; nested steps inherit the tuple"

if [ "${FLUX_QFW_BACKEND}" = mock ]; then
    cleanup
    # the scouts of cancelled partners close their sessions within a poll (2 s) and exit
    sleep 8
    n_open=$(cat "${FLUX_QFW_MOCK_DIR}"/*.json | jq -s '[.[]|select(.state=="reserved" or .state=="queued")]|length')
    [ "$n_open" = 0 ] || { cat "${FLUX_QFW_MOCK_DIR}"/*.json | jq -c 'select(.state!="released")'; fail "$n_open mock reservations or sessions still open after all jobs ended"; }
    pass "no reservation or session left open after all jobs ended"
fi
echo "test_hybrid_live: all passed"
