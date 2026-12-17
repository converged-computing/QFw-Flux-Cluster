# Run a Guarded IQM Job

This recipe performs the validated short chemistry test against the persistent
real-IQM QPM. Hardware runs must be explicitly authorized by the operator.

The Slurm variant of this recipe reserved the IQM resource at `salloc` time
with `--qpu=ornl-iqm-20q` and other allocator options. That relied on the
`qfw-slurm` gateway and SPANK plugin, both removed with Slurm.
[flux-qfw](https://github.com/converged-computing/flux-qfw) is this
cluster's counterpart (`--qfw-qpu=iqm-ornl-20q`, see the
[walkthrough](../walkthrough.md)), but it only works for Flux job
submission, and test users cannot submit Flux jobs here (see
[README.md](../../README.md#submit-a-hybrid-job)). By default
this recipe still runs as a test user, connecting to the already-running
site IQM QPM directly, in QFw's local allocation mode. An operator-only
variant using `--qfw-qpu` is at the end of this recipe.

## Prerequisites

- The cluster is up. By default the IQM client runs inside the job, as the
  user, so no site IQM QPM is needed.
- The user's own `~/.qfw/qpu-users.json` has a real API key for
  `ornl-iqm-20q` (see [IQM-ACCESS.md](../../IQM-ACCESS.md)).
- The operator has approved a five-qubit, 16-shot hardware run.
- `/workspace/qfw-container-base/chemistry_example_aim2` is available.

See [Start all site services](start-all-site-services.md) or
[Start the IQM QPM](start-iqm-qpm.md).

## Enter the Cluster

From the Docker host:

```bash
cd /path/to/QFw-Flux-Cluster
./do_ssh.sh --user user-a
```

Test users can connect to Flux and query it, but cannot run Flux jobs (see
[README.md](../../README.md#submit-a-hybrid-job)), so there is
no allocation step here.

## Run the Chemistry Test

```bash
source "${QFW_INSTALL_PREFIX}/bin/qfw-activate" \
  --venv "${QFW_VENV}"

cd "${QFW_SHARE_DIR}/examples"
./qfw_iqm_chem_driver.sh \
  --service-mode site \
  --backend iqm \
  --target-device ornl-iqm-20q \
  --site-config "${QFW_SITE_CONFIG}" \
  --chem-app-dir /workspace/qfw-container-base/chemistry_example_aim2 \
  --shots 16 \
  --reservation-qubits 5 \
  example_1_He_from_pyscf.py --smoke --no-draw

qfw-deactivate
exit
```

Run `man 1 qfw_iqm_chem_driver.sh` for the driver's bounds and evidence files.
Success requires a terminal driver record with `status: ok`, chemistry
completion output, and subsequent release of the site-owned reservation.

## Security Check

The key lives only in the user's `~/.qfw/qpu-users.json`, mode 0600, and is
read by QFw services the user's own job starts. Do not print it or copy it
into a run directory.

## Alternative: Reserve Through A Flux Job (Root, `defw` Backend)

Use this path only for a site that has opted the IQM device into
`scope = "site"` in `flux/conf.d/qfw.toml`, with a site service account
whose key is in root's `~/.qfw`. This runs as root on `flux-lead`, not as a
test user, and is still subject to the same operator authorization.

```bash
cd /path/to/QFw-Flux-Cluster
./do_ssh.sh
source /opt/openqse/qfw/bin/qfw-activate --venv /opt/openqse/qfw-venv
export FLUX_QFW_BACKEND=defw

flux run -N1 -n1 -t 10m --qfw-qpu=iqm-ornl-20q --qfw-max-qubits=5 --qfw-max-shots=16 \
  ./qfw_iqm_chem_driver.sh --service-mode site --backend iqm \
  --target-device ornl-iqm-20q --site-config "${QFW_SITE_CONFIG}" \
  --chem-app-dir /workspace/qfw-container-base/chemistry_example_aim2 \
  --shots 16 --reservation-qubits 5 \
  example_1_He_from_pyscf.py --smoke --no-draw
```

`--qfw-qpu` here uses the `iqm-ornl-20q` service id from
`flux/generate-scheduling.py`'s QPM list (the Fluxion device name); `--target-device
ornl-iqm-20q` is a separate, QFw-internal argument for the driver itself, not
a typo. `-N` is required. The `defw` backend has not yet been run against a
live QPM; treat this path as unverified and prefer the default test-user
path above until it has been.
