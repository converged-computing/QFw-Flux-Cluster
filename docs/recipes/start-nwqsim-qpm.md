# Start the Site-owned NWQSim QPM

Use this debugging recipe when only the directory service and persistent
NWQSim QPM are needed. For ordinary operation, prefer
[Start all site services](start-all-site-services.md).

## Start the Directory Service

From the Docker host, enter `flux-lead` as root:

```bash
cd /path/to/QFw-Flux-Cluster
./do_ssh.sh
```

Inside `flux-lead`:

```bash
qfw-site-services start --target directory
qfw-site-services status --target directory
```

Run `man 8 qfw-site-services` for target selection and lifecycle details. The
manager writes the client-readable connection record beneath
`${QFW_SHARED_ROOT}`.

## Start NWQSim

Remain on `flux-lead` and run:

```bash
qfw-site-services start --target nwqsim
qfw-site-services status --target nwqsim
```

The `qfw-service` module runs the QFw manager on `flux-lead` and loads the
declared libfabric, Open MPI, and NWQSim modules automatically. The DVM it
starts spans `simulator-nodes` from `flux/conf.d/qfw.toml`, `flux-lead`
alone by default, with daemons launched through `flux exec`
(`flux/flux-launch-agent`). This persistent simulator is an interim; see the
README's next steps for simulator execution inside the job.

## Stop NWQSim

On `flux-lead`:

```bash
qfw-site-services stop --target nwqsim
```

Stop the directory separately only when no other QPM uses it.
