# Inspect and Recover QFw Services

Use this recipe when a QPM appears unavailable or a previous service
lifecycle did not finish cleanly.

## Inspect Flux

Enter `flux-lead` as root:

```bash
cd /path/to/QFw-Flux-Cluster
./do_ssh.sh
flux resource list -o '{state} {nnodes} {ncores} {queue} {properties} {nodelist}'
flux jobs -a
```

Application nodes should be in queue `normal`. There are no dedicated
service nodes: the directory service and the QPM daemons run on `flux-lead`
as children of its broker (`flux module list` shows `qfw-service`; `flux
dmesg | grep qfw-service` is its log), and `flux-lead` is excluded from
scheduling, so no application job can land beside them.

## Inspect flux-qfw Device State

Each QPM is also a device vertex in the Fluxion graph (see the
[walkthrough](../walkthrough.md)). List them and check whether a job
currently holds one:

```bash
flux-qfw devices
flux kvs get resource.R | flux-qfw granted
flux jobs -a -o '{id.f58:>12} {state:<6} {nodelist:<10} {name}'
```

`flux-qfw devices` lists every QPM Fluxion knows about, its lease count,
and its qubits (`nwqsim qpus=1 qubits=32`, `fake-iqm qpus=2 qubits=20`,
and so on); `flux-qfw granted` reads an
`R` document and prints which `service_id` each granted `qpu` vertex belongs
to. A job stuck in `SCHED` next to a device that shows as fully granted is
expected: it is waiting for that device, not stuck. If it is a `--qfw-qpu`
job that should have been reserved but the application reports no
reservation, replay the job's output for the shell plugin's messages, which
it writes to the job's stderr prefixed `flux-shell[0]:`:

```bash
flux job attach <jobid> 2>&1 | grep flux-qfw
```

## Inspect the Service Plane

```bash
qfw-site-services status
```

Run `man 8 qfw-site-services` for state and exit-status details. Inspect one
managed target from `flux-lead` with:

```bash
qfw-site-services status --target directory
qfw-site-services status --target nwqsim
qfw-site-services status --target iqm
qfw-site-services status --target shim
qfw-site-services status --target fake-iqm
```

Administrators do not invoke the lower-level QFw lifecycle commands directly.

There is no `qfw-sinfo` or `qfw-squeue` in this cluster; both belonged to the
`qfw-slurm` layer, which was removed with Slurm. `qfw-site-services status`
is the equivalent inspection here, and it is available to root only.

## Inspect as an Application User

Test users can connect to Flux and query it, but cannot run Flux jobs (see
[README.md](../../README.md#submit-a-hybrid-job)):

```bash
./do_ssh.sh --user user-a
flux resource list
flux jobs -a
```

These commands expose the same cluster-wide resource and job state everyone
else sees; they carry no provider credentials, which live only in each
user's `~/.qfw`. `--qfw-qpu` device grants are tied to Flux jobs (see
"Inspect flux-qfw Device State" above), but only root can submit jobs here
yet, so a test user's own view never shows one either way.

## Recover the Complete Service Plane

Do not delete lifecycle files by hand. The managers distinguish ready,
starting, stopped, and stale state and preserve useful diagnostics.

From `flux-lead` as root:

```bash
qfw-site-services recover --target all
qfw-site-services status
```

If startup still fails, inspect the manager logs beneath the corresponding
run directory:

```text
/var/lib/qfw-site-services/directory/services/qfw-site-dirsvc/logs
/var/lib/qfw-site-services/qpm/nwqsim/services/nwqsim/logs
/var/lib/qfw-site-services/qpm/iqm-ornl-20q/services/iqm-ornl-20q/logs
/var/lib/qfw-site-services/qpm/shim-ornl-20q/services/shim-ornl-20q/logs
/var/lib/qfw-site-services/qpm/fake-iqm/services/fake-iqm/logs
```

There is no gateway journal to check: the QSGP gateway was part of the
`qfw-slurm` layer and was removed with Slurm. The service plane itself
(`qfw-site-services`) is still the thing to recover when a QPM is down or a
lifecycle did not finish cleanly; that recovery does not go through Flux at
all. Separately, a `--qfw-qpu` job that is stuck in `SCHED` is usually just
waiting on a busy device (see "Inspect flux-qfw Device State" above), not a
sign anything needs recovering. If a Flux job is genuinely stuck for
unrelated reasons, inspect it with `flux job info <jobid>` and cancel it
with `flux cancel <jobid>`; cancelling it also releases any QPM reservation
its shell plugin was holding.
