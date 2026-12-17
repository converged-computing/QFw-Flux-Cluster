# Start All Site-owned QFw Services

The service plane (the directory service, the NWQSim QPM and its DVM, the
IQM QPM, the shim QPM, and the fake-IQM QPM) runs on `flux-lead` as children
of its broker, started at boot by the `qfw-service` module. This recipe is
for inspecting it and restarting pieces; `qfw-site-services` is the module's
client (`man 8 qfw-site-services`).

## Prerequisites

- Complete [Build and start the cluster](build-and-start-cluster.md).
- Run as root in `flux-lead`.
- A site-scoped IQM QPM uses a site service account: its key goes in root's
  `~/.qfw/qpu-users.json`, mode `0600`. Users' own jobs use their own
  `~/.qfw`.

The packaged template contains empty API keys. Never put a real key in the
repository, the image, a shell command line, or an application environment.

## Start

From the Docker host:

```bash
cd /path/to/QFw-Flux-Cluster
./do_ssh.sh
```

Inside `flux-lead`:

```bash
qfw-site-services start
qfw-site-services status
```

Run `man 8 qfw-site-services` for command details. Startup is dependency
ordered and failure-safe: directory, NWQSim, IQM, shim, then fake-IQM. If a
component fails to start, the command removes only components started by
that invocation.

## Verify

```bash
qfw-site-services status --json
```

NWQSim and IQM should report `ready`; NWQSim should identify all three
assigned simulator hosts and a ready DVM.

There is no `qfw-sinfo` in this cluster; that command belonged to the
`qfw-slurm` layer, which was removed with Slurm. `qfw-site-services status`
is the equivalent inspection for the service plane.

## Stop

```bash
qfw-site-services stop
```

The stop action removes the fake-IQM QPM, shim QPM, IQM QPM, NWQSim QPM and
DVM, and directory service, in that order. It does not stop the Flux cluster.
