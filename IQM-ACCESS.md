# Running the containerized cluster against the IQM QPU

How to point this Flux cluster at the real ORNL IQM 20-qubit system and run the
QRMI/QDMI shim smoke tests against it.

Everything here assumes the cluster already builds and starts -- see
[README.md](README.md) -- and that `shared-dir/QFw` is checked out. For the
credential-free routing checks that need no hardware at all, see
[TESTING.md](TESTING.md).

## Which path applies to you

| | On the ORNL network | Remote |
|---|---|---|
| IQM endpoint reachable directly | yes | no |
| SSH tunnel needed | no | yes |
| Compose overlays | none | `docker-compose.iqm-tunnel.yml` |
| `url:` in the device-access file | `https://qccsw.ccs.ornl.gov` | `https://qccsw.ccs.ornl.gov:8443` |

Most users are on the ORNL network and can skip [step 3](#3-remote-only-open-the-ssh-tunnel).

`qccsw.ccs.ornl.gov` is not in public DNS. Off-site, name resolution fails
before any connection is attempted, which is what the tunnel overlay fixes.

> **Do not apply the tunnel overlay on the ORNL network.** It overrides DNS for
> the IQM host and points it at the Docker host gateway, breaking a connection
> that would otherwise work.

## 1. Get an API token

Generate a personal API token from the IQM web interface for your account.

<!-- Replace with the exact URL and menu path for the ORNL IQM web UI. -->

Treat it like a password. It grants job submission against a shared instrument,
and it is not scoped per project.

Put it in your shell without it landing in shell history:

```bash
read -rs QFW_API_KEY && export QFW_API_KEY
```

Paste, press Enter. Nothing is echoed. The rest of this guide assumes it is
exported in the shell you are working in.

## 2. Give the token to QFw

Credentials are yours, in your home directory inside the cluster, and the
site holds none. Provisioning gives every user (and root) a private `~/.qfw`
with two templates, mode 0600:

- `~/.qfw/device-access.yaml`: which device, which endpoint, and
  `credential-db: qpu-users.json`, resolved beside it.
- `~/.qfw/qpu-users.json`: your key, and nobody else's.

`QFW_DEVICE_ACCESS_CFG` is exported for every login as the first path, and a
job's environment carries it to the QFw services the job starts on its own
nodes, so nothing needs to cross an ssh boundary and no service reads it on
your behalf.

Put your token in place as yourself, reading it from the environment so it
never appears on a command line. As root in `flux-lead`:

```bash
docker exec -e QFW_API_KEY -it flux-lead python3 -c 'import json,os;p=os.path.expanduser("~/.qfw/qpu-users.json");json.dump({"users":{os.environ.get("USER","root"):{"enabled":True,"devices":{"ornl-iqm-20q":{"enabled":True,"api_key":os.environ["QFW_API_KEY"]}}}}},open(p,"w"),indent=2)'
```

As a test user, add `--user user-a -e HOME=/workspace/home/user-a` to that
`docker exec`. Edit `~/.qfw/device-access.yaml` if you are remote: the
`url:` needs the tunnel port.

Your device-access file must carry a `provider:` key. Device selection now
matches on provider first, and the old "just use the single configured QPU"
fallback is gone, so a file without it fails with *does not define a QPU for
provider 'iqm'*.

## 3. Remote only: open the SSH tunnel

The hub node is the only host with a route to the IQM system. It needs no
software installed -- SSH port forwarding is implemented by `sshd` itself.

```bash
cp iqm-tunnel.env.example iqm-tunnel.env
```

Set `HUB` to your `user@hub-hostname`. `IQM_HOST` already points at the ORNL
q20. Then, in its own terminal:

```bash
./iqm-tunnel.sh
```

Leave it running. It listens on `0.0.0.0:8443` and forwards to the IQM endpoint
through hub, reconnecting if the connection drops.

Check it any time:

```bash
./iqm-tunnel.sh --check
```

`HTTP 401` means healthy -- the endpoint answered and rejected an unauthenticated
request. Anything else means the tunnel is down.

If your hub login needs a passcode, the reconnect cannot answer it for you: the
script will sit at the prompt until you type it, and the tunnel stays down
meanwhile. **When something hangs or a device session fails to initialize,
check the tunnel first** -- a dead tunnel surfaces deep inside QFw as errors that
look like code or device faults.

## 4. Start the cluster

> **New on the v0.1 line.** Starting the containers is no longer enough. The
> image ships build dependencies but not QFw itself, so after the stack is up
> you must build QFw and DEFw into the shared mount:
>
> ```bash
> ./do_qfw_build.sh
> ```
>
> That installs to `shared-dir/qfw-install`, which every node sees. Re-run it
> with `--skip-venv` after changing QFw source: the install tree is a copy, so
> edits under `shared-dir/QFw` do not take effect until you reinstall.

On the ORNL network the ordinary `./do_startup.sh` is enough. Remote, add
the tunnel overlay, which gives every broker the name resolution (the IQM
client runs inside your job, on whichever compute node it lands on):

```bash
docker compose --env-file qfw-install.env -f docker-compose.yml -f docker-compose.iqm-tunnel.yml up -d
```

Confirm your own configuration is what a job will see. You should see your
`url:`, `provider:` and `credential-db:`:

```bash
docker exec -it flux-lead bash -lc 'echo "$QFW_DEVICE_ACCESS_CFG"; cat "$QFW_DEVICE_ACCESS_CFG"'
```

Then confirm the endpoint answers and your token works. This is read-only and
uses no QPU time:

```bash
docker exec -e QFW_API_KEY flux-lead bash -c 'curl -sS -H "Authorization: Bearer $QFW_API_KEY" https://qccsw.ccs.ornl.gov/api/v1/quantum-computers' | python3 -m json.tool
```

Remote users: add `:8443` to that URL. The single quotes matter -- they let the
container's shell expand the token so it stays out of your history.

You should get one device, `alias: default`, display name `ORNL 20 qubit`. That
`alias` is what belongs in `provider-device-id`.

## 5. Introspection smoke (both libraries)

Runs device introspection through QDMI **and** QRMI and checks they agree.
Read-only -- no circuit is submitted.

The live section is gated on the environment variables, so pass them here even
though execution does not use them:

```bash
docker exec -e QFW_QC_URL="https://qccsw.ccs.ornl.gov" -e QFW_API_KEY \
  -w /workspace/qfw-container-base flux-lead \
  bash shim-smoke.batch 2>&1 | tee shared-dir/shim-smoke.out
```

Then read `shared-dir/shim-smoke.out` on the host. If you want the run
tracked as a Flux job instead, submit it with `flux batch` and read its
output file, named from the script's own `#FLUX: --output=` directive:

```bash
docker exec -e QFW_QC_URL="https://qccsw.ccs.ornl.gov" -e QFW_API_KEY \
  -w /workspace/qfw-container-base flux-lead \
  flux batch shim-smoke.batch
```

Note the job id it prints, then read that file:

```bash
cat shared-dir/shim-smoke.<jobid>.out
```

Success looks like:

```
[shim-smoke] live qdmi -> qhw-device-v1 (20 qubits) + qhw-coupling-v1 (30 edges)
[shim-smoke] live qrmi -> qhw-device-v1 (20 qubits) + qhw-coupling-v1 (30 edges)
[shim-smoke] cross-library: QDMI and QRMI agree on qhw shape (20 qubits, 30 edges)

SHIM BIFURCATION + INTROSPECTION SMOKE: PASS
```

**20 qubits / 30 edges** is the real q20 topology. `live introspection: skipped`
instead means the environment variables did not arrive.

## 6. Execution smoke (a real circuit)

> **Not available in this cluster.** The commands this section used to show
> requested a QPU-tagged Slurm allocation (`salloc -p quantum --gres=qpu:1`)
> and relied on the `qfw-slurm` gateway to bind that allocation to a QPM
> reservation before running `qfw_shim_smoke.sh`. That whole layer -- the
> SPANK plugin, the gateway, and the `--qpu=`/`--gres=qpu:` allocation
> options -- was Slurm-specific and was removed with Slurm. There is no
> `qfw-flux` yet, so QPM reservations are not tied to Flux jobs, and there is
> no direct replacement for this exact recipe.
>
> Execution itself is fine, and is exercised today by
> `examples/measure_shim_execution.py`, which drives the drivers in-process and
> returns `counts {'1': 10}` through QRMI, QDMI and the native client. It needs
> no allocation of any kind:
>
> ```bash
> docker exec -w /workspace/qfw-container-base flux-lead bash -c \
>   'source "${QFW_PREFIX}/bin/qfw-activate" --venv "${QFW_VENV}" && \
>    cd "${QFW_SHARE_DIR}/examples" && \
>    ./measure_shim_execution.py'
> ```
>
> If you need this exercised against the persistent site IQM QPM instead of
> in-process, start the IQM service with `qfw-site-services start --target iqm`
> (see [docs/recipes/start-iqm-qpm.md](docs/recipes/start-iqm-qpm.md)) and run
> the application as a test user with `--service-mode site`, with no
> allocation. That path resolves credentials through the installed site
> config (`service.device-access-config` in
> `$QFW_PREFIX/share/qfw/config/site.yaml`), which is separate from this
> overlay's `QFW_DEVICE_ACCESS_CFG` and, per the note in
> [step 2](#why-a-file-rather-than-environment-variables), **not wired up
> yet**.

The rest of this section is retained as historical reference. The old
`qfw_shim_smoke.sh --lib qrmi` and `--lib qdmi` runs both ended in
`SHIM REMOTE QPM SMOKE: PASS` with `rc: 0` and:

```yaml
result:
  counts:
    '1': 10
```

An X gate on |0⟩ measured as `1`. On hardware expect mostly `1` with the
occasional `0` from readout error -- **all** `0`s would mean something inverted
the circuit.

The two records agreed on `counts`, `shots`, `num_circuits` and `schema`
(`qhw-result-v1`). They differed in provider detail by construction: QRMI
echoes a full `run_request` and carries `calibration.id` and `job.id`, while
QDMI reports `extensions: {}` and omits both -- QDMI runs cannot be correlated
with the IQM-side job.

## Troubleshooting

**`Quantum computer alias 'ornl-iqm-20q' not found`** -- `provider-device-id` is
missing or wrong in the device-access file, so QFw sent its own device id as the
IQM alias. Confirm the real alias with the `quantum-computers` query in step 4.

**`IQM dynamic architecture did not report active qubits`** -- usually *not* a
device problem. QRMI's `target()` returns its key structure with empty values
when it cannot reach the server, so a connectivity failure surfaces as this.
Check the tunnel (`./iqm-tunnel.sh --check`) and the `url:` port.

**`failed to open the QDMI device session`** -- same family: unreachable endpoint
or credentials that did not arrive. Verify step 4's two checks in order.

**`live introspection: skipped`** -- the introspection run did not receive
`QFW_QC_URL`/`QFW_API_KEY`. Confirm the token is exported:

```bash
docker exec -e QFW_API_KEY flux-lead bash -c 'echo "${QFW_API_KEY:+reached container (${#QFW_API_KEY} chars)}${QFW_API_KEY:-NOT SET}"'
```

**Execution fails while introspection passes** -- the classic signature of
credentials reaching a `docker exec`/`flux batch` run but not the service.
Re-read [step 2](#why-a-file-rather-than-environment-variables).

**Errors referencing code you already fixed** -- only `svc_lib_qpm`,
This class of problem is much reduced on the v0.1 line: the container no longer
carries its own QFw clone, and `./do_qfw_build.sh` builds the checkout in
`shared-dir/QFw` directly. What can still drift is the **install tree** against
the source, because the install is a copy. Compare before theorizing:

```bash
docker exec flux-lead sh -c 'diff /workspace/qfw-container-base/QFw/services/util/iqm_transcode.py \
    "$(ls -d /workspace/qfw-container-base/qfw-install/lib*/qfw/services)"/util/iqm_transcode.py'
```

No output means source and install agree. Any difference means you edited the
source and have not reinstalled.

Rebuild the image with `./do_build.sh --force`, then rebuild QFw itself with
`./do_qfw_build.sh --clean`, to resynchronize.

## Keeping the token safe

`iqm-tunnel.env`, `iqm-device-access.yaml` and `iqm-creds.json` are all
gitignored. Only the `.example` templates are tracked. Before committing:

```bash
git status --short
```

None of those three should appear. The token grants job submission on a shared
instrument, so treat a leak as requiring rotation, not just a history rewrite.
