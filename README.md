# QFw-Flux Environment

A Docker Compose [Flux Framework] cluster for [QFw]. Fluxion (the
`hold` branch of [flux-sched]) schedules each QPM as a device; [flux-qfw]
adds `--qfw-qpu` to `flux submit`; the `qfw-service` broker module runs the
QFw service plane. One Flux job gets nodes and a QPM together.

## Build

```bash
cd QFw-Flux-Cluster
./do_configure.sh            # detects ../flux-sched and ../flux-qfw; --help for options
./do_build.sh
```

## Start

```bash
./do_startup.sh              # nine brokers (flux-lead + c1-8), test users, site config
./do_ssh.sh                  # flux-lead (rank 0) as root; ./do_ssh.sh c1 for a node
./do_stop.sh                 # add `delete` to remove volumes
./do_restart.sh              # after editing flux/conf.d; --force-recreate after image or mount changes
```

## Look around

Inside `flux-lead`:

```bash
# See resources
flux resource list

flux-qfw devices                         # the QPMs Fluxion schedules
flux kvs get resource.R | jq -r '.scheduling.graph.nodes[].metadata.paths.containment'   # cluster/rack/node/core and qdevice/qpu
flux module list                         # qfw-service among the broker modules
qfw-site-services status                 # "none configured": nothing persistent runs here
flux-qfw sessions                        # external-queue pairs in flight (scout, session, hold)
flux config get qfw                      # devices, scopes, queues, launch agent
cat ~/.qfw/device-access.yaml            # your device access; qpu-users.json beside it holds your key
flux queue status
```

## Submit a hybrid job

```bash
source /opt/openqse/qfw/bin/qfw-activate --venv /opt/openqse/qfw-venv
export QFW_SHARED_ROOT=/workspace/qfw-container-base QFW_RUN_BASE_DIR=/workspace/qfw-container-base/qfw-runs
cd "${QFW_SHARE_DIR}/examples"

# a simulator: the job runs NWQ-Sim on its own two nodes
flux submit -N2 -n8 -t 10m --qfw-qpu=nwqsim --qfw-max-qubits=5 ./qfw_qiskit_simple.sh --backend nwqsim 5

# a real device: the job runs the IQM client itself, with your ~/.qfw credentials
flux submit -N1 -n4 -t 10m --qfw-qpu=iqm-ornl-20q --qfw-max-qubits=5 --qfw-max-shots=1024 \
    ./qfw_qiskit_simple.sh --backend iqm 5

flux jobs -a                             # a second job on the same device waits in SCHED
flux job attach $(flux job last)         # flux-qfw: exports / reserved / released lines
flux run --dry-run -N2 -n2 --qfw-qpu=nwqsim hostname | jq '.resources, .attributes.system.qfw'
```

```bash
# a device behind a queue the site does not control (fake-iqm stands in for
# one): the same command submits a pair, a scout job holding the qpu and
# this job held until the scout has a session; then both start together
FLUX_QFW_BACKEND=mock flux submit -N1 -n4 --qfw-qpu=fake-iqm sleep 30
flux-qfw sessions                        # scout RUN -> session queued -> released
```

`-N` is required, and on the defw backend so is a time limit (`-t`): QFw
budgets quantum time as walltime minus classical runtime and overhead, and
rejects a reservation that has no budget left (`invalid-walltime`). The mock
backend does not check. Other options: `--qfw-qpus`, `--qfw-circ-count`,
`--qfw-max-depth`, `--qfw-one-q-gates`, `--qfw-two-q-gates`,
`--qfw-measurements`, `--qfw-workload-kind`, `--qfw-scope site|job`,
`--qfw-queue owned|external`,
`--qfw-no-reserve`. Credentials: `~/.qfw/device-access.yaml` and
`~/.qfw/qpu-users.json`, yours, mode 0600, seeded by provisioning; see
[IQM-ACCESS.md](IQM-ACCESS.md). The site holds no keys. Test users cannot
submit jobs yet (guest job execution is not configured).

## Demo and tests

```bash
./do_demo.sh                             # guided tour, mock backend; --dry-run prints the commands
./do_test.sh                             # the same as assertions; --plugins adds flux-qfw's suite
test_scripts/test_qfw_service_module.sh  # the service-plane module, anywhere flux-core is installed
test_scripts/test_qfw_scheduling_graph.sh # the rack graph in Fluxion, plain and hybrid jobs; the socket caveat
test_scripts/test_qfw_service_topology.sh
test_scripts/test_qfw_site_services.sh
```

## Change things

```bash
vi flux/conf.d/system.toml       # nodes ([[resource.config]]), queues, Fluxion options
vi flux/conf.d/qfw.toml          # devices: scope job (default) or site (host of its QPM); queue owned or external
vi flux/generate-scheduling.py   # DEFAULT_QPUS: the QPMs Fluxion schedules (or QFW_QPUS in .env)
vi .env                          # QFW_RACKS="c[1-4] flux-lead,c[5-8]"  (then --force-recreate)
./do_restart.sh                  # every file the brokers read is bind-mounted
qfw-site-services restart --target nwqsim
flux module remove qfw-service && flux module load qfw-service   # one rank
```

A new QPM needs both `DEFAULT_QPUS` (the device) and a `[qfw.qpm.<id>]`
table (the service; `host` is normally `flux-lead`). A new node needs a
Compose service, `[bootstrap] hosts`, and the `[[resource.config]]` tables.

## How it works

- `flux/generate-scheduling.py` runs on `flux-lead` at every start. From
  flux-core's R (`flux R parse-config` on `[[resource.config]]`) it builds
  the graph the way flux-sched's own graphs look, `cluster -> rack -> node
  -> core` (one rack unless `QFW_RACKS` says otherwise), adds one
  `qdevice_<id> -> qpu` subtree per QPM beside the racks (flux-qfw's
  `add_devices_to_graph`, the code behind `flux-qfw add`; plain JGF, no
  scheduler fork needed for the graph), and writes the file
  `flux/conf.d/scheduling.toml` points the broker at. `flux-qfw add <id>`
  without `--r` adds a device to the running instance instead, through
  Fluxion's `add_subgraph` RPC.
  `QFW_SOCKETS_PER_NODE=N` adds a socket level, but Fluxion's `with` means
  direct child: the flat `node -> slot -> core` request flux-core builds
  cannot pass a socket, so plain jobs are denied on such a graph (flux-qfw
  mirrors the levels for its own hybrid jobs). Off by default for that
  reason; making Fluxion traverse unrequested levels is a fork change.
- flux-qfw's CLI plugin adds the device as a second `resources` entry;
  Fluxion matches nodes and device in one traversal. Its shell plugin
  reserves the QPM at `shell.init` and releases at `shell.exit`.
- Every device is job-scoped (`flux/conf.d/qfw.toml`): nothing persistent,
  no site credentials. The job's shell exports `QFW_SIMULATOR_NODES` (the
  job's hosts), PRRTE's launch agent, and `QFW_QPU_SCOPE=job`; QFw's
  application-scoped mode starts the directory, QPM, and, for a simulator,
  the DVM on the job's nodes, as the user, reading the user's
  `~/.qfw/device-access.yaml`. The device vertex only limits how many jobs
  hold the device at once.
- Opt-in site scope: a site that fronts a device with its own service
  account sets `scope = "site"`, a host, and `directory`. Then
  `flux/modules/qfw-service.py`, a Python broker module loaded by
  `flux/modprobe/` only when such an entry exists, runs those services as
  broker children on that rank, health-checks, retries with backoff, answers
  `qfw-service.*` RPCs, and stops at unload; the job shell reserves the QPM
  at start and releases at exit. `qfw-site-services` is its client.
- A device behind a queue the site does not control sets
  `queue = "external"` (`fake-iqm` here, standing in for a vendor machine).
  For an owned device a grant from Fluxion is readiness, so co-allocating
  nodes and device is right; for an external one the job would start and
  wait on the vendor. So the same `flux submit --qfw-qpu` submits a pair,
  the way the `hold` branch is meant to be used: a **scout job** (one core
  plus the exclusive `qpu`, so it queues on the device and runs only while
  it holds a lease) and the user's job, **held** (`attributes.system.hold`)
  with no device entry, whose nodes Fluxion's `coschedule` policy reserves
  each loop without starting it. The scout, running as the user, opens a
  session on the device's queue, memos the reservation onto its partner,
  releases the hold, and keeps the device and the session until the partner
  ends. `flux-qfw sessions` shows the pairs. The mock backend's session
  takes `FLUX_QFW_MOCK_SESSION_DELAY` seconds (5); the `defw` backend has
  no session support yet.
- `flux/flux-launch-agent` is PRRTE's `plm_ssh_agent`: a DVM's daemons are
  started on their hosts with `flux exec`, not ssh. In a job, that is the
  job's nodes; sshd stays only as a fallback (`launch-agent = ""`).
- Two flux-core drop-ins: `flux/modprobe/rc1.d/qfw-start-queues.py` starts
  the queues at boot (flux-core brings them up stopped);
  `flux/shell/lua.d/qfw-cpu-affinity.lua` turns affinity off (core ids are
  synthetic, `noverify`).

## Next steps

1. Verify the job-scoped path on the cluster: `test_scripts/test_qfw_nwqsim_dvm.sh`
   (a job's own DVM through `flux exec`), then the two submits above, which
   need QFw to resolve `service.device-access-config: ${QFW_DEVICE_ACCESS_CFG}`
   from site.yaml.
2. Multi-user: `flux exec` in the launch agent runs as the instance owner.
   For users, submit with `flux batch` so the job is its own instance, owned
   by the user, and the agent runs inside it unchanged. Guest job execution
   (flux-security, IMP) is what lets test users submit at all.
3. Sessions on a real vendor queue: the hold, the scout and the release
   work against the mock backend's queue (`fake-iqm`); the `defw` backend
   needs `open_session`/`session_status`/`close_session` against a QPM
   that fronts a vendor queue, and a policy for when to hold a footprint
   when the vendor's wait is long.
4. A Flux launch mode in QFw (`flux run -o pmi=pmix`), removing PRRTE.

## Configuration

| File | Installed at |
| --- | --- |
| `flux/conf.d/*.toml` | `/etc/flux/system/conf.d` |
| `flux/generate-scheduling.py` | `/usr/local/libexec/flux-qfw-cluster/` |
| `flux/modules/qfw-service.py` | `/usr/local/lib/flux/modules` (`FLUX_MODULE_PATH_PREPEND`) |
| `flux/modprobe/modprobe.d`, `rc1.d` | `/etc/flux/modprobe/` |
| `flux/flux-launch-agent` | `/usr/local/libexec/flux-qfw-cluster/` |
| `flux/shell/lua.d/qfw-cpu-affinity.lua` | `/etc/flux/shell/lua.d/` |
| `docker-entrypoint.sh`, `tools/qfw-site-services` | `/usr/local/bin`, `/usr/local/sbin` |
| `config/site.yaml` | `/etc/openqse/qfw/` |
| `config/device-access.yaml`, `config/qpu-users.json` | `~/.qfw/` of every user and root, 0600, seeded once by provisioning |

All are baked into the image and bind-mounted from here. Shared paths:
`/workspace/qfw-container-base` (`--prefix`, default `./shared-dir`),
`/mnt` (`./shared-dir`), `/data`, `/root/.ssh`. Mounts carry `:z` for
SELinux; on NFS label the directory yourself and drop the suffix.

## Troubleshooting

```bash
docker compose --env-file qfw-install.env ps -a      # an exited broker
docker logs flux-lead 2>&1 | tail -30                 # entrypoint, rc1, module load
docker logs flux-lead 2>&1 | grep 'scheduling key written'
flux queue start --all                                # "queue stopped": containers predate the drop-in
flux-qfw devices                                      # "no QPM 'x' in the resource graph"
./do_restart.sh --force-recreate                      # fake hosts in flux resource list, old mounts, old image
./do_stop.sh delete && ./do_startup.sh                # full reset
```

More: [walkthrough](docs/walkthrough.md), the
[notebook tutorial](https://github.com/converged-computing/Qfw-flux-tutorial)
(the same steps in one container built on this image),
[recipes](docs/recipes/README.md),
[TESTING.md](TESTING.md) (QRMI/QDMI shim, developer QFw override),
[IQM-ACCESS.md](IQM-ACCESS.md), `man 8 qfw-site-services`.

[Flux Framework]: https://github.com/flux-framework/flux-core
[flux-sched]: https://github.com/vsoch/flux-sched/tree/hold
[flux-qfw]: https://github.com/converged-computing/flux-qfw
[QFw]: https://github.com/openQSE/QFw
