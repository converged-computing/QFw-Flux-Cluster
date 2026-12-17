# Build and Start the QFw Flux Cluster

Use this recipe to create a complete cluster from the repository's selected
QFw release branch and Flux base image.

## Prerequisites

- Docker and Docker Compose are installed on the host.
- The current checkout is on the intended cluster branch.
- The host can fetch the configured QFw repository and the Flux base image.

## Build

Run from the cluster checkout:

```bash
cd /path/to/QFw-Flux-Cluster

./do_configure.sh \
  --qfw-ref v0.1.0-rc.1 \
  --flux-base-image fluxrm/flux-core:noble-vX.Y.Z
./do_build.sh
```

`do_configure.sh` records the image and shared-mount settings in
`qfw-install.env`. `do_build.sh` installs `flux-core` (via the base image),
Fluxion (flux-sched, built from source), flux-qfw, flux-pmix, QFw, libfabric,
Open MPI, NWQSim, and TNQVM in the image.

Pass a matching QFw release tag explicitly for release-candidate or release
builds, and matching `--flux-sched-ref`/`--flux-qfw-ref` tags if those
projects have tagged releases too. The repository branch selects the cluster
files, while `--qfw-ref` selects the QFw source cloned into the image.
`--flux-base-image` pins the `flux-core`-only base image version; the
default, `fluxrm/flux-core:noble`, is a rolling tag rebuilt from `flux-core`
`master`. Fluxion itself is built from source in a separate step, not part
of this base image; see [README.md](../../README.md#build).

## Start

```bash
./do_startup.sh
```

Startup creates the containers, waits for `flux resource list` to succeed
inside `flux-lead`, and configures the three non-root test users. It does not
start the site directory or QPM services.

## Verify

```bash
./do_ssh.sh
flux resource list -s all -o '{nnodes} {ncores} {queue} {properties} {nodelist}'
exit
```

The output must include application nodes `c1` through `c8` in queue
`normal`, four cores each. `flux-lead` is excluded from scheduling, so it
appears only with `-s all`; it runs the QFw service plane instead:

```bash
qfw-site-services status
```

The services start with the brokers. Use [Start all site
services](start-all-site-services.md) or an individual QPM recipe only to
restart or inspect one.

## Test

```bash
./do_test.sh
```

This checks the live graph, hybrid job co-allocation and queueing, and the
shell plugin's reserve and release with the mock QPM backend. See
[docs/walkthrough.md](../walkthrough.md).

## Stop or Recreate

Stop containers while retaining named volumes:

```bash
./do_stop.sh
```

After rebuilding the image, recreate existing containers:

```bash
./do_restart.sh --force-recreate
```

Remove containers and named volumes only when a clean Flux state is required:

```bash
./do_stop.sh delete
```
