# Hybrid Scheduling Walkthrough

## Prerequisites

- The cluster is running (`./do_startup.sh`), and its queue is empty. To start
  fresh after an earlier run, without recreating the containers:

  ```bash
  flux cancel --all --user=all; flux queue idle --timeout=60
  flux job purge --force --num-limit=0; rm -f /tmp/demo-*
  ```

  Cancelling releases the mock reservations (the shell plugin's `shell.exit`
  runs on cancel, and the scout closes a held job's session). The purge
  drops finished jobs from the job list, so `flux jobs -a` shows only this
  run; the listings below use plain `flux jobs`, which shows pending and
  running jobs only.
- `FLUX_QFW_BACKEND=mock` exported in the shell you submit from (`./do_demo.sh`
  does this). It selects flux-qfw's file-backed test backend, which reserves
  and releases in files under `/tmp/flux-qfw-mock` on the node running the
  job's rank 0 shell, and whose "vendor queue" makes a session ready after
  `FLUX_QFW_MOCK_SESSION_DELAY` seconds (default 5).
- Nothing else. `nwqsim`, `shim-ornl-20q` and `iqm-ornl-20q` are job-scoped,
  so their steps need no site service. `fake-iqm` is the one device marked
  `queue = "external"` (Part III); a submit on it becomes a scout job plus
  the user's held job, and the scout runs as the user like any job.

## Part I: the resource graph

## Step 1: the classical graph

```bash
./do_ssh.sh
flux resource list
```

This is the ordinary Fluxion view of nodes, cores, and queues, no different
from any other Flux cluster. Expect:

- queue `normal`: `c[1-8]`, 8 nodes, 32 cores (`cores = "0-3"` in the
  `[[resource.config]]` tables of `flux/conf.d/system.toml`, 4 cores per
  node).
- `flux-lead` itself does not appear as schedulable (`resource.exclude` in
  `flux/conf.d/system.toml`); it runs the QFw service plane instead
  (`qfw-site-services status`). There are no dedicated service nodes.

## Step 2: the quantum devices beside the nodes

```bash
flux-qfw devices
flux kvs get resource.R | jq -c '[.scheduling.graph.nodes[].metadata | select(.type=="qpu") | .paths.containment]'
```

`flux-qfw devices` reads the instance graph and reports one line per QPM:
the service id, its lease count, and its qubits, from
`flux/generate-scheduling.py`'s QPM list:

```text
fake-iqm qpus=2 qubits=20
iqm-ornl-20q qpus=1 qubits=20
nwqsim qpus=1 qubits=32
shim-ornl-20q qpus=1 qubits=20
```

The `jq` query looks at the same graph a different way: the containment
path of every `qpu`-typed vertex, for example
`/cluster0/qdevice_nwqsim0/qpu0`. The count is the number of lease slots:
`fake-iqm` has two, so it contributes two `qpu` vertices (`qpu0`, `qpu1`)
under one `qdevice_fake-iqm0`; the others have one each. The classical side
is `cluster -> rack -> node -> core` (`/cluster0/rack0/c3/core1`), built by
`generate-scheduling.py` from the R flux-core derives from its
`[[resource.config]]` tables. The device vertices are added beside the
racks, not under any node, because a QPM is reached over the network from
any node. They are ordinary JGF vertices, written by flux-qfw's
`add_devices_to_graph` (the code behind `flux-qfw add --r`); Fluxion
schedules them like any other type. Drop the `select` from the `jq` query to
see every path.

A device can also be added to the running instance, as a site would when a
QPM arrives after boot: `flux-qfw add <id>` (no `--r`) sends it to Fluxion's
`add_subgraph` RPC. Such a device shows up in `flux-qfw devices`, which reads
Fluxion's live graph, and in the R of jobs that get it, but not in the
boot-time `resource.R` the `jq` query above reads. This walkthrough does not
depend on it.

## Step 3: what a hybrid request looks like

```bash
flux run --dry-run -N2 -n8 --qfw-qpu=nwqsim --qfw-max-qubits=5 hostname | jq '.resources, .attributes.system.qfw'
```

`--dry-run` builds the jobspec without submitting it, so this is the exact
shape Fluxion will see. `.resources` has two top-level entries: the ordinary
`node -> slot -> core` request `-N2 -n8` builds (flux-qfw would name any
level the live graph has between `node` and `core`, such as a socket,
because Fluxion's `with` means direct child), and a second entry:

```json
{"type": "qdevice_nwqsim", "count": 1, "with": [{"type": "qpu", "count": 1, "exclusive": true}]}
```

`exclusive: true` is what makes Fluxion give this job a planner span on the
`qpu` vertex, the same mechanism that makes a core exclusive to one job; the
2 nodes stay shared unless `--exclusive` is also given. `.attributes.system.qfw`
holds the workload envelope (`qpu`, `max_qubits`, `workload_kind: "hybrid"`
by default), the device's `scope` and `queue`, and what the shell plugin
needs. `nwqsim` is job-scoped and owned (`flux/conf.d/qfw.toml`), so `scope`
is `job`, `queue` is `owned`, `reserve` is `false`, and `launch_agent` names
the PRRTE launch agent: the job will run the QFw services it needs itself.
The envelope (`max_qubits`, `max_depth`, `max_shots`, `circuit_count`, ...)
is what the QPM's admission reads when a reservation is made (site scope,
or the scout's session on an external queue). Fluxion does not read it:
scheduling counts `qpu` leases, fit is the QPM's decision. For a job-scoped
device nothing is reserved, so here it is recorded and unused. `--qfw-scope=site` turns
the same device into a site-scoped request (`reserve: true`, `backend`, and
the `python`/`pythonpath` the shell uses to run the reservation helper).

## Part II: a device the site owns

`nwqsim` is owned: the site controls it, so it is idle whenever nobody holds
its `qpu`, and a grant from Fluxion *is* readiness. Nodes and device are
allocated together.

## Step 4: one hybrid job runs

```bash
flux submit --job-name=A-nwqsim -N2 -n8 -t 5m --qfw-qpu=nwqsim sleep 120 > /tmp/demo-A
flux job wait-event -t 30 "$(cat /tmp/demo-A)" start
flux jobs -o '{id.f58:>12} {name:<12} {state:<6} {nnodes:>2} {nodelist}'
```

Nodes and the `nwqsim` qpu are both free, so the job starts at once. (The
job's id is kept in `/tmp/demo-A`, the file `./do_demo.sh` uses, so the
later steps can read it back; the names are only for reading the queue.)

## Step 5: a second job on the same device waits

```bash
flux submit --job-name=B-nwqsim -N1 -n4 -t 5m --qfw-qpu=nwqsim sleep 120 > /tmp/demo-B
sleep 2; flux jobs -o '{id.f58:>12} {name:<12} {state:<6} {nnodes:>2} {nodelist}'
```

nwqsim has `qpus=1`: one job may hold it, and A does. B stays in `SCHED`
although 24 cores are free. It is not waiting on cores or nodes; Fluxion is
holding it on a busy device, in the same traversal that placed its classical
resources, exactly the "queues like a busy core" behavior flux-qfw is built
around.

## Step 6: classical work is not blocked

```bash
flux submit --job-name=F-classical -N1 -n1 sleep 120 > /tmp/demo-F
flux job wait-event -t 30 "$(cat /tmp/demo-F)" start
flux jobs -o '{id.f58:>12} {name:<12} {state:<6} {nnodes:>2} {nodelist}'
```

A job with no device packs around A and B as on any Flux cluster.

## Step 7: the running job's R carries the qpu

```bash
flux job info "$(cat /tmp/demo-A)" R | \
  jq -c '{nodes: .execution.nodelist, qpu: [.scheduling.graph.nodes[].metadata.paths.containment | select(test("qpu"))]}'
```

A job's own `R`, not the instance's, is scoped to exactly what it was
granted. Expect something shaped like:

```json
{"nodes": ["c[7-8]"], "qpu": ["/cluster0/qdevice_nwqsim0/qpu0"]}
```

The node names depend on what else was running; the shape (two nodes, one
`qpu` path under `qdevice_nwqsim0`) is what to check. The device is a
first-class part of the job's resource grant, not a side channel.

## Step 8: freeing the device starts the waiting job

```bash
flux cancel "$(cat /tmp/demo-A)"
flux job wait-event -t 30 "$(cat /tmp/demo-B)" start
flux jobs -o '{id.f58:>12} {name:<12} {state:<6} {nnodes:>2} {nodelist}'
```

Cancelling A releases the `nwqsim` qpu; Fluxion immediately grants it to B,
which goes from `SCHED` to `RUN`. The device that looked "stuck" was just
busy.

## Part III: a device behind a second queue

`fake-iqm` is marked `queue = "external"` in `flux/conf.d/qfw.toml`. It
stands for a vendor's machine behind a queue the site does not control. For
such a device a grant from Fluxion is *not* readiness: the job would start on
its nodes and then sit waiting on the vendor. So the submit is the same
command, but underneath it becomes a **pair**, which is how the `hold`
branch of flux-sched is meant to be used: a scout job that holds the device
in the graph, and the user's job, held until the scout says the device is
ready. Classical and quantum then start together.

## Step 9: one submit becomes a pair

```bash
flux submit --job-name=C-fake-iqm -N1 -n4 -t 5m --qfw-qpu=fake-iqm --qfw-max-qubits=5 --qfw-max-shots=1024 \
  sh -c 'echo QFW_RESERVATIONS=$QFW_RESERVATIONS; sleep 15' > /tmp/demo-C
sleep 2; flux jobs -o '{id.f58:>12} {name:<12} {state:<6} {nnodes:>2} {nodelist}'
flux job info "$(cat /tmp/demo-C)" jobspec | jq -c '.attributes.system | {hold, pair: .qfw.pair}'
flux jobs -no 'scout: {user.qfw_scout}' "$(cat /tmp/demo-C)"
```

The plugin printed `scout job ... submitted for fake-iqm` and two jobs
appeared. `scout:fake-iqm` asked for one core and the exclusive `qpu`, so it
queues on the device like any job and is `RUN` because a lease was free.
`C-fake-iqm` is the user's job: `{"hold": true, "pair": "classical"}`,
held, with **no device entry of its own**; the scout's id arrives on it
moments later as the `qfw_scout` memo (the scout is submitted after it, so
the id cannot be in the jobspec). Under the
`coschedule` policy Fluxion reserves its nodes every scheduling loop without
starting it; other work packs around them. C is in `SCHED` with free nodes.
That is the hold, not a busy device.

## Step 10: the scout gets a session, then releases its partner

```bash
flux-qfw sessions
flux job wait-event -t 60 "$(cat /tmp/demo-C)" start
flux job eventlog "$(cat /tmp/demo-C)" | grep memo
flux jobs -o '{id.f58:>12} {name:<12} {state:<6} {nnodes:>2} {nodelist}'
```

The scout runs as the user. It finds its partner (the held job its own
`qfw.partner` names), opens a session on the device's queue through the
job's backend (here the mock, whose session takes five seconds), memos the
reservation onto the partner, and clears the hold with the
`sched-fluxion-qmanager.release` RPC. `flux-qfw sessions` shows the pair,
first `session queued`, then `released; waiting for nodes`.

Expect two memos on C in order: `qfw_session` (opened, naming the scout),
then `qfw_reservations` with `released` (ready; the hold is cleared right
after). C goes to `RUN` the moment the vendor is ready, not before, and the
scout keeps running beside it: it holds the device and the session for as
long as C does.

## Step 11: the job received the scout's reservation

```bash
flux job attach "$(cat /tmp/demo-C)" 2>&1 | grep -E 'QFW_RESERVATIONS=|flux-qfw'
flux job info "$(cat /tmp/demo-C)" R | jq -c '[.scheduling.graph.nodes[].metadata.type | select(. == "qpu")] | length'
```

(`attach` waits for C to finish.) The task printed
`QFW_RESERVATIONS=[["fake-iqm","<session>"]]`: the session the scout
obtained before C ran, in the format QFw's `qfw-srun` parses. The
`flux-qfw` shell log line is the plugin taking that reservation at
`shell.init` instead of reserving. The shell releases nothing: the scout
owns the session and closes it once C ends, then exits. C's own R carries
`0` qpus; the scout's R carries the device, which is where it belongs.

Two things this walkthrough does not show. fake-iqm's `qpus=2` means two
leases, so a third pair's scout waits on the device, and only two vendor
sessions are ever open at once. And a C cancelled while held ends its
scout, which closes the session.

## Part IV: what the job's tasks see

## Step 12: a job-scoped device

```bash
flux run -N2 -n2 -t 5m --qfw-qpu=shim-ornl-20q \
  sh -c 'echo rank $FLUX_TASK_RANK: scope=$QFW_QPU_SCOPE nodes=$QFW_SIMULATOR_NODES agent=$(basename $PRTE_MCA_plm_ssh_agent)'
```

Expect one line per rank, for example:

```text
rank 0: scope=job nodes=c3,c4 agent=flux-launch-agent
rank 1: scope=job nodes=c3,c4 agent=flux-launch-agent
```

These come from the job shell plugin (`flux_qfw/flux_plugins/flux-qfw.lua`
in flux-qfw) on every rank at `shell.init`. Fluxion has already granted the
device; nothing is reserved anywhere else. The job's own hosts are the
simulator hosts, and `PRTE_MCA_plm_ssh_agent` makes the PRTE DVM that QFw's
application-scoped mode starts launch its daemons on those hosts with
`flux exec` instead of ssh. A QFw application in this job (for example
`qfw_qiskit_simple.sh --backend nwqsim 5`) starts the directory service,
the QPM, and the DVM on the job's nodes, as the user, with the user's own
`~/.qfw/device-access.yaml`, and tears them down when it exits.

## Step 13: the opt-in site scope

```bash
flux run -N1 -n1 -t 5m --qfw-qpu=shim-ornl-20q --qfw-scope=site --qfw-max-qubits=3 \
  sh -c 'echo QFW_RESERVATIONS=$QFW_RESERVATIONS'
```

Expect `QFW_RESERVATIONS=[["shim-ornl-20q","<id>"]]` between two
`flux-shell` lines: the register at `shell.init` and the unregister at
`shell.exit`. This is the path for a device a site fronts with a persistent
QPM and a service account (`scope = "site"` in `qfw.toml`; here forced with
`--qfw-scope=site` against the mock backend). The job already holds the
device, so the shell does not acquire anything. At `shell.init` on rank 0 it
calls `flux-qfw register`, which tells the QPM the job holds its device and
gets back the reservation id QFw needs, memos it onto the job, and exports
it. The other ranks read the memo after the init barrier. At `shell.exit`,
whatever the tasks did, it calls `flux-qfw unregister`. A QPM that refuses a
job Fluxion granted fails it with a message to set the QPM's admission policy
to `unlimited`, since Fluxion decides who holds the device.

## Step 14: an allocation reserves once for its whole lifetime

```bash
flux alloc -N1 -n2 -t 5m --qfw-qpu=iqm-ornl-20q --qfw-scope=site --qfw-max-qubits=5 --qfw-max-shots=16 -- sh -c '
  flux run -n2 sh -c "echo step 1: $QFW_RESERVATIONS"
  flux run -n1 sh -c "echo step 2: $QFW_RESERVATIONS"
'
```

A site-scoped `flux alloc --qfw-qpu` reserves once, when the allocation's
shell starts, with the envelope given here (five qubits, 16 shots: the
bounds of the guarded IQM chemistry run). The nested `flux run` calls do **not** pass `--qfw-qpu`; they
inherit `QFW_RESERVATIONS` because they run as children of the allocation's
shell, which has it exported. Both `step 1` and `step 2` print the same
tuple. This is the Flux equivalent of `salloc --qpu=...` reserving for the
whole interactive session in the Slurm variant: reserve at the allocation,
use it from every step inside. (`iqm-ornl-20q` is used because it is owned
and idle.)

## Step 15: clean up

```bash
flux cancel --all
rm -f /tmp/demo-A /tmp/demo-B /tmp/demo-C /tmp/demo-F
```

## Where the pieces live

The graph is `flux/generate-scheduling.py` (devices via flux-qfw's
`add_devices_to_graph`); the submit side is flux-qfw's CLI plugin
(`/etc/flux/cli/plugins/qfw.py`); the queueing, holds, and releases are
Fluxion's `coschedule` policy on the `hold` branch; what a job sees at run
time comes from flux-qfw's job shell plugin. Per-device scope and queue are
`[qfw.qpm.<id>]` in `flux/conf.d/qfw.toml`.

See the [flux-qfw README](https://github.com/converged-computing/flux-qfw)
for the full option list and the backend/reservation internals, and
[README.md](../README.md#configuration) for how to add a QPM or a
compute node to this cluster's graph.

## Running this as a test

`./do_test.sh` runs the same walkthrough as assertions inside `flux-lead`,
non-interactively, and prints one `ok` line per check. Add `--plugins` to
also run flux-qfw's own unit and integration suite there (each integration
test starts its own single-broker instance). The site-scoped and
external-queue steps use the mock QPM backend.

To run the site-scoped steps against a real site QPM instead, opt the device
into `scope = "site"` in `flux/conf.d/qfw.toml` with a host and a service
account (see [Start all site services](recipes/start-all-site-services.md)),
export `FLUX_QFW_BACKEND=defw`, and activate QFw in the submitting shell so
the reservation helper runs in the QFw venv:

```bash
source /opt/openqse/qfw/bin/qfw-activate --venv /opt/openqse/qfw-venv
```

The `defw` backend has not yet been run against a live QPM.
