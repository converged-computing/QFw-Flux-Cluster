# Run an NWQSim Job

This recipe runs an installed QFw example against the persistent site NWQSim
QPM, from an ordinary test user, in QFw's local allocation mode. It also
shows the alternative for an operator: reserving the same QPM through a
Flux job with flux-qfw.

The Slurm variant of this recipe reserved NWQSim capacity at `salloc` time
with `--qpu=nwqsim` and other allocator options. That relied on the
`qfw-slurm` gateway and SPANK plugin, both removed with Slurm.
[flux-qfw](https://github.com/converged-computing/flux-qfw) is this
cluster's counterpart (see the
[walkthrough](../walkthrough.md)), but it only works for Flux job
submission, and test users cannot submit Flux jobs here (see
[README.md](../../README.md#submit-a-hybrid-job)). So this
recipe still runs as a test user by default, connecting to the already
running site QPM directly with no allocation.

## Prerequisites

- The cluster is running.
- The site directory, NWQSim DVM, and NWQSim QPM are ready.
- The application uses one of the non-root test users.

See [Start all site services](start-all-site-services.md) or
[Start the NWQSim QPM](start-nwqsim-qpm.md).

## Enter the Cluster

From the Docker host:

```bash
cd /path/to/QFw-Flux-Cluster
./do_ssh.sh --user user-a
```

Test users can connect to Flux and query it, but cannot run Flux jobs (see
[README.md](../../README.md#submit-a-hybrid-job)), so there is
no `flux alloc`/`flux run` step here. QFw's local allocation mode runs the
example unwrapped on the current node.

## Run the Application

```bash
source "${QFW_INSTALL_PREFIX}/bin/qfw-activate" \
  --venv "${QFW_VENV}"

cd "${QFW_SHARE_DIR}/examples"
./qfw_qiskit_simple.sh \
  --service-mode site \
  --backend nwqsim \
  5

qfw-deactivate
exit
```

Run `man 1 qfw_qiskit_simple.sh`, `man 1 qfw-activate`, and
`man 1 qfw-deactivate` for command details. `--service-mode site` tells the
example to connect to the existing site directory and NWQSim QPM instead of
starting its own. `qfw-srun` runs the command unwrapped on the current node;
this local-mode path has no SPANK callback and sets no `QFW_RESERVATIONS`
(that only happens for a Flux job submitted with `--qfw-qpu`, below).

## Verify Release

After the run:

```bash
qfw-site-services status --target nwqsim
```

Run `man 8 qfw-site-services` for status details. NWQSim should report
`ready` again after the application's best-effort release completes.

## Alternative: Reserve Through A Flux Job (Root, `defw` Backend)

Use this path when the reservation itself should be tied to a Flux job
instead of made directly by the application. This still needs the site
services from the prerequisites above; it runs as root on `flux-lead`, not
as a test user.

```bash
cd /path/to/QFw-Flux-Cluster
./do_ssh.sh
```

Inside `flux-lead`, activate QFw so the shell plugin's helper runs in the
QFw venv and finds `QFW_SITE_CONFIG`, then submit with `--qfw-qpu`:

```bash
source /opt/openqse/qfw/bin/qfw-activate --venv /opt/openqse/qfw-venv
export FLUX_QFW_BACKEND=defw

flux run -N1 -n4 -t 10m --qfw-qpu=nwqsim --qfw-max-qubits=5 --qfw-circ-count=1 \
  --qfw-max-shots=1024 ./qfw_qiskit_simple.sh --service-mode site --backend nwqsim 5
```

`-N` is required; a bare `-n` request has no node level to put beside the
device and flux-qfw refuses it at submit. Fluxion queues the job while
`nwqsim`'s one `qpu` is held by another job, the same way it would for a busy
core; a job's shell plugin reserves the QPM at start and releases it at exit,
so `QFW_RESERVATIONS` and `QFW_QPU_SERVICE_ID` are already set for the
example. The `defw` backend has not yet been run against a live QPM; watch
`qfw-site-services status --target nwqsim` and the job's own output if it
fails. See the [walkthrough](../walkthrough.md) for what to expect at each
step.
