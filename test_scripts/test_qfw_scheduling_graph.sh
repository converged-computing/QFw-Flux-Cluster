#!/bin/bash
# The scheduling graph flux/generate-scheduling.py builds, loaded into
# Fluxion in a throwaway two-broker instance: cluster -> rack -> node ->
# core with the device vertices beside the racks, a plain job and a hybrid
# job both scheduled on it; then the optional socket level, on which the
# hybrid job still runs (flux-qfw names the level) while a plain flux run
# is denied, because Fluxion's `with` means direct child. Needs flux-core,
# Fluxion (the flux-sched fork's coschedule policy), and flux-qfw, as in the
# image or this repository's devcontainer.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d /tmp/qfw-graph-test.XXXXXX)"
trap 'rm -rf "${work}"' EXIT
pass() { echo "ok - $*"; }
fail() { echo "not ok - $*" >&2; exit 1; }

# two fake nodes, four cores each, two racks, two sockets per node
flux R encode --hosts=fakeA,fakeB --cores=0-3 --property=normal:0-1 > "${work}/R.json"
"${repo}/flux/generate-scheduling.py" --r "${work}/R.json" --rack fakeA --rack fakeB \
	--sockets-per-node 2 --qpu nwqsim --qpu fake-iqm=2 "${work}/scheduling.json" > "${work}/gen.out"
grep -q '2 ranks, 2 rack(s), 2 socket(s) per node' "${work}/gen.out" || { cat "${work}/gen.out"; fail "generator summary"; }
python3 - "${work}/scheduling.json" <<'PY'
import json, sys
g = json.load(open(sys.argv[1]))["graph"]
paths = sorted(n["metadata"]["paths"]["containment"] for n in g["nodes"])
want = ["/cluster0", "/cluster0/rack0", "/cluster0/rack0/fakeA", "/cluster0/rack0/fakeA/socket0",
        "/cluster0/rack0/fakeA/socket0/core0", "/cluster0/rack0/fakeA/socket1/core2",
        "/cluster0/rack1/fakeB/socket1/core3", "/cluster0/qdevice_nwqsim0/qpu0", "/cluster0/qdevice_fake-iqm0/qpu1"]
missing = [w for w in want if w not in paths]
assert not missing, missing
by_id = {n["id"]: n for n in g["nodes"]}
parent = {e["target"]: e["source"] for e in g["edges"]}
core = next(n for n in g["nodes"] if n["metadata"]["paths"]["containment"] == "/cluster0/rack1/fakeB/socket1/core3")
assert core["metadata"]["rank"] == 1 and core["metadata"]["id"] == 3, core["metadata"]
chain = []
v = core["id"]
while v in parent:
    v = parent[v]; chain.append(by_id[v]["metadata"]["type"])
assert chain == ["socket", "node", "rack", "cluster"], chain
node = by_id[parent[parent[core["id"]]]]
assert node["metadata"]["name"] == "fakeB" and node["metadata"]["properties"] == {"normal": ""}, node["metadata"]
roots = [n for n in g["nodes"] if n["id"] not in parent]
assert len(roots) == 1 and roots[0]["metadata"]["type"] == "cluster"
print("graph shape ok")
PY
pass "cluster -> rack -> node -> socket -> core, devices beside the racks, one root"

if out=$("${repo}/flux/generate-scheduling.py" --r "${work}/R.json" --sockets-per-node 3 --qpu nwqsim "${work}/x.json" 2>&1); then fail "uneven split accepted"; fi
grep -q 'do not split' <<<"${out}" && pass "uneven socket split is refused" || { echo "${out}"; fail "wrong error for uneven split"; }
if out=$("${repo}/flux/generate-scheduling.py" --r "${work}/R.json" --rack fakeA --qpu nwqsim "${work}/x.json" 2>&1); then fail "unracked node accepted"; fi
grep -q 'no rack' <<<"${out}" && pass "a node in no rack is refused" || { echo "${out}"; fail "wrong error for unracked node"; }

# the default shape, racks only, for the live checks; the socket shape for the caveat
"${repo}/flux/generate-scheduling.py" --r "${work}/R.json" --rack fakeA --rack fakeB --qpu nwqsim "${work}/racks.json" >/dev/null
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); r["scheduling"]=json.load(open(sys.argv[2])); json.dump(r,open(sys.argv[3],"w"))' \
	"${work}/R.json" "${work}/racks.json" "${work}/R-racks.json"
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); r["scheduling"]=json.load(open(sys.argv[2])); json.dump(r,open(sys.argv[3],"w"))' \
	"${work}/R.json" "${work}/scheduling.json" "${work}/R-sockets.json"

cat > "${work}/inner.sh" <<EOF
set -euo pipefail
work="${work}"
$(declare -f pass fail)
EOF
cat >> "${work}/inner.sh" <<'EOF'
export FLUX_QFW_BACKEND=mock FLUX_QFW_MOCK_DIR="${work}/mock"
load_graph() {
	flux module remove -f sched-fluxion-qmanager; flux module remove -f sched-fluxion-feasibility
	flux module remove -f sched-fluxion-resource; flux module remove -f sched-simple; flux module remove -f resource
	printf '[resource]\nnoverify = true\nnorestrict = true\npath = "%s"\n[sched-fluxion-resource]\nmatch-format = "rv1"\n[sched-fluxion-qmanager]\nqueue-policy = "coschedule"\n' "$1" | flux config load
	flux module load resource monitor-force-up
	flux module load sched-fluxion-resource
	flux module load sched-fluxion-qmanager
	flux queue start --all --quiet
}

load_graph "${work}/R-racks.json"
flux resource list -s free -no '{nnodes} {ncores}' | grep -q '^2 8$' || fail "resources: $(flux resource list -s free -no '{nnodes} {ncores}')"
# --qpu nwqsim defaults to one qubit, whose size Fluxion's find omits as
# the JGF default, so this also checks flux-qfw reads an absent size as 1.
python3 -m flux_qfw.cli devices | grep -q '^nwqsim qpus=1 qubits=1$' || fail "devices"
pass "Fluxion loaded the rack graph: 2 nodes, 8 cores, the device"

flux run -N2 -n4 hostname > "${work}/plain.out" 2>&1 || { cat "${work}/plain.out"; fail "a plain job did not run on the rack graph"; }
[ "$(sort -u "${work}/plain.out" | wc -l)" = 1 ] && pass "a plain flux run schedules through the rack level"

id=$(flux submit -N2 -n2 --qfw-qpu=nwqsim sh -c 'echo "rank $FLUX_TASK_RANK $QFW_RESERVATIONS"')
flux job wait-event -t 60 "$id" clean >/dev/null
flux job attach "$id" > "${work}/hyb.out" 2> "${work}/hyb.log" || { cat "${work}/hyb.out" "${work}/hyb.log"; fail "hybrid job failed"; }
grep -Eq '^rank 0 \[\["nwqsim","[0-9]+"\]\]$' "${work}/hyb.out" && grep -Eq '^rank 1 \[\["nwqsim","[0-9]+"\]\]$' "${work}/hyb.out" \
	|| { cat "${work}/hyb.out"; fail "hybrid job output"; }
flux job info "$id" R | jq -e '[.scheduling.graph.nodes[].metadata.paths.containment] | (map(select(test("/rack[0-9]+/fake[AB]/core"))) | length > 0) and (map(select(test("qpu"))) | length == 1)' >/dev/null \
	|| { flux job info "$id" R | jq -c '[.scheduling.graph.nodes[].metadata.paths.containment]'; fail "job R"; }
pass "a two-node hybrid job ran on the rack graph; its R carries rack-level cores and the qpu"

# the socket level: flux-qfw copes, plain flux-core requests do not
flux cancel --all >/dev/null 2>&1 || true
load_graph "${work}/R-sockets.json"
flux run --dry-run -N2 -n2 --qfw-qpu=nwqsim hostname | jq -e '.resources[0].with[0].type == "socket" and .resources[1].type == "qdevice_nwqsim"' >/dev/null \
	|| fail "the CLI plugin did not mirror the socket level into the request"
pass "with sockets, flux-qfw names the socket level in a hybrid request"
id=$(flux submit -N2 -n2 --qfw-qpu=nwqsim sh -c 'echo "rank $FLUX_TASK_RANK ok"')
flux job wait-event -t 60 "$id" clean >/dev/null
flux job attach "$id" 2>/dev/null | grep -q '^rank 1 ok$' || fail "hybrid job on the socket graph"
pass "with sockets, a hybrid job still runs"
if flux run -N2 -n4 hostname >/dev/null 2>"${work}/denied.log"; then
	fail "a plain flux run -N on the socket graph unexpectedly matched; Fluxion's with-semantics changed, revisit the default"
fi
grep -q 'match error' "${work}/denied.log" || { cat "${work}/denied.log"; fail "unexpected failure mode"; }
pass "with sockets, a plain flux run -N is denied (Fluxion: with means direct child); sockets stay off by default"
echo "test_qfw_scheduling_graph: all passed"
EOF
timeout 240 flux start -s2 bash "${work}/inner.sh" 2>&1 | grep -v 'broker\.\(info\|err\|debug\)\|^Sep [0-9]\|^flux-start'
