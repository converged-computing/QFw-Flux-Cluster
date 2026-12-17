#!/bin/bash
# Live test of the qfw-service broker module and its client, in a throwaway
# single-broker instance with stub QFw managers, so it runs anywhere flux-core
# is installed (this repository's devcontainer, or flux-lead). The stubs
# imitate qfw-dir-svc and qfw-qpm-svc: start writes a ready marker and prints
# the manager document, status reports it, stop removes it.
#
#   test_scripts/test_qfw_service_module.sh
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d /tmp/qfw-service-test.XXXXXX)"
trap 'rm -rf "${work}"' EXIT
host="$(hostname)"

# -- stub QFw installation ---------------------------------------------------
mkdir -p "${work}/qfw/bin" "${work}/run" "${work}/shared" "${work}/conf"
cat > "${work}/qfw/bin/qfw-activate" <<'EOF'
# stub qfw-activate: put the managers on PATH, as the real one does, and
# record that it was sourced with --venv
export PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd):${PATH}"
export QFW_STUB_ACTIVATED="$2"
EOF
for tool in qfw-dir-svc qfw-qpm-svc; do
	cat > "${work}/qfw/bin/${tool}" <<'EOF'
#!/bin/bash
# stub manager: start|status|stop --run-dir DIR [...]
action="$1"; shift
run_dir=""
while [ $# -gt 0 ]; do case "$1" in --run-dir) run_dir="$2"; shift 2;; *) shift;; esac; done
[ -n "${run_dir}" ] || { echo "no --run-dir" >&2; exit 2; }
mkdir -p "${run_dir}"
[ -n "${QFW_STUB_ACTIVATED:-}" ] || { echo "qfw-activate was not sourced" >&2; exit 3; }
case "${action}" in
start)
	[ ! -e "$(dirname "$0")/../refuse" ] || { echo "stub refuses to start"; exit 1; }
	echo "started" > "${run_dir}/ready"
	echo "{\"state\": \"ready\", \"run_dir\": \"${run_dir}\", \"site_config\": \"${QFW_SITE_CONFIG:-}\", \"simulator_nodes\": \"${QFW_SIMULATOR_NODES:-}\", \"modulepath\": \"${MODULEPATH:-}\", \"launch_agent\": \"${PRTE_MCA_plm_ssh_agent:-}\"}"
	;;
status)
	if [ -f "${run_dir}/ready" ]; then echo "{\"state\": \"ready\"}"; else echo "{\"state\": \"stopped\"}"; exit 1; fi
	;;
stop)
	rm -f "${run_dir}/ready"; echo "{\"state\": \"stopped\"}"
	;;
esac
EOF
	chmod 0755 "${work}/qfw/bin/${tool}"
done

cat > "${work}/conf/qfw.toml" <<EOF
[qfw]
prefix = "${work}/qfw"
venv = "${work}/venv"
site-config = "${work}/site.yaml"
shared-root = "${work}/shared"
run-root = "${work}/run"
start-timeout = 20
autostart = true
launch-agent = "${repo}/flux/flux-launch-agent"
directory = "${host}"
[qfw.qpm.stubqpm]
host = "${host}"
simulator-nodes = "${host},other"
[qfw.qpm.jobsim]
scope = "job"
EOF

# A modprobe directory like the image's, but with the module entry pointing
# at this checkout, so boot-time loading works with no FLUX_MODULE_PATH at
# all (the rc1 drop-in checks the same file). FLUX_MODULE_PATH_PREPEND is set
# only so `flux module load qfw-service` by name works inside the test.
mkdir -p "${work}/modprobe/modprobe.d" "${work}/modprobe/rc1.d"
sed "s#/usr/local/lib/flux/modules/qfw-service.py#${repo}/flux/modules/qfw-service.py#" \
	"${repo}/flux/modprobe/modprobe.d/qfw.toml" > "${work}/modprobe/modprobe.d/qfw.toml"
cp "${repo}/flux/modprobe/rc1.d/qfw-service-load.py" "${work}/modprobe/rc1.d/"
export QFW_SERVICE_MODULE="${repo}/flux/modules/qfw-service.py"
export FLUX_MODPROBE_PATH_APPEND="${work}/modprobe"
export FLUX_MODULE_PATH_PREPEND="${repo}/flux/modules"
export QFW_FLUX_CONFIG="${work}/conf/qfw.toml"
export QFW_SITE_SERVICES_ALLOW_USER=1
client="${repo}/tools/qfw-site-services"
pass() { echo "ok - $*"; }
fail() { echo "not ok - $*" >&2; exit 1; }

cat > "${work}/inner.sh" <<EOF
set -euo pipefail
work="${work}"; client="${client}"; host="${host}"; repo="${repo}"
$(declare -f pass fail)
EOF
cat >> "${work}/inner.sh" <<'EOF'
# the rc1 drop-in loaded the module because the config has [qfw]
flux module list | grep -q '^qfw-service' || fail "qfw-service was not loaded at boot"
pass "modprobe loaded qfw-service from the [qfw] config table"

# autostart: the directory first, then the qpm once the directory is ready
for i in $(seq 1 30); do
	"${client}" status --json > "${work}/status.json" 2>/dev/null || true
	python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d["state"]=="up" else 1)' "${work}/status.json" && break
	sleep 1
done
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["state"]=="up", d; assert set(d["services"])=={"directory","stubqpm"}, d' "${work}/status.json" \
	|| { cat "${work}/status.json"; fail "services did not come up on their own"; }
[ -f "${work}/run/directory/ready" ] && [ -f "${work}/run/qpm/stubqpm/ready" ] || fail "stub markers missing"
pass "both services autostarted as children of the broker"
grep -q jobsim "${work}/status.json" && fail "a job-scoped device must not be run as a service"
pass "the job-scoped device is not a service"

python3 - "${work}/status.json" "${work}" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); detail = d["services"]["stubqpm"]["detail"]
assert detail["site_config"] == sys.argv[2] + "/site.yaml", detail
assert detail["simulator_nodes"].startswith(sys.argv[2].split("/")[-1]) or "other" in detail["simulator_nodes"], detail
PY
pass "the QPM was started through qfw-activate with the site config and simulator nodes"

python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["services"]["stubqpm"]["detail"]["launch_agent"].endswith("flux-launch-agent"), d' "${work}/status.json" \
	|| fail "PRTE_MCA_plm_ssh_agent not set for the QPM"
# the agent, called the way PRRTE's ssh PLM calls it: options, host, command line
out="$("${repo}/flux/flux-launch-agent" -x "${host}" 'echo "agent on rank $(flux getattr rank) pid $$"; exit 0')"
[[ "${out}" == "agent on rank 0 pid "* ]] || { echo "${out}"; fail "flux-launch-agent did not run the command on the host's rank"; }
"${repo}/flux/flux-launch-agent" "${host}" 'exit 7' && fail "exit status not propagated" || [ $? -eq 7 ] || fail "wrong exit status"
"${repo}/flux/flux-launch-agent" -x nosuchhost true 2>/dev/null && fail "unknown host accepted" || true
pass "flux-launch-agent runs PRRTE's launch command on the host's rank via flux exec"

"${client}" status > "${work}/status.txt"
grep -q '^QFw site services: UP$' "${work}/status.txt" && grep -q '^Directory: UP$' "${work}/status.txt" || { cat "${work}/status.txt"; fail "text status"; }
pass "text status reports UP"

"${client}" stop --target stubqpm >/dev/null
[ ! -f "${work}/run/qpm/stubqpm/ready" ] || fail "stop did not stop the qpm"
"${client}" status | grep -q '^QFw site services: DOWN$' || fail "status after stop"
[ -f "${work}/run/directory/ready" ] || fail "stopping the qpm stopped the directory"
pass "stop --target stops one service and leaves the directory alone"

"${client}" start --target stubqpm --timeout 30 | grep -q 'ready' || fail "start --target"
[ -f "${work}/run/qpm/stubqpm/ready" ] || fail "start did not start the qpm"
pass "start --target starts it again"

"${client}" restart | grep -q 'QFw site services are ready' || fail "restart"
pass "restart all stops in reverse order and starts again"

# a manager that refuses to start is reported failed, and start retries it
flux module remove qfw-service
touch "${work}/qfw/refuse"
flux module load qfw-service
for i in $(seq 1 20); do
	"${client}" status --json 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if d["services"]["stubqpm"]["module_state"]=="failed" else 1)' && break
	sleep 1
done
"${client}" status > "${work}/refused.txt"
grep -q '^QFw site services: DOWN$' "${work}/refused.txt" && grep -q 'stub refuses to start' "${work}/refused.txt" \
	|| { cat "${work}/refused.txt"; fail "a refused start should show DOWN with the manager's message"; }
pass "a refused start is reported as failed, with the reason"
rm -f "${work}/qfw/refuse"
# both refused (the stub is shared), so start all: directory, then the qpm
"${client}" start --timeout 30 | grep -q 'QFw site services are ready' || fail "start after a failure"
pass "start retries the failed services"
flux module remove qfw-service
[ ! -f "${work}/run/directory/ready" ] || fail "module remove did not stop the directory"
pass "flux module remove stops the services it started"

flux module load qfw-service
for i in $(seq 1 30); do "${client}" status 2>/dev/null | grep -q '^QFw site services: UP$' && break; sleep 1; done
"${client}" status | grep -q '^QFw site services: UP$' || fail "reload did not restart the services"
pass "flux module load starts them again"
echo "test_qfw_service_module: all passed"
EOF

timeout 300 flux start -s1 -o,--config-path="${work}/conf" bash "${work}/inner.sh" 2>&1 \
	| grep -v 'broker\.\(info\|debug\)\|^Sep [0-9]'

# boot-time loading must not depend on FLUX_MODULE_PATH: the modprobe entry
# names the file. And a broker whose module file is missing must still boot.
touch "${work}/qfw/refuse"   # keep the stubs quiet; only the module load matters here
loaded="$(env -u FLUX_MODULE_PATH_PREPEND timeout 60 flux start -s1 -o,--config-path="${work}/conf" flux module list 2>/dev/null | grep -c '^qfw-service' || true)"
[ "${loaded}" = 1 ] && pass "the module loads at boot with no FLUX_MODULE_PATH set" || fail "module not loaded without FLUX_MODULE_PATH (${loaded})"
booted="$(env -u FLUX_MODULE_PATH_PREPEND QFW_SERVICE_MODULE=/nonexistent/qfw-service.py timeout 60 flux start -s1 -o,--config-path="${work}/conf" flux getattr size 2>&1 | grep -c '^1$' || true)"
[ "${booted}" = 1 ] && pass "a broker without the module file still boots" || fail "broker did not boot without the module file"
# with only job-scoped devices there is nothing to run, so the module is not loaded
mkdir -p "${work}/jobonly"
printf '[qfw]\n[qfw.qpm.sim]\nscope = "job"\n' > "${work}/jobonly/qfw.toml"
loaded="$(timeout 60 flux start -s1 -o,--config-path="${work}/jobonly" flux module list 2>/dev/null | grep -c '^qfw-service' || true)"
[ "${loaded}" = 0 ] && pass "no module is loaded when every device is job-scoped" || fail "module loaded with nothing to run"
# an external-queue device is served by flux-qfw's scout job, not by this module
mkdir -p "${work}/extonly"
printf '[qfw]\n[qfw.qpm.ext]\nscope = "site"\nqueue = "external"\n' > "${work}/extonly/qfw.toml"
loaded="$(timeout 60 flux start -s1 -o,--config-path="${work}/extonly" flux module list 2>/dev/null | grep -c '^qfw-service' || true)"
[ "${loaded}" = 0 ] && pass "no module is loaded for an external-queue device without a host" || fail "module loaded for an external-queue device"
echo "test_qfw_service_module: boot checks passed"
