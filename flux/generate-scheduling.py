#!/usr/bin/env python3
"""Write the RFC 20 scheduling key Fluxion loads: the cluster as
cluster -> rack -> node -> [socket ->] core, plus one device subtree per QPM.

    generate-scheduling.py (--config-path FILE | --r FILE)
                           [--rack HOSTLIST]... [--sockets-per-node N]
                           [--qpu ID[=COUNT][:QUBITS]]... OUTPUT

The nodes, their ranks, cores, and properties come from flux-core's own R:
`flux R parse-config` on the broker config's [[resource.config]] tables and
[bootstrap] hosts (flux-config-resource(5)), or an R file (--r). Flux has
no rack or socket level, so this script adds them the way flux-sched's own
graphs (t/data/resource/jgfs/tiny.json) have them: every node in a rack
(one rack by default; --rack HOSTLIST, repeatable, to say which nodes share
a rack), and optionally every core under a socket (--sockets-per-node N
splits a node's cores into N contiguous groups).

Sockets are off by default for a reason. In Fluxion a jobspec's `with` means
direct child, and its own test jobspecs name every level (cluster -> rack
-> node -> slot -> socket -> core). The request flux-core builds for
`flux run -N1 -n4` is node -> slot -> core: a rack above the node is fine
(matching starts at the root and descends to the first requested type),
but a socket between node and core makes that request unsatisfiable and
the job is denied with a match error. flux-qfw mirrors the graph's levels
into its own hybrid requests, so those work either way; plain jobs do not,
which is also why production Fluxion prunes sockets from hwloc graphs.
Vertex metadata follows fluxion.resourcegraph.V1 and tiny.json: type,
basename, name, id, uniq_id, rank, exclusive, unit, size, paths, and the
node's properties.

Each QPM is then added by flux-qfw (flux_qfw.resources.add_devices_to_graph,
the code behind `flux-qfw add`) as a qdevice_<service_id> -> qpu[count]
subtree under the cluster root, beside the racks: a QPM is reached over the
network from any node. Each qpu carries a qubit pool as wide as the device
(:QUBITS, which flux-qfw checks job envelopes against). The device vertices
are ordinary JGF; no scheduler fork is involved in building the graph.

The output is the value of R's `scheduling` key ({"graph": ...}). The
broker amends its config-built R with it through `[resource] scheduling`,
which lives in conf.d/scheduling.toml. --config-path must therefore name
the config file(s) without that key (system.toml, not the whole directory):
`flux R parse-config` applies it too, and the file does not exist before
the first start, and would carry the previous graph on later ones.

The QPMs default to this cluster's four; pass --qpu to replace the list.
"""

import argparse
import json
import subprocess
import sys

import flux.hostlist
import flux.idset
from flux_qfw import resources as qfw_resources

DEFAULT_QPUS = ["nwqsim=1:32", "fake-iqm=2:20", "iqm-ornl-20q=1:20", "shim-ornl-20q=1:20"]
DEFAULT_CONFIG_PATH = "/etc/flux/system/conf.d/system.toml"


def parse_qpu(text):
    """'nwqsim', 'fake-iqm=2', or 'iqm-ornl-20q=1:20' -> (id, qpus, qubits).

    The qpu count is the number of jobs that may hold the device at once:
    1 for a device the site owns outright, more for a device fronting an
    external queue with that many concurrent leases. The qubits are the
    device's width, which flux-qfw checks job envelopes against.
    """
    try:
        return qfw_resources.parse_spec(text)
    except ValueError as err:
        raise argparse.ArgumentTypeError(str(err))


def nodes_from_r(r):
    """[(rank, hostname, [core ids], {property: ""})] in rank order."""
    hosts = list(flux.hostlist.Hostlist(r["execution"]["nodelist"]))
    ranks = []
    index = 0
    for entry in r["execution"]["R_lite"]:
        cores = list(flux.idset.IDset(entry.get("children", {}).get("core", "")))
        for rank in flux.idset.IDset(entry["rank"]):
            if index >= len(hosts):
                sys.exit("R nodelist has fewer hosts than R_lite has ranks")
            ranks.append((int(rank), hosts[index], cores, {}))
            index += 1
    for prop, idset in (r["execution"].get("properties") or {}).items():
        members = set(int(x) for x in flux.idset.IDset(idset))
        for rank, _, _, props in ranks:
            if rank in members:
                props[prop] = ""
    return sorted(ranks)


def racks_for(nodes, rack_args):
    """[(rack index, [hostnames])]; every node in exactly one rack."""
    hostnames = [host for _, host, _, _ in nodes]
    if not rack_args:
        return [(0, hostnames)]
    racks, seen = [], set()
    for i, arg in enumerate(rack_args):
        members = [h for h in flux.hostlist.Hostlist(arg) if h in hostnames]
        unknown = [h for h in flux.hostlist.Hostlist(arg) if h not in hostnames]
        if unknown:
            sys.exit("--rack {!r}: not in R: {}".format(arg, ",".join(unknown)))
        dup = seen.intersection(members)
        if dup:
            sys.exit("--rack {!r}: already in another rack: {}".format(arg, ",".join(sorted(dup))))
        seen.update(members)
        racks.append((i, members))
    missing = [h for h in hostnames if h not in seen]
    if missing:
        sys.exit("hosts in no rack: {} (add a --rack for them)".format(",".join(missing)))
    return racks


def socket_groups(cores, sockets):
    if sockets < 0:
        sys.exit("--sockets-per-node must be 0 (no socket level) or more")
    if len(cores) % sockets:
        sys.exit("{} cores do not split into {} sockets".format(len(cores), sockets))
    per = len(cores) // sockets
    return [cores[i * per:(i + 1) * per] for i in range(sockets)]


class Graph:
    """A containment JGF in Fluxion's V1 conventions."""

    def __init__(self):
        self.nodes, self.edges = [], []

    def add(self, vtype, basename, ident, path, rank=-1, parent=None, name=None, properties=None):
        uniq = len(self.nodes)
        meta = {
            "type": vtype, "basename": basename, "name": name or "{}{}".format(basename, ident),
            "id": ident, "uniq_id": uniq, "rank": rank, "exclusive": False, "unit": "", "size": 1,
            "paths": {"containment": path},
        }
        if properties is not None:
            meta["properties"] = properties
        self.nodes.append({"id": str(uniq), "metadata": meta})
        if parent is not None:
            self.edges.append({"source": str(parent), "target": str(uniq),
                               "metadata": {"subsystem": "containment"}})
        return uniq


def build(nodes, racks, sockets_per_node):
    g = Graph()
    root = g.add("cluster", "cluster", 0, "/cluster0")
    by_host = {host: (rank, cores, props) for rank, host, cores, props in nodes}
    for rack_index, members in racks:
        rack_path = "/cluster0/rack{}".format(rack_index)
        rack = g.add("rack", "rack", rack_index, rack_path, parent=root)
        for host in members:
            rank, cores, props = by_host[host]
            node_path = "{}/{}".format(rack_path, host)
            node = g.add("node", "node", rank, node_path, rank=rank, parent=rack, name=host,
                         properties=props)
            if sockets_per_node == 0:
                for core in cores:
                    g.add("core", "core", core, "{}/core{}".format(node_path, core),
                          rank=rank, parent=node)
                continue
            for s, group in enumerate(socket_groups(cores, sockets_per_node)):
                socket_path = "{}/socket{}".format(node_path, s)
                socket = g.add("socket", "socket", s, socket_path, rank=rank, parent=node)
                for core in group:
                    g.add("core", "core", core, "{}/core{}".format(socket_path, core),
                          rank=rank, parent=socket)
    return {"graph": {"nodes": g.nodes, "edges": g.edges}}


def main():
    p = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    src = p.add_mutually_exclusive_group()
    src.add_argument("--config-path", help="broker config file with [[resource.config]] and "
                     "[bootstrap] hosts, without [resource] scheduling (default {})".format(DEFAULT_CONFIG_PATH))
    src.add_argument("--r", metavar="FILE", help="an RFC 20 R file instead of the broker config")
    p.add_argument("--rack", action="append", default=[], metavar="HOSTLIST",
                   help="the nodes of one rack (repeatable, in rack order); default: one rack")
    p.add_argument("--sockets-per-node", type=int, default=0, metavar="N",
                   help="split each node's cores into N sockets; 0, the default, puts cores "
                        "directly under the node, which plain flux-core requests need")
    p.add_argument("--qpu", action="append", type=parse_qpu, metavar="ID[=COUNT][:QUBITS]",
                   help="a QPM service id, its qpu count, and its qubits; repeatable; "
                        "replaces the defaults: {}".format(" ".join(DEFAULT_QPUS)))
    p.add_argument("output", help="where to write the scheduling key JSON")
    args = p.parse_args()
    qpus = args.qpu if args.qpu is not None else [parse_qpu(q) for q in DEFAULT_QPUS]

    if args.r:
        with open(args.r) as fh:
            r = json.load(fh)
    else:
        r = json.loads(subprocess.check_output(
            ["flux", "R", "parse-config", args.config_path or DEFAULT_CONFIG_PATH]))
    nodes = nodes_from_r(r)
    racks = racks_for(nodes, args.rack)
    doc = build(nodes, racks, args.sockets_per_node)

    qfw_resources.add_devices_to_graph(doc, qpus)
    with open(args.output, "w") as fh:
        json.dump(doc, fh)
    devices = [n["metadata"]["paths"]["containment"]
               for n in doc["graph"]["nodes"] if n["metadata"]["type"] == "qpu"]
    print("scheduling key written to {}: {} ranks, {} rack(s), {} socket(s) per node, hosts {}, qpus {}".format(
        args.output, len(nodes), len(racks), args.sockets_per_node,
        r["execution"]["nodelist"], devices))


if __name__ == "__main__":
    main()
