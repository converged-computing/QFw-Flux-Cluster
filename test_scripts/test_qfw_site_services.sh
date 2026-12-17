#!/bin/bash
# Offline checks of the service plane wiring: the qfw-site-services client's
# dry-run plan against flux/conf.d/qfw.toml, and the consistency of that
# table with the rest of the cluster. Needs no Flux; the live module test is
# test_qfw_service_module.sh.

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command="${script_dir}/tools/qfw-site-services"
export QFW_FLUX_CONFIG="${script_dir}/flux/conf.d/qfw.toml"
temporary="$(mktemp -d)"
trap 'rm -rf "${temporary}"' EXIT

python3 -m py_compile "${script_dir}/flux/modules/qfw-service.py" \
	"${script_dir}/flux/modprobe/rc1.d/qfw-service-load.py" "${command}"
rm -rf "${script_dir}/flux/modules/__pycache__" "${script_dir}/flux/modprobe/rc1.d/__pycache__" \
	"${script_dir}/tools/__pycache__"

# the cluster's own config: every device job-scoped, no site services
"${command}" --dry-run start >"${temporary}/start.out"
grep -q '^QFw site services: none configured' "${temporary}/start.out"
"${command}" --dry-run status --json >"${temporary}/status.json"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["state"]=="none" and d["services"]=={}, d' "${temporary}/status.json"

# a site that opts devices in: the plan, its order, targets and aliases
cat >"${temporary}/site.toml" <<'EOF'
[qfw]
directory = "flux-lead"
[qfw.qpm.nwqsim]
scope = "job"
[qfw.qpm.iqm-ornl-20q]
host = "flux-lead"
[qfw.qpm.shim-ornl-20q]
scope = "site"
host = "c1"
[qfw.qpm.fake-iqm]
host = "flux-lead"
EOF
export QFW_FLUX_CONFIG="${temporary}/site.toml"
"${command}" --dry-run start >"${temporary}/start.out"
grep -q '^flux-lead: qfw-service.start directory$' "${temporary}/start.out"
grep -q '^flux-lead: qfw-service.start iqm-ornl-20q$' "${temporary}/start.out"
grep -q '^c1: qfw-service.start shim-ornl-20q$' "${temporary}/start.out"
grep -q '^flux-lead: qfw-service.start fake-iqm$' "${temporary}/start.out"
grep -q 'QFw site services are ready' "${temporary}/start.out"
grep -q 'start nwqsim$' "${temporary}/start.out" && { echo 'a job-scoped device must not be a service' >&2; exit 1; }
[[ "$(grep -n 'start directory$' "${temporary}/start.out" | cut -d: -f1)" -lt \
   "$(grep -n 'start iqm-ornl-20q$' "${temporary}/start.out" | cut -d: -f1)" ]]

"${command}" --dry-run stop >"${temporary}/stop.out"
directory_line="$(grep -n 'stop directory$' "${temporary}/stop.out" | cut -d: -f1)"
for qpm in iqm-ornl-20q shim-ornl-20q fake-iqm; do
	line="$(grep -n "stop ${qpm}$" "${temporary}/stop.out" | cut -d: -f1)"
	[[ "${line}" -lt "${directory_line}" ]]
done

for target in directory iqm shim fake-iqm iqm-ornl-20q; do
	"${command}" --dry-run start --target "${target}" >"${temporary}/start-${target}.out"
	[[ "$(wc -l <"${temporary}/start-${target}.out")" -eq 2 ]]
done
grep -q 'flux-lead: qfw-service.start iqm-ornl-20q' "${temporary}/start-iqm.out"
if "${command}" --dry-run status --target missing >/dev/null 2>&1; then
	echo "unknown target unexpectedly succeeded" >&2
	exit 1
fi
export QFW_FLUX_CONFIG="${script_dir}/flux/conf.d/qfw.toml"

# every scheduled device has a [qfw.qpm] table, none needs a site service
# (job-scoped or external queue), and no site credentials exist in the image
python3 - "${script_dir}" <<'PY'
import re
import sys
import tomllib

repo = sys.argv[1]
with open(f"{repo}/flux/conf.d/qfw.toml", "rb") as fh:
    qfw = tomllib.load(fh)["qfw"]
with open(f"{repo}/flux/generate-scheduling.py") as fh:
    defaults = re.search(r"DEFAULT_QPUS = \[(.*?)\]", fh.read(), re.S).group(1)
devices = {item.split("=")[0] for item in re.findall(r'"([^"]+)"', defaults)}
assert set(qfw["qpm"]) == devices, (sorted(qfw["qpm"]), sorted(devices))
for sid, spec in qfw["qpm"].items():
    assert "host" not in spec, (sid, spec)
    assert spec.get("scope") == "job" or spec.get("queue") == "external", (sid, spec)
assert "directory" not in qfw, "no site directory service by default"
print("qfw.toml: no device needs a site service; no credentials in the image")
PY
if grep -q '^COPY.*\(qpu-users.json\|device-access.yaml\)' "${script_dir}/Dockerfile"; then
	echo "the image must not carry credentials or device-access files" >&2
	exit 1
fi
grep -q '/etc/openqse/qfw/device' "${script_dir}/tools/provision-qfw-cluster.sh" && { echo "provisioning must not install root-owned device files" >&2; exit 1; }
grep -q '"${home}/.qfw"' "${script_dir}/tools/provision-qfw-cluster.sh"
grep -q 'QFW_DEVICE_ACCESS_CFG="${HOME}/.qfw/device-access.yaml"' "${script_dir}/config/qfw-user-profile.sh"
grep -q 'device-access-config: ${QFW_DEVICE_ACCESS_CFG}' "${script_dir}/config/site.yaml"

grep -q '^COPY flux/modules/qfw-service.py /usr/local/lib/flux/modules/qfw-service.py$' "${script_dir}/Dockerfile"
grep -q '^ENV FLUX_MODULE_PATH_PREPEND=/usr/local/lib/flux/modules$' "${script_dir}/Dockerfile"
grep -q '^COPY flux/flux-launch-agent /usr/local/libexec/flux-qfw-cluster/flux-launch-agent$' "${script_dir}/Dockerfile"
bash -n "${script_dir}/flux/flux-launch-agent"
grep -q '^COPY flux/modprobe/modprobe.d/qfw.toml /etc/flux/modprobe/modprobe.d/qfw.toml$' "${script_dir}/Dockerfile"
grep -q '^COPY flux/modprobe/rc1.d/qfw-service-load.py /etc/flux/modprobe/rc1.d/qfw-service-load.py$' "${script_dir}/Dockerfile"
grep -q '^  - ./flux/modules:/usr/local/lib/flux/modules:ro,z$' "${script_dir}/docker-compose.yml"
grep -q '^  - ./flux/flux-launch-agent:/usr/local/libexec/flux-qfw-cluster/flux-launch-agent:ro,z$' "${script_dir}/docker-compose.yml"
grep -q '^  - ./flux/modprobe/modprobe.d/qfw.toml:/etc/flux/modprobe/modprobe.d/qfw.toml:ro,z$' "${script_dir}/docker-compose.yml"
grep -q '^  - ./flux/modprobe/rc1.d/qfw-service-load.py:/etc/flux/modprobe/rc1.d/qfw-service-load.py:ro,z$' "${script_dir}/docker-compose.yml"

echo "qfw-site-services dry-run lifecycle passed"
