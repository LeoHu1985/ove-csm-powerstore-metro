# CSM Replication for PowerStore (Async, RPO 5 min) - GUI Runbook

Deploy the CSM replication module, create an async replication StorageClass, protect a VM, fail over, run the VM
on the target array and reprotect - using the **OpenShift web console** and **PowerStore Manager**.

Environment (lab values, adjust for yours):

| Item | Value |
|---|---|
| OpenShift | 4.20 console (`https://console-openshift-console.apps.s-ps-ocp.hol.local`); newer consoles name the *Operators* menu *Ecosystem* |
| CSM | operator 1.14.0, CSM 1.18.0 (driver v2.18.0), namespace `powerstore`, CR `powerstore` |
| Source array | .40, `https://192.168.30.40`, globalID `PSdc9f71d6d57f`, name `9H8FC64` |
| Target array | .45, `https://192.168.30.45`, globalID `PSaed80fa320a2`, name `JW4SK63-6T2CTZ3` |
| Topology | single cluster: both arrays attached to this cluster, `remoteClusterID: self` |

Status: steps 1-7 were executed on this lab on 2026-12-16 (CLI equivalents of each click). Step 8 (failback) and
the GUI wording of PowerStore Manager menus are not tested - menu names may differ slightly by PowerStoreOS version.

---

## 1. Prerequisites

| Check | Where | Expected |
|---|---|---|
| CSM 1.16 or later running | *Operators > Installed Operators* (project `openshift-operators`) > Dell CSM > **Container Storage Module** tab | `powerstore` **Succeeded**, version v1.18.0 |
| Arrays paired with async capability | PowerStore Manager (.40) > *Protection > Remote Systems* | remote system `JW4SK63-6T2CTZ3`, capabilities include **Asynchronous Block Replication**, data connection **OK** |
| Replication network | PowerStore Manager (both arrays) > *Settings > Network IPs > Storage* | replication IPs configured and **mapped for replication** (lab: .40 = .80-.83, .45 = .84-.87) |
| Both arrays in the driver secret | *Workloads > Secrets* (project `powerstore`) > `powerstore-config` > **Reveal values** | two `arrays` entries with `globalID` of .40 and .45 |
| Nodes see both arrays | *Home > Search* > Resources **CSINode** > each node > **YAML** > `topologyKeys` | `...192.168.30.40-fc` **and** `...192.168.30.45-fc` |

If the secret lists only one array, add the second array (endpoint, globalID, credentials, `blockProtocol`) and
restart the driver node pods (*Workloads > Pods* > `powerstore-node-...` > **Delete Pod**, one at a time).

## 2. Enable the replication module

1. *Operators > Installed Operators* > **Dell Container Storage Modules** > **Container Storage Module** tab >
   `powerstore` > **YAML**.
2. Find (Ctrl+F) `name: replication` under `spec.modules` and set it as below (CSM 1.18 / operator 1.14 values;
   no `image:` or `configVersion:` lines):

   ```yaml
     - name: replication
       enabled: true
       components:
         - name: dell-csi-replicator
           envs:
             - name: X_CSI_REPLICATION_PREFIX
               value: replication.storage.dell.com
             - name: X_CSI_REPLICATION_CONTEXT_PREFIX
               value: powerstore
         - name: dell-replication-controller-manager
           envs:
             - name: REPLICATION_CTRL_LOG_LEVEL
               value: info
             - name: REPLICATION_CTRL_LOG_FORMAT
               value: json
             - name: REPLICATION_CTRL_REPLICAS
               value: "1"
             - name: RETRY_INTERVAL_MIN
               value: 1s
             - name: RETRY_INTERVAL_MAX
               value: 5m
             - name: DISABLE_PVC_REMAP
               value: "false"
             - name: ENABLE_KUBEVIRT_PVC_REMAP
               value: "false"
             - name: REPLICATION_ALLOW_PVC_CREATION_ON_TARGET
               value: "false"
   ```

3. **Save** (on a conflict: **Reload**, re-apply the change, Save).
4. Verify (about 1 minute):
   - CSM instance `powerstore` returns to **Succeeded**.
   - *Workloads > Pods*, project `powerstore`: both `powerstore-controller-...` pods **8/8** (new container
     `dell-csi-replicator`); node pods unchanged 3/3.
   - Project `dell-replication-controller` exists; pod `dell-replication-controller-manager-...` **Running**.
   - *Administration > CustomResourceDefinitions*: `DellCSIReplicationGroup` and `DellCSIMigrationGroup` exist.

The CSI driver data path is not touched: running workloads are not affected (only the controller pods roll).

## 3. Create the replication StorageClasses

*Storage > StorageClasses > Create StorageClass* > **Edit YAML**. Create both (one at a time):

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: powerstore-replication            # use this one for workloads (source = .40)
provisioner: csi-powerstore.dellemc.com
reclaimPolicy: Delete
volumeBindingMode: Immediate
allowVolumeExpansion: true
parameters:
  arrayID: "PSdc9f71d6d57f"
  csi.storage.k8s.io/fstype: "ext4"
  replication.storage.dell.com/isReplicationEnabled: "true"
  replication.storage.dell.com/mode: "ASYNC"
  replication.storage.dell.com/rpo: "Five_Minutes"
  replication.storage.dell.com/remoteSystem: "JW4SK63-6T2CTZ3"
  replication.storage.dell.com/remoteClusterID: "self"
  replication.storage.dell.com/remoteStorageClassName: "powerstore-replication-target"
  replication.storage.dell.com/remotePVRetentionPolicy: "Delete"
  replication.storage.dell.com/remoteRGRetentionPolicy: "Delete"
  replication.storage.dell.com/ignoreNamespaces: "true"
  replication.storage.dell.com/volumeGroupPrefix: "csi"
```

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: powerstore-replication-target     # target side, used by the replication module
provisioner: csi-powerstore.dellemc.com
reclaimPolicy: Delete
volumeBindingMode: Immediate
allowVolumeExpansion: true
parameters:
  arrayID: "PSaed80fa320a2"
  csi.storage.k8s.io/fstype: "ext4"
  replication.storage.dell.com/isReplicationEnabled: "true"
  replication.storage.dell.com/mode: "ASYNC"
  replication.storage.dell.com/rpo: "Five_Minutes"
  replication.storage.dell.com/remoteSystem: "9H8FC64"
  replication.storage.dell.com/remoteClusterID: "self"
  replication.storage.dell.com/remoteStorageClassName: "powerstore-replication"
  replication.storage.dell.com/remotePVRetentionPolicy: "Delete"
  replication.storage.dell.com/remoteRGRetentionPolicy: "Delete"
  replication.storage.dell.com/ignoreNamespaces: "true"
  replication.storage.dell.com/volumeGroupPrefix: "csi"
```

Parameter notes:
- `rpo`: `Five_Minutes` (others: `Fifteen_Minutes`, `Thirty_Minutes`, `One_Hour`, ...).
- `remoteSystem`: name of the **other** array as listed in this array's *Remote Systems*.
- `ignoreNamespaces: "true"` - **required for VMs** created from the shared boot sources: OpenShift Virtualization
  clones the root disk in `openshift-virtualization-os-images` first; with `"false"` the root disk lands in a
  different volume group than the VM's other disks and gets no CSM replication group (tested). With `"true"` all
  volumes of this StorageClass share one volume group / one replication session.
- For several independent groups create additional StorageClass pairs with a different `volumeGroupPrefix`.
- StorageClass parameters cannot be edited later - delete and re-create the StorageClass (existing volumes keep
  their settings).

## 4. Protect a VM

1. *Virtualization > VirtualMachines > Create* (e.g. from the CentOS Stream 9 template) > **Customize** >
   *Storage*: set the root disk and any additional disks to StorageClass **powerstore-replication**
   (access mode RWX, volume mode Block for live migration).
2. Create and start the VM.
3. Verify in OpenShift:
   - *Storage > PersistentVolumes*: for each VM disk PV `csivol-...` there is a `replicated-csivol-...` PV
     (StorageClass `powerstore-replication-target`, status *Available*, claim `reserved/reserved`).
   - *Home > Search* > Resources **DellCSIReplicationGroup**: `rg-<id>` and `replicated-rg-<id>`, State **Ready**,
     link state **SYNCHRONIZED** (YAML: `status.replicationLinkState.state`).
4. Verify in PowerStore Manager (.40):
   - *Storage > Volume Groups*: `csi-JW4SK63-6T2CTZ3-Five_Minutes` contains **all** VM disks, protection policy
     `pp-csi-JW4SK63-6T2CTZ3-Five_Minutes`.
   - *Protection > Replication*: one asynchronous session, state **OK**, role Source, last sync within 5 min.
   - On .45 the same volume group name exists as replication destination.

## 5. Planned failover to the target array

1. *Virtualization > VirtualMachines* > VM > **Actions > Stop**; wait until **Stopped**.
2. *Home > Search* > **DellCSIReplicationGroup** > `rg-<id>` (the one **without** `replicated-`) > **YAML**:
   under `spec:` add or change

   ```yaml
   spec:
     action: FAILOVER_REMOTE
   ```

   **Save**.
3. Watch `status.state`: `FAILOVER_REMOTE_IN_PROGRESS` -> `Ready`, `status.replicationLinkState.state` =
   **FAILEDOVER**, `status.lastAction.condition` = *Action FAILOVER_REMOTE succeeded* (lab: about 60 s).
4. PowerStore Manager: session state **Failed Over**; .45 = Source, .40 = Destination.

Other actions (same field): `UNPLANNED_FAILOVER_REMOTE` (source array down), `SUSPEND`, `RESUME`, `SYNC`.

## 6. Run the VM from the target array

The VM's PVCs still point at the .40 volumes (now read-only). Point them at the `replicated-...` PVs:

1. **Protect the volumes first**: *Storage > PersistentVolumes* > for each of the 4 PVs (`csivol-...` and
   `replicated-csivol-...` of every VM disk) > **YAML** > `spec.persistentVolumeReclaimPolicy: Retain` > Save.
2. For each `replicated-csivol-...` PV > **YAML**: replace `spec.claimRef` with the new claim

   ```yaml
   spec:
     claimRef:
       apiVersion: v1
       kind: PersistentVolumeClaim
       namespace: rep-vm
       name: rep-test-vm-rootdisk-dr        # one per disk, e.g. rep-test-vm-data-dr
   ```

3. *Storage > PersistentVolumeClaims > Create PersistentVolumeClaim* > **Edit YAML**, one per disk:

   ```yaml
   apiVersion: v1
   kind: PersistentVolumeClaim
   metadata:
     name: rep-test-vm-rootdisk-dr
     namespace: rep-vm
   spec:
     accessModes: [ReadWriteMany]
     volumeMode: Block
     storageClassName: powerstore-replication-target
     volumeName: replicated-csivol-<id>      # the PV from step 2
     resources:
       requests:
         storage: 30Gi                        # = PV capacity
   ```

   Wait for **Bound**.
4. VM > **YAML**: download a backup copy, then
   - delete the `spec.dataVolumeTemplates` block (the DataVolumes themselves remain),
   - under `spec.template.spec.volumes` change each disk from `dataVolume: {name: ...}` to
     `persistentVolumeClaim: {claimName: <new -dr PVC>}`.

   Save.
5. **Actions > Start**. Verify: VM Running; PowerStore Manager .45 > the volumes are mapped to the node's host;
   on .40 they are not mapped. In the guest: data from before the failover is present and writes work
   (lab: OS booted, fio files intact, write test OK).

`ENABLE_KUBEVIRT_PVC_REMAP: "true"` in the module (step 2) is meant to automate this remap; it was not tested here.

## 7. Reprotect (target becomes protected source)

1. *Home > Search* > **DellCSIReplicationGroup** > `replicated-rg-<id>` > **YAML**:

   ```yaml
   spec:
     action: REPROTECT_LOCAL
   ```

   **Save**.
2. Result (lab: about 10 s): `replicated-rg-<id>` Ready / **SYNCHRONIZED**, *Action REPROTECT_LOCAL succeeded*;
   PowerStore Manager: session **OK**, .45 = Source, .40 = Destination, RPO 5 min. The VM keeps running.

## 8. Failback to the original array (not tested)

1. Stop the VM.
2. `replicated-rg-<id>` > YAML > `spec.action: FAILOVER_REMOTE` (fails over from .45 back to .40); wait for
   FAILEDOVER.
3. `rg-<id>` > YAML > `spec.action: REPROTECT_LOCAL` (.40 source again, replicating to .45).
4. Restore the VM definition from the backup (original `dataVolumeTemplates` / volumes pointing at the original
   PVCs), start the VM.
5. Delete the `-dr` PVCs; set the PVs' reclaim policy back to `Delete` if desired.

## 9. Delete replicated volumes / clean up

The driver cannot delete a volume that is still a member of a replicated volume group (PV stays *Released*,
event `VolumeFailedDelete ... cannot be deleted because it is involved in ... replication`). Unprotect first:

1. Delete the VM (or PVCs) in OpenShift.
2. PowerStore Manager, **both arrays**: *Storage > Volume Groups* > `csi-...` > **Protect** > *Unassign Protection
   Policy* (ends the session) > then **Delete** the volume group (volumes are kept).
3. OpenShift: *Home > Search* > **DellCSIReplicationGroup**: for each RG > YAML > remove `metadata.finalizers` >
   Save > Delete. *Storage > PersistentVolumes*: remove the `replication.storage.dell.com/replicationProtection`
   finalizer from the PVs; delete the `replicated-...` PVs. The source PVs are then deleted by the driver.
4. PowerStore Manager: delete leftover volumes on .45, and the unused policy `pp-csi-...` /
   rule `rr-csi-...` (*Protection > Protection Policies* / *Replication Rules*).

## Troubleshooting

| Symptom | Cause / action |
|---|---|
| `oc get dellcsireplicationgroups`: *server doesn't have a resource type* right after enabling | stale client discovery cache - log in again / clear `~/.kube/cache` (console unaffected) |
| VM root disk has no `replicated-...` PV, own volume group `csi-openshift-virtualization-os-images-...` | `ignoreNamespaces: "false"` - re-create StorageClasses with `"true"` and re-create the VM (section 3) |
| PV stuck *Released* after PVC delete | volume still in a replicated volume group - section 9 |
| RG `status.lastAction` shows an error | check `dell-replication-controller-manager` logs (project `dell-replication-controller`) and the `dell-csi-replicator` container logs in `powerstore-controller-...` |
| Session not OK | PowerStore Manager > *Protection > Remote Systems* data connection, replication IPs, latency |
