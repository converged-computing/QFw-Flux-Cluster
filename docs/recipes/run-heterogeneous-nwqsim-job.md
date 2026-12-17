# Run a Heterogeneous NWQSim Job

**Not available in this cluster.**

The Slurm variant of this recipe created two heterogeneous Slurm components
with `salloc ... : ...`, putting the quantum allocation options on group 0 and
a second classical component on group 1, with the persistent directory, DVM,
and QPM outside both.

Flux has no heterogeneous-job concept equivalent to Slurm's `:`-separated
`salloc`/`sbatch` components, and QFw's heterogeneous allocation mode
(`qfw-srun --het-group`) has no Flux counterpart.
[flux-qfw](https://github.com/converged-computing/flux-qfw), this cluster's
counterpart to the removed `qfw-slurm` gateway (see the
[walkthrough](../walkthrough.md)), ties a single job's device to a QPM
reservation, but a hybrid job is still one job with two resource entries;
it does not support multiple components the way a heterogeneous `salloc`
did, so there is still nothing that ties several Flux job components to one
QPM reservation.

If your workload only needs the application and the persistent site NWQSim
QPM, both reachable from a single node, use
[Run an NWQSim job](run-nwqsim-job.md) instead: a test user runs the example
with `--service-mode site` directly against the already-running QPM, with no
allocation of any kind.

If your workload genuinely needs two coordinated resource groups the way the
Slurm heterogeneous job did, there is no supported way to build that in this
cluster today. Do not try to approximate it with two independent `flux run`
invocations; nothing here binds them to the same QPM reservation.
