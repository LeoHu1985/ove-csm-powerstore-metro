# OCP + CSM PowerStore: Move to Metro Uniform (Co-located Both) – Manual Runbook

Environment: OCP 4.20 compact cluster (hebe3221/22/23, all in `master` pool), CSM 1.18 (csi-powerstore v2.18),
PowerStore 9H8FC64 `PSdc9f71d6d57f` (192.168.30.40, metro preferred) and JW4SK63 `PSaed80fa320a2` (192.168.30.45), FC.
All commands run from the jump server (sruser@192.168.30.24) unless noted. Credentials: see `Login Info.txt`.

Files needed (copy to the jump server, e.g. `~/metro/`):
- `99-master-multipath.yaml` – MachineConfig: writes `/etc/multipath.conf` + enables `multipathd`
- `powerstore-config-metro.json` – driver config with `hostConnectivity.metro.colocatedBoth`
- (`multipath.conf` – readable copy of what is embedded in the MachineConfig)

---

## 0. Pre-checks and backups

```bash
oc login https://192.168.30.219:6443 -u kubeadmin -p '<password>' --insecure-skip-tls-verify

mkdir -p ~/metro-backup && cd ~/metro-backup
oc get secret powerstore-config -n powerstore -o yaml > powerstore-config-before.yaml
oc get csm powerstore -n powerstore -o yaml > csm-before.yaml

oc get co | awk '$3!="True"||$4!="False"||$5!="False"'   # only header expected
oc get nodes; oc get mcp                                    # all Ready, master UPDATED=True
oc get vmi -A                                               # VMs Running
oc get hyperconverged -n openshift-cnv -o jsonpath='{.items[0].spec.evictionStrategy}'   # LiveMigrate
oc get csm -n powerstore                                    # STATE Succeeded
```

Prerequisites to confirm:
- FC zoning: every node must see target ports of BOTH arrays
  (`cat /sys/class/fc_remote_ports/rport-*/port_name` on a node shows 4 x `0x58ccf0...`).
- All metro sessions `OK` in PowerStore Manager (Protection > Replication), witness healthy.
- Node label `topology.kubernetes.io/zone=zone-ab` on all nodes (`oc get nodes -L topology.kubernetes.io/zone`).
  If missing: `oc label node <node> topology.kubernetes.io/zone=zone-ab`.
- Record host entries on both arrays (PowerStore Manager > Compute > Hosts & Host Groups).

## 1. Enable multipath on all nodes (rolling reboot)

```bash
oc apply -f 99-master-multipath.yaml
oc get mcp master -w
```

Recommended: once the first node is drained/rebooting, pause the pool, verify that node (step 2), then resume:

```bash
oc patch mcp master --type merge -p '{"spec":{"paused":true}}'
# ... verify first node ...
oc patch mcp master --type merge -p '{"spec":{"paused":false}}'
```

Done when `oc get mcp master` shows `UPDATED=True UPDATING=False DEGRADED=False` and `UPDATEDMACHINECOUNT=3`.
Each node is drained (VMs live-migrate) and rebooted one at a time.

## 2. Verify multipath on each node

```bash
oc debug node/hebe3221.hol.local      # repeat for hebe3222, hebe3223
chroot /host
systemctl is-active multipathd        # active
multipath -ll                         # one dm device per PowerStore LUN, no failed/faulty paths
exit; exit
```

Quick loop:

```bash
for n in hebe3221 hebe3222 hebe3223; do echo "## $n"
  oc debug node/$n.hol.local -q -- chroot /host bash -c 'systemctl is-active multipathd; multipath -ll | grep -c PowerStore; multipath -ll | grep -cE "failed|faulty"'
done
```

At this point (hosts still Local_Only) each metro LUN shows 8 paths with only 2 in the `prio=50` group.

## 3. Update the CSM driver secret

```bash
oc create secret generic powerstore-config -n powerstore \
  --from-file=config=powerstore-config-metro.json --dry-run=client -o yaml | oc replace -f -

oc get secret powerstore-config -n powerstore -o jsonpath='{.data.config}' | base64 -d | grep -c colocatedBoth   # 2
oc logs -n powerstore deploy/powerstore-controller -c driver --since=5m | grep -i "reloaded"                    # reloaded successfully
```

No pod restart is needed (driver hot-reloads). This only affects host entries the driver creates in future
(new/rebuilt nodes); existing host entries are changed in step 4.

## 4. Set existing hosts to Metro – Co-located Both (one node at a time)

Do this on BOTH arrays for each `csi-node-...-192.168.30.2x` host. Do NOT change `HEBE3224` (jump host).
Start with the node that has the fewest attached volumes (`oc get volumeattachment`).

**PowerStore Manager (GUI)** – https://192.168.30.40 and https://192.168.30.45:
Compute > Hosts & Host Groups > select host > Modify > Host Connectivity = **Metro Connectivity – Co-located Both** > Apply.

**Or via script (from Windows):**

```powershell
c:\workfolder\metro-backup\set-host-connectivity.ps1 -NodeIP 192.168.30.22
c:\workfolder\metro-backup\set-host-connectivity.ps1 -NodeIP 192.168.30.21
c:\workfolder\metro-backup\set-host-connectivity.ps1 -NodeIP 192.168.30.23
```

After each node, verify on that node:

```bash
oc debug node/hebe3221.hol.local -q -- chroot /host bash -c 'multipath -ll | grep -oE "prio=[0-9]+ status=[a-z]+" | sort | uniq -c; multipath -ll | grep -cE "failed|faulty"'
```

Expected for metro LUNs: `prio=50` group now has 4 paths (2 per array), 0 failed.
Non-metro LUNs (e.g. from `powerstore-sc-immediate`) only have 4 paths / 2 optimized – that is normal.

If the array refuses the change (volumes mapped): cordon + drain the node, delete its host entry on both arrays,
`oc delete pod -n powerstore <powerstore-node-pod-on-that-node>` (driver re-registers it as Co-located Both
because of step 3), verify, then `oc adm uncordon <node>`.

## 5. Final verification

```bash
curl -sk -u admin:'<password>' 'https://192.168.30.40/api/rest/host?select=name,host_connectivity'
curl -sk -u admin:'<password>' 'https://192.168.30.45/api/rest/host?select=name,host_connectivity'
# all csi-node-* = Metro_Optimize_Both, HEBE3224 = Local_Only

oc get mcp master; oc get co | awk '$3!="True"||$4!="False"||$5!="False"'
oc get csm -n powerstore; oc get pods -n powerstore; oc get vmi -A
```

- Metro sessions still all `OK` on both arrays.
- Optional: create a test PVC on `powerstore-metro` (handle should contain `:<remote-id>/PSaed80fa320a2`), then delete it.
- Optional (maintenance window): pause a metro session / fail one array and confirm VM I/O continues.

## Rollback

| Step | Rollback |
|---|---|
| 4 Host connectivity | Set hosts back to `Local Connectivity` in PowerStore Manager (or script with `-Connectivity Local_Only`) |
| 3 Secret | `oc replace -f ~/metro-backup/powerstore-config-before.yaml` |
| 1 Multipath | `oc delete mc 99-master-multipath` (rolling reboot again) – only after hosts are back to Local_Only |
