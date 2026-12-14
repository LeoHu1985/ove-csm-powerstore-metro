# Session Summary - 2026-11-23 to 2026-12-13

Environment: OCP 4.20.33 compact cluster (hebe3221/22/23), OpenShift Virtualization, Dell CSM for PowerStore
(certified operator, namespace `powerstore`), PowerStore .40 (`PSdc9f71d6d57f`) and .45 (`PSaed80fa320a2`),
RHEL jump host HEBE3224 (192.168.30.24). Credentials: see `Login Info.txt` (not repeated here).

---

## Current state (2026-12-13, end of session)

| Item | State |
|---|---|
| CSM operator | **v1.10.2**, subscription approval **Manual** (pending v1.11.3 InstallPlan - do not approve) |
| CSM | **1.15** (`spec.driver.configVersion: v2.15.1`), resiliency v1.14.0 enabled, state Succeeded |
| Driver secret | single array **.40** (`globalID`, FC, `isDefault`), no metro settings |
| Array hosts | 3 `csi-node-*` hosts on .40, **Local_Only**, 4 FC sessions each; no csi-node hosts on .45 |
| StorageClasses | `powerstore-sc-immediate` (default), `hostpath-csi-local`; **no** `powerstore-metro` |
| Node topology | hebe3221 and hebe3223 publish `192.168.30.40-fc`; hebe3222 publishes none (provisioning and attach still work on all nodes) |
| Node labels | `topology.kubernetes.io/zone=zone-ab` and `csi-powerstore.dellemc.com/192.168.30.40-fc` / `.45-fc` kept - existing PVs require them |
| VMs | 7 running: 6 on PowerStore (`yellow-scallop-35`, `testvm1-centos-local`, `1.18-local`, `centos-siemens-clone-1`, `centosmetro`, `drtest-local`) + `ps-witness`; 11 volume attachments |
| Array-side, not OCP | metro volumes `metro-demo` (mapped to HEBE3224) and `metroclone`; witness `ps-witness-ocp` registered on both arrays |

---

## Your major inputs (chronological)

1. Check whether a VM can use OCP node local storage (not PowerStore) and host the PowerStore witness on it.
   Choices: CentOS Stream 9, IP 192.168.30.60, node hebe3222, register on both arrays.
2. `VMCannotBeEvicted` alert on the witness VM.
3. "unable to delete volume - snapshots still exist" error, then "delete all 6" VM snapshots.
4. `HPPSharingPoolPathWithOS` alert (explained, no change).
5. fio testing: upload `fio_cron.sh` to centosmetro-clone-01..12 (VM login provided), schedule on all 12,
   summarize results; add a 35G `powerstore-sc-immediate` disk to clones 02-12; retarget to `/dev/vdd`,
   start 2026-12-08 12:00, logs in `/home/centos/local`; run, summarize run 2, compare both runs.
6. Save session history to markdown.
7. Downgrade #1 to operator 1.10 / CSM 1.15 (metro configured): steps, "proceed"; you deleted array hosts
   yourself; asked about switching to non-uniform metro.
8. Upgrade guidance CSM 1.15 -> 1.18: steps, in-place option B, runbook, "carry out the upgrade step by step".
9. Runbooks: simplify; applicability to a clean non-metro environment; non-metro runbook; GUI steps; GUI
   runbook; variant "no metro initially, add metro after upgrade".
10. Metro cleanup: delete all metro VMs incl. disks/snapshots (option 1); then unused metro PVCs, Released PVs,
    snapshots ("yes"); then remove metro StorageClass and metro settings.
11. Downgrade #2 to operator 1.10 / CSM 1.15 (non-metro), then host re-registration fix (option 2).
12. GUI upgrade performed by you: where is `spec.driver`; not visible in downloaded YAML -> ready-to-paste
    1.16.3 YAML; "it works, driver on 2.16" -> runbook updated; no Restart rollout for DaemonSets -> runbook
    updated; secret format check; hebe3222 only `.40-fc` -> pod restart + runbook note.
13. Remove metro VMs/PVCs (none existed) -> delete metro StorageClass (option 1) -> "local connectivity to
    array .40 only".
14. Downgrade #3 to operator 1.10 / CSM 1.15, then "yes" to host re-registration fix.
15. Session summaries.

---

## Work done, by topic

### PowerStore witness on node local storage
- HostPathProvisioner on `/var/hpvolumes` (boot NVMe), StorageClass `hostpath-csi-local`.
- VM `powerstore-witness/ps-witness` (CentOS Stream 9, 2 vCPU, 4 GiB, 30 GiB), localnet NAD `mgmt-localnet`
  on br-ex, static IP 192.168.30.60, NTP 192.168.30.9, firewall 443.
- `dell-witness-service` 1.1.0-6 (SHA-256 verified), registered on both arrays as `ps-witness-ocp`.
- `evictionStrategy: None` to clear `VMCannotBeEvicted`.
- Caveats: not a third failure domain; CentOS not on Dell's support matrix; VM pinned to hebe3222.

### Snapshot / volume cleanup
- Deleted 6 VM snapshots that blocked 5 Released metro PVs (343 GiB freed per array).

### fio tests (12 VMs, 4 jobs x QD32, 4k 80/20 random, 12 h)
- Run 1 (`/dev/vdc`): ~239k IOPS total; read 2.7-5 ms, write 12-22 ms; spikes up to 44 ms.
- Run 2 (`/dev/vdd`, 35G `powerstore-sc-immediate`): ~255k IOPS (+6.6%); read 5.1-8.5 ms, write 5.6-8.9 ms;
  worst window ~13 ms; 4 slower VMs (clone-04/07/09/11).

### CSM downgrades and upgrade
- **Downgrade #1** (metro): operator 1.14.0 -> 1.10.2, CSM 1.18 -> 1.15. Found v2.15.1 defects:
  1. reused array hosts -> node publishes no topology -> new PVCs fail (`no available topology found`);
  2. metro volumes cannot mount (remote leg staged with local array client: `fcTargets data must be in
     publish context`). Non-uniform metro is not an option on 2.15.
- **In-place upgrade** (CLI, executed 2026-12-11): operator 1.11.3 -> CSM 1.16.3 -> operator 1.12.2 -> 1.13.3
  -> CSM 1.18.0 -> operator 1.14.0; secret back to `hostConnectivity`; hebe3222 on .45 fixed to Co-located
  Both; 57/57 metro sessions OK, witness engaged, metro volume 8 paths.
- **Downgrade #2** (non-metro): same procedure; hosts re-registered by stopping 5 VMs and deleting hosts.
- **GUI upgrade** (by you, 2026-12-13): 1.15 -> 1.16.3 -> 1.18 via console; ready-to-paste
  `containerstoragemodule-powerstore-1.16.3.yaml`; metro re-added (Part 2) then removed again.
- **Downgrade #3** (single array .40): operator 1.14.0 -> 1.10.2, CSM 1.18 -> 1.15; 6 VMs stopped, .40
  csi-node hosts deleted and re-registered, volume test passed on all nodes, VMs restarted (runStrategy
  Always restored).

### Metro removal
- Deleted 25 metro VMs + 51 disks + 1 VM snapshot (option 1); then 12 unused metro PVCs, 2 Released PVs,
  3 metro-backed `centosmetro` snapshots (kept today's non-metro snapshot `centosmetro-snapshot-20261211-213458`).
- Deleted `powerstore-metro` StorageClass (twice - re-created during GUI Part 2), removed `hostConnectivity`
  from the secret, then reduced the secret to array .40 only, set .40 hosts to Local_Only, deleted .45
  csi-node hosts.

---

## Key findings

- **Operator <-> CSM window:** each operator manages 3 CSM releases (1.10: 1.13-1.15, 1.11: 1.14-1.16,
  1.12: 1.15-1.17, 1.13: 1.16-1.18, 1.14: 1.17-1.19). Order: operator 1.11.3 -> CSM 1.16.3 -> operator
  1.12.2 -> 1.13.3 -> CSM 1.18.0 -> operator 1.14.0.
- **OLM** needs a resync annotation on the subscription (`csm-upgrade/resync=<time>`) before each hop.
- **CSM CR 1.15 -> 1.16:** add `spec.version: v1.16.3`; delete 15 `image:` and 5 `configVersion:` lines and any
  `*_IMAGE` env (`NGINX_PROXY_IMAGE` is rejected with `spec.version`). Console YAML has `managedFields`;
  `spec:` was at line 93 of the download.
- **v2.15.1:** case-sensitive `globalID`; host-name bug (needs host delete + pod restart after every node pod
  restart; hosts can only be deleted with no volumes mapped); metro mount bug. Fixed from v2.16.
- **v2.16+:** existing hosts keep their connectivity (change in PowerStore Manager); a just-created host can
  miss FC sessions at driver start - restart that node's pod once more.
- **Console:** DaemonSets have no Restart rollout - delete the `powerstore-node` pods one at a time.
- **Node labels** `topology.kubernetes.io/zone` and `...45-fc` must stay (existing PVs require them).
- **Jump host sshd** blocks this PC temporarily ("Not allowed at this time") after many short SSH
  connections - batch commands into one session.

---

## Files

In `C:\workfolder`:
- `csm-upgrade-1.15-to-1.18-runbook.md` - metro, CLI, with execution log
- `csm-upgrade-1.15-to-1.18-nonmetro-runbook.md` - generic non-metro, CLI (merge script, version guard)
- `csm-upgrade-1.15-to-1.18-gui-runbook.md` - console: Part 1 upgrade (Procedures A/B/C), Part 2 add metro
- `containerstoragemodule-powerstore-1.16.3.yaml` - ready-to-paste 1.16.3 CR
- `witness\` - witness manifests (`01-hpp.yaml`, `02-net.yaml`, `03-vm.yaml`), RPM, helper scripts
- `csm-downgrade-backup\` - backup from downgrade #1

On the jump host (`~`): `csm-downgrade/`, `csm-downgrade2/`, `csm-downgrade3/`, `csm-upgrade/`, `vm-delete/`
(deleted VM definitions), `metro-remove/` (StorageClass and secret backups), `witness/`, `bin/virtctl`.
