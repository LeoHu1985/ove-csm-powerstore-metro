# Session Summary - 2026-12-10

## PowerStore Witness on OCP Node Local Storage

### Task
Create a VM using OCP node local storage (not PowerStore) and deploy PowerStore witness on it.

### Implementation
- **Storage:** Enabled OpenShift Virtualization's HostPathProvisioner using `/var/hpvolumes` on each node's boot NVMe (894Gi, ~735Gi free on hebe3222). Created StorageClass `hostpath-csi-local`.
- **VM:** `ps-witness` in namespace `powerstore-witness`, CentOS Stream 9, 2 vCPU, 4 GiB RAM, 30 GiB disk, fixed to `hebe3222`. Static IP 192.168.30.60 on localnet network (br-ex).
- **Witness:** Dell `dell-witness-service` 1.1.0-6, installed from Dell with SHA-256 verified. Java 17 and SQLite installed through lab proxy (192.168.30.8:8118). Port 443 open.
- **Time sync:** Configured NTP to 192.168.30.9 (same as PowerStore arrays).
- **Registration:** Registered on both PowerStore arrays (.40 and .45) using token from witness script. All 66 metro sessions (33 per array) show witness as **Engaged**.

### Important Notes
- **Not a supported design:** Witness should be in a third failure domain, not on the same cluster.
- **Not on Dell's OS support list:** CentOS Stream 9 is not supported; RHEL, SLES and openSUSE are.
- **Tied to one node:** VM cannot live-migrate and goes down when hebe3222 goes down.
- **May block node maintenance:** Set `evictionStrategy: None` to avoid VMCannotBeEvicted alert. Draining hebe3222 will stop the VM.
- **Manifests:** Saved in `C:\workfolder\witness\` and `~/witness` on RHEL jump host.

---

## VMCannotBeEvicted Alert Fix

### Issue
Alert firing for `ps-witness` VM because it uses default `LiveMigrate` eviction strategy but cannot migrate on local storage.

### Fix
Set `evictionStrategy: None` on the VM and restarted it. Witness was offline for about 1 minute. Arrays re-engaged automatically.

### Trade-off
When hebe3222 is drained, the witness VM is shut down instead of blocking the drain. It restarts automatically when the node comes back.

---

## Old VM Snapshot Cleanup

### Issue
5 PVs stuck in `Released` state with error: "unable to delete volume -- 1 snapshots based on this volume still exist."

### Cause
6 VM snapshots (from restores) still had array snapshots based on old volumes. These volumes were no longer in use.

### Fix
Deleted all 6 VM snapshots:
- `cloud-bootcamp-demo-snapshot-20261026-114444`
- `centos1-snapshot-20261015-221524`
- `centos1-snapshot-20261016-024613`
- `centos-test-metro-snapshot-20261003-220817`
- `centos-test-metro-snapshot-20261004-224848`
- `siemens-metro-demo-snapshot-20261022-033030`

### Result
- All 5 PVs deleted after CSI driver retry.
- 343 GiB of metro capacity freed on each array (plus snapshot space).
- Metro sessions reduced from 33 to 28 per array.
- Running VMs unaffected (on restored disks).

---

## FIO Test - Run 1 (on /dev/vdc)

### Setup
- Uploaded `fio_cron.sh` to 12 VMs (`centosmetro-clone-01` through `-12`).
- Scheduled fio test for 2026-12-07 12:00, 12 hours, on `/dev/vdc`.
- 80% read, 20% write, 4k blocks, 4 jobs at queue depth 32.

### Results
- All 12 runs completed at 00:00 with `rc=0`.
- **Total IOPS:** 239,311 (191,462 read, 47,849 write)
- **Per-VM read IOPS range:** 12.3k to 22.2k
- **Read latency:** 2.7-5 ms avg
- **Write latency:** 12-22 ms avg
- **Variation (CV):** 3.7-7.4%
- **Occasional spikes:** up to 44 ms writes, 38 ms reads

---

## 35G Disk Addition

### Task
Add 35G disk with `powerstore-sc-immediate` storage class to each VM from -02 to -12.

### Implementation
- Created 11 DataVolumes: `dv-centosmetro-clone-NN-disk-35g`
- RWX, Block mode, blank disk, `powerstore-sc-immediate` SC
- Hot-plugged to VMs using `virtctl addvolume --persist --bus=virtio`
- All show as `Ready` on `/dev/vdd` (35G) in guests
- Persisted in VM spec

### Note
`centosmetro-clone-01` already had a similar 35G disk added earlier.

---

## FIO Test - Run 2 (on /dev/vdd)

### Setup
- Updated `fio_cron.sh`:
  - Changed `DEVICE` from `/dev/vdc` to `/dev/vdd`
  - Changed `START_TIME` to `2026-12-08 12:00`
  - Changed `LOG_DIR` from `/home/centos/metro` to `/home/centos/local`
- Uploaded to all 12 VMs and scheduled.

### Results
- All 12 runs completed at 00:00 with `rc=0`.
- **Total IOPS:** 255,072 (204,072 read, 51,000 write) - +6.6% vs run 1
- **Per-VM read IOPS range:** 12.1k to 19.7k
- **Read latency:** 5.1-8.5 ms avg (+59% vs run 1)
- **Write latency:** 5.6-8.9 ms avg (-62% vs run 1)
- **Variation (CV):** 5.5-9.1%
- **Fewer spikes:** worst window ~13 ms vs 44 ms in run 1
- **Two groups:** 8 VMs at ~19.2-19.7k read IOPS, 4 VMs (clone-04, -07, -09, -11) at ~12.1k

### Comparison with Run 1
- **Writes much faster, reads slower:** Latency gap closed from 1:4.5 to 1:1.1
- **Better stability:** Fewer extreme latency spikes
- **Different slow VMs:** clone-04 slow in both runs; clone-05, -06, -12 slow in run 1 but fast in run 2; clone-07, -09, -11 slow in run 2 but not in run 1
- **Cause unknown:** Different disk (`/dev/vdd` vs `/dev/vdc`), possibly different node placement or storage class configuration

---

## Files and Scripts

### Created/Modified
- `C:\workfolder\witness\01-hpp.yaml` - HostPathProvisioner and StorageClass
- `C:\workfolder\witness\02-net.yaml` - NetworkAttachmentDefinition for localnet
- `C:\workfolder\witness\03-vm.yaml` - Witness VM definition
- `C:\workfolder\witness\dell-witness-service-1.1.0-6.noarch.rpm.signed` - Witness RPM
- `C:\workfolder\fio_cron.sh` - FIO test scheduler script
- `C:\workfolder\witness\analyze.py` - FIO log analysis script
- Various helper scripts on RHEL jump host in `~/witness/`

### Log Locations
- Witness: `/home/centos/metro/` (not used)
- FIO run 1: `/home/centos/metro/storage_perf_*.log`
- FIO run 2: `/home/centos/local/storage_perf_*.log`

---

## Credentials

### RHEL Jump Host
- `sruser@192.168.30.24` / `Un1versal`

### OCP Cluster
- `kubeadmin` / `wfINc-ym88F-N4nkW-cwqaI`
- Console: https://console-openshift-console.apps.s-ps-ocp.hol.local
- API: https://192.168.30.219:6443

### PowerStore Arrays
- 192.168.30.40 - admin / Password123!
- 192.168.30.45 - admin / Password123!

### VMs (centosmetro-clone-01 through -12)
- `centos` / `<YOUR_PASSWORD>`

### Witness VM (ps-witness)
- `cloud-user` / `Un1versal`
- IP: 192.168.30.60
