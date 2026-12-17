# Start the Site-owned IQM QPM

This recipe applies only to a site that has opted the IQM device into
`scope = "site"` in `flux/conf.d/qfw.toml` (by default it is job-scoped and
runs inside each user's job with that user's credentials).

## Prepare Credentials

A site-scoped IQM QPM runs as root and uses a site service account: the key
goes in root's `~/.qfw/qpu-users.json` on the host named in `qfw.toml`,
mode `0600`. Do not print the file while validating it.

## Start the Directory Service

Enter `flux-lead` as root from the Docker host:

```bash
cd /path/to/QFw-Flux-Cluster
./do_ssh.sh
```

Inside `flux-lead`:

```bash
qfw-site-services start --target directory
qfw-site-services status --target directory
```

Run `man 8 qfw-site-services` for target selection and lifecycle details.

## Start IQM

Remain on `flux-lead` and run:

```bash
qfw-site-services start --target iqm
qfw-site-services status --target iqm
```

The service account's key stays in root's `~/.qfw`; neither startup nor
reservation exports it to application nodes.

## Stop IQM

On `flux-lead`:

```bash
qfw-site-services stop --target iqm
```

Stop the directory separately only when no other QPM uses it.
