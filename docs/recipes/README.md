# QFw Flux Cluster Recipes

These recipes are the primary entry points for building, administering, and
using the virtual QFw Flux cluster.

By default every device is job-scoped: the job runs the QFw services it
needs, as the user, with the user's credentials from `~/.qfw`, and no site
service exists. The "Start ..." recipes below apply only to a site that
opts a device into `scope = "site"` in `flux/conf.d/qfw.toml`.

For a guided, step-by-step tour of hybrid scheduling with flux-qfw (device
vertices, `--qfw-qpu`, queueing on a busy QPM, and the shell plugin's
reserve/release), see the
[Hybrid Scheduling Walkthrough](../walkthrough.md).

- [Build and start the cluster](build-and-start-cluster.md)
- [Start all site services](start-all-site-services.md)
- [Start the NWQSim QPM](start-nwqsim-qpm.md) (only the directory and NWQSim)
- [Start the IQM QPM](start-iqm-qpm.md) (only the directory and IQM)
- [Run an NWQSim job](run-nwqsim-job.md)
- [Run an IQM job](run-iqm-job.md) (guarded, real hardware)
- [Run a heterogeneous NWQSim job](run-heterogeneous-nwqsim-job.md) -- not available; explains why
- [Inspect and recover services](inspect-and-recover-services.md)

The commands assume the image-contained installations:

```text
QFw:    /opt/openqse/qfw
Python: /opt/openqse/qfw-venv
```

There is no `qfw-slurm` in this cluster. The SPANK plugin, the burst-buffer
and job-submit Lua hooks, the QSGP gateway, `qfw-sinfo`, and `qfw-squeue`
were all part of that layer and were removed along with Slurm, with no
replacement. The `--qpu=` family of allocation options does have a
replacement: [flux-qfw](https://github.com/converged-computing/flux-qfw)
ties a QPM reservation to a Flux job through `--qfw-qpu=<service_id>` on
`flux run`/`submit`/`batch`/`alloc`, root only (see the next paragraph and
the [walkthrough](../walkthrough.md)). Where a recipe below would still have
no equivalent (heterogeneous jobs, session/hold-based reservations), it says
so.

The cluster provides `user-a`, `user-b`, and `user-c` as test users, but they
can only connect to Flux and query it; they cannot run Flux jobs, so they
cannot use `--qfw-qpu` either (see
[README.md](../../README.md#submit-a-hybrid-job)). They run
QFw applications directly against the already-running site QPM, in QFw's
local allocation mode. Site directory, DVM, QPM, and credential state remain
root-owned and are managed from `flux-lead`; `--qfw-qpu` jobs also run there,
as root.

Use `man 8 qfw-site-services` for the cluster service-plane command and
`man 7 qfw-examples` for the installed application examples.
