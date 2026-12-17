#!/bin/bash
# Live check of the job-scoped simulator path on the cluster: a two-node
# hybrid job on the nwqsim device starts its own PRTE DVM on its own nodes
# (QFW_SIMULATOR_NODES, exported by flux-qfw's shell plugin), with the daemons
# launched through flux/flux-launch-agent (flux exec, no ssh), runs a two-rank
# NWQ-Sim circuit on it, and tears it down. No persistent simulator anywhere.
#
# Run from the host with the cluster up: test_scripts/test_qfw_nwqsim_dvm.sh

set -euo pipefail

lead="${QFW_FLUX_CONTROLLER:-flux-lead}"

docker exec "${lead}" flux-qfw devices | grep -q '^nwqsim qpus=' || { echo "nwqsim is not a scheduled device" >&2; exit 1; }
if docker exec "${lead}" qfw-site-services status --json 2>/dev/null | grep -q '"nwqsim"'; then
	echo "nwqsim must be job-scoped, not a site service" >&2
	exit 1
fi

id="$(docker exec "${lead}" flux submit -N2 -n2 -t 10m --qfw-qpu=nwqsim bash -lc '
set -e
module load libfabric openmpi nwqsim
echo "scope=$QFW_QPU_SCOPE nodes=$QFW_SIMULATOR_NODES agent=$PRTE_MCA_plm_ssh_agent"
uri="/tmp/dvm-uri-${FLUX_JOB_ID}"
prte --allow-run-as-root --daemonize --host "${QFW_SIMULATOR_NODES}" --report-uri "${uri}"
for i in $(seq 1 60); do [ -s "${uri}" ] && break; sleep 1; done
[ -s "${uri}" ] || { echo "DVM did not report a URI"; exit 1; }
prun --allow-run-as-root --dvm "file:${uri}" --map-by ppr:1:node --np 2 \
  /opt/openqse/nwqsim/bin/circuit_runner.nwqsim \
  --qasm_string $'"'"'OPENQASM 2.0;\ninclude "qelib1.inc";\nqreg q[20];\ncreg c[20];\nh q[0];\nmeasure q -> c;\n'"'"' \
  --shots 16 --backend MPI --verbose
pterm --dvm "file:${uri}" || true
rm -f "${uri}"
')"
docker exec "${lead}" flux job wait-event -t 300 "${id}" clean >/dev/null
output="$(docker exec "${lead}" flux job attach "${id}" 2>&1)" || { echo "${output}"; echo "job ${id} failed" >&2; exit 1; }

grep -q '^scope=job nodes=c[0-9],c[0-9] agent=.*flux-launch-agent$' <<<"${output}" || { echo "${output}"; echo "shell plugin exports missing" >&2; exit 1; }
grep -q 'nqubits:20' <<<"${output}"
grep -q 'n_nodes:2' <<<"${output}"
grep -q 'Measurement (tests=16)' <<<"${output}"

# nothing of it survives the job: the compute nodes are free again
docker exec "${lead}" flux resource list -s free -no '{nodelist}' | grep -q 'c\[1-8\]'

echo "NWQSim per-job DVM through flux exec passed"
