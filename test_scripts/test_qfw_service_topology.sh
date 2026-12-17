#!/bin/bash
# Static checks of the cluster topology: nine brokers (flux-lead and c1-c8),
# one queue, no dedicated service nodes; the QFw service plane on flux-lead;
# the QPM device list and the service list naming the same QPMs; and the
# drop-ins wired into the image and the compose file.

set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
flux_config="${repo_dir}/flux/conf.d/system.toml"
scheduling_config="${repo_dir}/flux/conf.d/scheduling.toml"
qfw_config="${repo_dir}/flux/conf.d/qfw.toml"
generator="${repo_dir}/flux/generate-scheduling.py"
compose_config="${repo_dir}/docker-compose.yml"
user_profile="${repo_dir}/config/qfw-user-profile.sh"

# nine brokers, and nothing else
for node in flux-lead c1 c2 c3 c4 c5 c6 c7 c8; do
	grep -q "^  ${node}:$" "${compose_config}"
done
[[ "$(grep -c '^    container_name: ' "${compose_config}")" -eq 9 ]]
if grep -Eq 'nwqsim-head|nwqsim-worker|iqm-head|shim-head|fake-iqm-head' "${compose_config}" "${flux_config}"; then
	echo "dedicated service nodes must not exist" >&2
	exit 1
fi

# [[resource.config]] tables in conf.d/system.toml replace slurm.conf NodeName
# lines; one queue replaces the partitions
grep -q '^\[\[resource.config\]\]$' "${flux_config}"
grep -q '^hosts = "flux-lead,c\[1-8\]"$' "${flux_config}"
grep -q '^hosts = "c\[1-8\]"$' "${flux_config}"
grep -q '^properties = \["normal"\]$' "${flux_config}"
grep -q '^\[queues.normal\]$' "${flux_config}"
grep -q '^exclude = "flux-lead"$' "${flux_config}"
if grep -q '^\[queues.qfw-services\]' "${flux_config}"; then
	echo "the qfw-services queue must not exist" >&2
	exit 1
fi

# no device is pinned to a host, no site credentials; fake-iqm is the one
# external-queue device (scout pairs), the rest are job-scoped
python3 - "${qfw_config}" "${generator}" <<'PY'
import re
import sys
import tomllib

with open(sys.argv[1], "rb") as fh:
    qfw = tomllib.load(fh)["qfw"]
assert "directory" not in qfw, "no site services by default"
for sid, spec in qfw["qpm"].items():
    assert "host" not in spec, (sid, spec)
    if sid == "fake-iqm":
        assert spec.get("scope") == "site", (sid, spec)
        assert spec.get("queue") == "external", (sid, spec)
    else:
        assert spec.get("scope") == "job" and "queue" not in spec, (sid, spec)
assert qfw["launch-agent"].endswith("/flux-launch-agent"), qfw["launch-agent"]
with open(sys.argv[2]) as fh:
    defaults = re.search(r"DEFAULT_QPUS = \[(.*?)\]", fh.read(), re.S).group(1)
devices = {item.split("=")[0] for item in re.findall(r'"([^"]+)"', defaults)}
assert devices == set(qfw["qpm"]), (devices, set(qfw["qpm"]))
print("devices and [qfw.qpm] tables agree; no host pins, no credentials")
PY

# the scheduling key comes from the generator, loaded through scheduling.toml
grep -q '^scheduling = "/etc/flux/system/shared/scheduling.json"$' "${scheduling_config}"
if grep -q '^scheduling = ' "${flux_config}"; then
	echo "[resource] scheduling must live in scheduling.toml, not system.toml" >&2
	exit 1
fi
grep -q '^COPY flux/generate-scheduling.py /usr/local/libexec/flux-qfw-cluster/generate-scheduling.py$' "${repo_dir}/Dockerfile"
grep -q '^  - ./flux/generate-scheduling.py:/usr/local/libexec/flux-qfw-cluster/generate-scheduling.py:ro,z$' "${compose_config}"
grep -q '^  - ./docker-entrypoint.sh:/usr/local/bin/docker-entrypoint.sh:ro,z$' "${compose_config}"

# flux-core drop-ins: queues start at boot, cpu-affinity off; baked and mounted
for dropin in flux/modprobe/rc1.d/qfw-start-queues.py flux/shell/lua.d/qfw-cpu-affinity.lua; do
	[[ -r "${repo_dir}/${dropin}" ]]
	grep -q "^COPY ${dropin} /etc/${dropin}$" "${repo_dir}/Dockerfile"
	grep -q "^  - ./${dropin}:/etc/${dropin}:ro,z$" "${compose_config}"
done
grep -q 'flux queue start --all' "${repo_dir}/flux/modprobe/rc1.d/qfw-start-queues.py"
grep -q 'needs_config=\["queues"\]' "${repo_dir}/flux/modprobe/rc1.d/qfw-start-queues.py"
grep -q '"cpu-affinity"\] = "off"' "${repo_dir}/flux/shell/lua.d/qfw-cpu-affinity.lua"

grep -q '^set root /opt/qfw/openmpi$' "${repo_dir}/modulefiles/openmpi"
if grep -q 'QFW_SIMULATOR_NODES' "${user_profile}"; then
	echo "simulator nodes come from the job, not the profile" >&2
	exit 1
fi

normal_block="$(grep -B1 '^properties = \["normal"\]$' "${flux_config}")"
grep -q '^hosts = "c\[1-8\]"$' <<<"${normal_block}"
if grep -q 'flux-lead' <<<"${normal_block}"; then
	echo "flux-lead leaked into the normal queue" >&2
	exit 1
fi

echo "QFw service topology configuration passed"
