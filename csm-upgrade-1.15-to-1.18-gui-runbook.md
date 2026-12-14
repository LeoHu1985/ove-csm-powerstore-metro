# CSM PowerStore: Upgrade CSM 1.15 -> 1.18 (Operator 1.10 -> 1.14), then Add Metro - GUI Runbook

Tools: OpenShift web console (OCP 4.20) and PowerStore Manager. No CLI required.
Applies to CSM installed with the certified operator **Dell Container Storage Modules** from OperatorHub
(all-namespaces mode, project `openshift-operators`), CR `powerstore` in project `powerstore`.

Starting point: **no metro configuration at all** - no metro StorageClass, no metro settings in the driver
secret. Metro is added in Part 2, after the upgrade, because CSM 1.15 cannot mount metro volumes
(driver defect) and the `hostConnectivity` secret format needs driver v2.16 or later.

| | Start | After Part 1 | After Part 2 |
|---|---|---|---|
| Operator | 1.10.x | 1.14.0 | 1.14.0 |
| CSM / driver | 1.15 / v2.15.x | 1.18.0 / v2.18.0 | 1.18.0 / v2.18.0 |
| Metro | none | none | uniform metro (Co-located Both), `powerstore-metro` StorageClass |

CLI equivalents: `csm-upgrade-1.15-to-1.18-nonmetro-runbook.md` (Part 1) and `metro-uniform-runbook.md` (Part 2).

Console navigation used below (on newer consoles the **Operators** menu is named **Ecosystem**):

- **Dell CSM page** = *Operators > Installed Operators*, project **openshift-operators**, click
  **Dell Container Storage Modules**.
- **CSM instance** = Dell CSM page > **Container Storage Module** tab > **powerstore**.

---

# Part 1 - Upgrade

Order (fixed - each operator only manages three CSM releases):

```
Operator 1.11.3 -> CSM 1.16.3 -> Operator 1.12.2 -> 1.13.3 -> CSM 1.18.0 -> Operator 1.14.0
```

Impact: driver pods restart at every step. Running pods and VMs keep their volumes, but avoid VM
start/stop/migrate and new PVCs during the upgrade. FC only: on CSM 1.15 a node can briefly stop publishing
topology when its driver pod restarts (new PVCs fail with `no available topology found`); this clears once
CSM 1.16 is applied in step 3.

## Procedure A - Approve one operator upgrade

Used in steps 2, 4 and 6. Replace *TARGET* with the version named in the step.

1. Dell CSM page > **Subscription** tab. *Upgrade status* shows **1 requires approval**.
   - If it shows **Up to date** or a resolution error instead: **Actions > Edit annotations** >
     **Add more** > key `csm-upgrade/resync`, value = current time (any new value) > **Save**.
     Refresh after about 10 seconds; the pending upgrade appears. (Needed before every hop in testing.)
2. Click **1 requires approval** > **Preview InstallPlan**.
3. Confirm the InstallPlan lists `dell-csm-operator-certified.v`*TARGET*. If it shows a later version,
   **stop** - do not approve.
4. Click **Approve**.
5. *Operators > Installed Operators*: wait until the operator shows *TARGET* with status **Succeeded**
   (about 1 minute).
6. **CSM instance**: status may show **Pending** or **Failed** for up to a minute while the driver pods
   restart, then **Succeeded**. *Workloads > Pods* (project `powerstore`): all Running.

## Procedure B - Mount test

Used in steps 3, 7 and M6. Replace *SC* with the StorageClass to test.

1. *Home > Projects > Create Project* `csm-upgrade-test` (once).
2. *Storage > PersistentVolumeClaims* (project `csm-upgrade-test`) > **Create PersistentVolumeClaim** >
   StorageClass = *SC*, size 1 GiB > **Create**.
3. Use the volume: attach it to a test VM (*Virtualization > VirtualMachines > VM > Configuration > Storage >
   Add disk > Use existing PVC*), or create a pod from *Workloads > Pods > Create Pod* with the PVC mounted.
4. Pass = PVC **Bound**, pod/VM **Running**, data can be written.
   Fail = pod stuck in **ContainerCreating** - check the pod's **Events** tab.
5. Delete the test pod/VM and PVC (or delete the project when finished).

## Procedure C - Restart the driver node pods

Used in M2 and the Part 2 rollback. The console offers **Restart rollout** only for Deployments, not for
DaemonSets, so restart the `powerstore-node` pods by deleting them; the DaemonSet recreates each one within
seconds.

1. *Workloads > Pods*, project `powerstore`. In the filter box choose **Label** and enter
   `app=powerstore-node` (or filter by **Name** `powerstore-node`). There is one pod per node (3 here).
   Do **not** delete the `powerstore-controller-...` pods.
2. For the first pod: kebab menu (**⋮**) > **Delete Pod** > **Delete**.
3. Wait until its replacement (new name, age a few seconds) shows **3/3 Running**.
4. Repeat steps 2-3 for the remaining node pods, one at a time.
5. Check: *Workloads > DaemonSets* > `powerstore-node` shows 3 of 3 pods; all node pods have a recent age
   and restarts 0.

Running VMs and pods keep their mounted volumes while a node pod restarts; only new attach/detach on that
node waits about 30 seconds. Do not edit the DaemonSet YAML to force a restart - it is managed by the CSM
operator and changes are reverted.

## 1. Prepare

1. **Set Manual approval.** Dell CSM page > **Subscription** tab > click the **Update approval** value >
   **Manual** > **Save**.
   (With Automatic, OLM keeps upgrading the operator; operator 1.13+ cannot manage CSM 1.15.)
2. **Back up the CSM CR.** **CSM instance** > **YAML** tab > **Download**.
3. **Back up the secret.** *Workloads > Secrets*, project `powerstore` > `powerstore-config` > **YAML** >
   **Download**.
4. **Health check.** CSM instance status **Succeeded**; *Workloads > Pods* (project `powerstore`) all Running.

## 2. Operator 1.10 -> 1.11.3

Run **Procedure A** with *TARGET* = **1.11.3**.

## 3. CSM 1.15 -> 1.16.3

1. **CSM instance** > **YAML** tab. Two ways to make the change:
   - **Edit in place** in the console editor (edits a-h below), or
   - **Spec-only paste (recommended, tested 2026-12-14):** prepare only the new `spec:` block in a text
     editor (e.g. `containerstoragemodule-powerstore-1.16.3-spec-only.yaml`: starts with `spec:` /
     `version: v1.16.3`, no `image:`, `configVersion:` or `*_IMAGE` lines), then in the console:
     1. Click **Reload** (loads the current `metadata.uid` and `metadata.resourceVersion`).
     2. **Ctrl+F** `spec:`; select from `spec:` down to the line **before** `status:` and delete it.
        Leave `apiVersion`, `kind`, `metadata` and `status` untouched.
     3. Paste the prepared `spec:` block in its place (`spec:` in column 1, like `metadata:`).
     4. **Save** immediately (the operator updates the object often; if a conflict appears, Reload and
        repeat 2-4).

   **Do not paste a whole previously downloaded CR.** Its `metadata.uid` / `resourceVersion` belong to the
   object at download time and the console's Save is a full update:
   - if the CR was re-created since (e.g. after a downgrade) the save fails with
     *Precondition failed: UID in precondition: ..., UID in object meta: ...*;
   - if `resourceVersion` is removed the save fails with
     *Invalid value: 0x0: must be specified for an update* (field `metadata.resourceVersion`).
   CLI alternative without these constraints: `oc apply -f <full-file>` with `uid`, `resourceVersion`,
   `creationTimestamp`, `generation`, `managedFields` and `status` removed.

   Finding things in the YAML: there is no literal text `spec.driver` - it means the `driver:` key under
   `spec:`. Use **Ctrl+F** for `spec:`. In the console YAML (and its download), `spec:` comes after a long
   `metadata` block including `managedFields` (in the tested download: `spec:` at line 93, `driver:` at
   line 94, `modules:` at line 169, `status:` at line 284 of 294). Entries like `'f:driver':` inside
   `managedFields`, and the JSON strings in `metadata.annotations`, are not the real settings - never edit
   them. Only edit between `spec:` and `status:`.

2. Make these edits inside `spec:` (validated on this cluster, 2026-12-13):

   | # | Where | Change | Count in tested CR |
   |---|---|---|---|
   | a | directly under `spec:` | **add** `  version: v1.16.3` (same indent as `driver:`) | 1 |
   | b | `spec.driver` | **delete** `configVersion: v2.15.1` (it may appear after `sideCars:`, not at the top) | 1 |
   | c | `spec.driver.common` | **delete** `image: ...dell-csm-powerstore@sha256:...` | 1 |
   | d | `spec.driver.sideCars` | **delete** the `image:` of every sidecar (provisioner, attacher, registrar, resizer, snapshotter, csi-metadata-retriever, external-health-monitor) | 7 |
   | e | `spec.modules` (all four: authorization, resiliency, replication, observability - also the disabled ones) | **delete** each module's `configVersion:` | 4 |
   | f | `spec.modules[].components` | **delete** every component `image:` (karavi-authorization-proxy, podmon-controller, podmon-node, dell-csi-replicator, dell-replication-controller-manager, otel-collector, metrics-powerstore) | 7 |
   | g | `spec.modules` > observability > `otel-collector` > `envs` | **delete** the env entry `NGINX_PROXY_IMAGE` (both its `- name:` and `value:` lines). Any env whose name ends in `_IMAGE` is rejected once `spec.version` is set: *env NGINX_PROXY_IMAGE is forbidden when spec.version is set* | 1 |
   | h | everything else | **keep** unchanged: envs, nodeSelector, tolerations, replicas, `enabled` flags, args, `csiDriverSpec`, `authSecret` | - |

   Total: 15 `image:` lines, 5 `configVersion:` lines and 1 `_IMAGE` env removed; 1 `version:` line added.
   If any `image:` remains, the operator keeps running the old v2.15 image for that component.

   **List items that start with `- image:`** (most sidecars, e.g. `- image: ...csi-attacher...` followed by
   `name: attacher`): delete the `- image:` line and put the dash on the next line, so it becomes
   `- name: attacher`. Otherwise the list is broken.

   Before:

   ```yaml
       sideCars:
         - image: 'registry.k8s.io/sig-storage/csi-attacher@sha256:...'
           name: attacher
   ```

   After:

   ```yaml
       sideCars:
         - name: attacher
   ```

   Example fragment, **before** (lines marked `# DELETE` are removed):

   ```yaml
   spec:
     driver:
       configVersion: v2.15.1                                  # DELETE
       common:
         image: registry.../dell-csm-powerstore@sha256:...     # DELETE
         imagePullPolicy: IfNotPresent
       sideCars:
       - name: provisioner
         image: registry.k8s.io/sig-storage/csi-provisioner@sha256:...   # DELETE
         args: ["--volume-name-prefix=csivol"]
     modules:
     - name: resiliency
       configVersion: v1.14.0                                  # DELETE
       enabled: true
       components:
       - name: podmon-controller
         image: registry.../dell-csm-podmon@sha256:...         # DELETE
         args: [...]
   ```

   **After:**

   ```yaml
   spec:
     version: v1.16.3
     driver:
       common:
         imagePullPolicy: IfNotPresent
       sideCars:
       - name: provisioner
         args: ["--volume-name-prefix=csivol"]
     modules:
     - name: resiliency
       enabled: true
       components:
       - name: podmon-controller
         args: [...]
   ```

3. **Save**. Possible messages:
   - *env NGINX_PROXY_IMAGE is forbidden when spec.version is set* - edit **g** was missed.
   - *the object has been modified* (conflict) - the CR changed since the YAML was loaded: click
     **Reload**, then edit / paste the spec again.
   - *Precondition failed: UID in precondition ...* - a whole old CR was pasted; use the spec-only paste.
   - *Invalid value: 0x0: must be specified for an update* (`metadata.resourceVersion`) - metadata was
     replaced without a resourceVersion; Reload and use the spec-only paste.
   - YAML parse error - fix the indentation (usually a `- image:` list item, see above) and save again.
4. Wait: CSM instance status **Succeeded**; *Workloads > Pods* all Running.
5. Verify the version: *Workloads > Pods* > a `powerstore-node-...` pod > **Details** > container
   **driver** image shows `csi-powerstore:v2.16.x` (or a new digest compared to before).
6. Verify topology: *Home > Search* > Resources = **CSINode** > open each node > **YAML** > under
   `drivers` > `csi-powerstore.dellemc.com` > `topologyKeys` lists the array key, e.g.
   `csi-powerstore.dellemc.com/192.168.30.40-fc`. Allow about 1 minute after the pods start. If a node has
   no keys: *Workloads > Pods* > that node's `powerstore-node-...` pod > **Actions > Delete Pod**.
7. **Gate:** run **Procedure B** with your existing PowerStore StorageClass. Do not continue until it passes.

## 4. Operator 1.11.3 -> 1.12.2 -> 1.13.3

1. **Procedure A** with *TARGET* = **1.12.2**.
2. **Procedure A** with *TARGET* = **1.13.3**. (Controller pods show 7/7 containers from 1.13.)

## 5. CSM 1.16.3 -> 1.18.0

1. **CSM instance** > **YAML** tab > change `version: v1.16.3` to `version: v1.18.0` > **Save**.
2. Wait: status **Succeeded**, all pods Running.
3. Verify images (*Workloads > Pods* > pod **Details**): driver `csi-powerstore:v2.18.0`; podmon
   `podmon:v1.17.0` if resiliency is enabled.

## 6. Operator 1.13.3 -> 1.14.0

1. **Procedure A** with *TARGET* = **1.14.0**.
2. Leave **Update approval = Manual** (recommended), or set it back to **Automatic** on the **Subscription**
   tab.

## 7. Verify the upgrade

1. *Operators > Installed Operators*: Dell Container Storage Modules **1.14.0 Succeeded**; Subscription tab
   shows no pending approval.
2. **CSM instance**: status **Succeeded**; **YAML** shows `version: v1.18.0`.
3. *Workloads > Pods* (project `powerstore`): all Running, restarts 0.
4. **Procedure B** on every PowerStore StorageClass in use.
5. OpenShift Virtualization (if used): start a PowerStore VM > **Actions > Migrate** (completes) >
   **Snapshots** tab > **Take snapshot**, then delete it.
6. Resiliency (if enabled): *Workloads > Pods* > a `powerstore-controller-...` pod > **Logs** > container
   **podmon** > search `labelSelector` - one controller shows `podmon.dellemc.com/driver:csi-powerstore`.

---

# Part 2 - Add Uniform Metro (Co-located Both)

Uniform metro: every node is connected to **both** arrays and each volume is mirrored synchronously between
them; the host sees one device with optimized paths to both arrays. Example values below are from this lab
(.40 = `PSdc9f71d6d57f`, .45 = `PSaed80fa320a2`, remote system name `JW4SK63-6T2CTZ3`); replace with your own.

## M0. Prerequisites (check before starting)

| Item | Where to check / configure |
|---|---|
| Both arrays PowerStoreOS 3.0+ (witness: 3.6+) | PowerStore Manager > **Settings > Software Upgrades** |
| Each array has the other added as a **remote system** with metro capability | PowerStore Manager > **Protection > Remote Systems** (add with **Add**, per Dell metro setup guide). On the array that will be the StorageClass `arrayID` (preferred side), note the **name** of the other array in this list - it is the StorageClass `remoteSystem` value (lab: on .40 the remote system .45 is named `JW4SK63-6T2CTZ3`, capabilities include *Block Metro Active Active*) |
| Every node zoned (FC) to **both** arrays | After step M2, each `csi-node-...` host on **both** arrays shows initiators with active sessions (*Compute > Hosts & Host Groups > host > Initiators*) |
| Multipath enabled on all nodes | *Compute > Nodes > node > Terminal* tab: `chroot /host`, `systemctl is-active multipathd` = `active`. If not: *Compute > MachineConfigs > Create MachineConfig* with `99-master-multipath.yaml` (rolling reboot of all nodes - wait until *Compute > MachineConfigPools* shows **Updated**) |
| Both arrays in the driver secret | *Workloads > Secrets > powerstore-config* > **YAML** / **Reveal values** - the `config` lists both endpoints. If only one is listed, the second is added in M2 |
| Witness (recommended) | PowerStore Manager > **Protection > Metro Witness**. Install and register a witness on both arrays before or after Part 2 |

## M1. Label the nodes

For uniform metro (Co-located Both) all nodes get the same zone label.

1. *Compute > Nodes* > select a node > **Actions > Edit labels**.
2. Add `topology.kubernetes.io/zone=zone-ab` > **Save**.
3. Repeat for every worker node that uses PowerStore.

## M2. Add metro settings to the driver secret

1. *Workloads > Secrets*, project `powerstore` > `powerstore-config` > **Actions > Edit Secret**.
2. Replace the `config` value with a configuration that lists **both** arrays, each with
   `hostConnectivity.metro.colocatedBoth` matching the label from M1. Keep the existing endpoint, user,
   password, `globalID` and protocol values; add the second array if it is not there:

   ```yaml
   arrays:
     - endpoint: "https://192.168.30.40/api/rest"
       globalID: "PSdc9f71d6d57f"
       username: "admin"
       password: "Password123!"
       skipCertificateValidation: true
       isDefault: true
       blockProtocol: "FC"
       hostConnectivity:
         metro:
           colocatedBoth:
             nodeSelectorTerms:
               - matchExpressions:
                   - key: "topology.kubernetes.io/zone"
                     operator: "In"
                     values: ["zone-ab"]
     - endpoint: "https://192.168.30.45/api/rest"
       globalID: "PSaed80fa320a2"
       username: "admin"
       password: "Password123!"
       skipCertificateValidation: true
       blockProtocol: "FC"
       hostConnectivity:
         metro:
           colocatedBoth:
             nodeSelectorTerms:
               - matchExpressions:
                   - key: "topology.kubernetes.io/zone"
                     operator: "In"
                     values: ["zone-ab"]
   ```

   (YAML or the equivalent JSON both work. `globalID` must equal each array's global ID, shown in
   PowerStore Manager under **Settings > Properties** / cluster name details.)
3. **Save**.
4. Restart the driver node pods (**Procedure C**). This registers the nodes on any newly added array,
   with Co-located Both connectivity.
5. Check: *Home > Search > CSINode* > each node > **YAML** > `topologyKeys` lists **both** arrays
   (`...192.168.30.40-fc` and `...192.168.30.45-fc`) and `topology.kubernetes.io/zone`.

   **If a node lists only one array:** the driver publishes topology only once, at pod start, and checks
   for active FC sessions right after it creates a new host on an array. A just-created host often has no
   sessions yet, so that array is left out (driver log: `there is no active FC sessions`). Confirm in
   PowerStore Manager (*Compute > Hosts & Host Groups* > that host > **Initiators**) that the host now has
   active sessions, then delete only that node's `powerstore-node-...` pod once more (Procedure C, step 2).
   The node then lists both arrays. (Seen on hebe3222 on 2026-12-13; fixed by one pod restart.)

## M3. Set existing hosts to Co-located Both

The driver only applies `hostConnectivity` to hosts it **creates**. Hosts that already existed (registered
as local during the CSM 1.15 era) keep their old setting and must be changed on the arrays.

On **both** arrays, PowerStore Manager > **Compute > Hosts & Host Groups**:

1. Check each `csi-node-...` host's **Host Connectivity** column. Leave non-CSI hosts (e.g. a jump host) alone.
2. For every `csi-node-...` host that is not **Metro Connectivity - Co-located Both**: select it >
   **Modify** > Host Connectivity = **Metro Connectivity - Co-located Both** > **Apply**.
   Work one node at a time, starting with the node that has the fewest attached volumes.
3. If the array refuses the change (host has volumes mapped):
   *Compute > Nodes* > node > **Actions > Mark as unschedulable**, then drain it (move or stop its VMs/pods),
   delete that node's host entry on **both** arrays, delete that node's `powerstore-node-...` pod
   (*Workloads > Pods > Actions > Delete Pod*) - the driver re-registers it as Co-located Both - then
   **Actions > Mark as schedulable**.

Result: every `csi-node-...` host on both arrays shows **Metro Connectivity - Co-located Both**.

## M4. Create the metro StorageClass

1. *Storage > StorageClasses* > **Create StorageClass** > **Edit YAML**.
2. Paste (set `arrayID` = the preferred array's `globalID`, `remoteSystem` = the remote system name from M0):

   ```yaml
   apiVersion: storage.k8s.io/v1
   kind: StorageClass
   metadata:
     name: powerstore-metro
   provisioner: csi-powerstore.dellemc.com
   reclaimPolicy: Delete
   volumeBindingMode: Immediate
   allowVolumeExpansion: true
   parameters:
     arrayID: "PSdc9f71d6d57f"
     replication.storage.dell.com/isReplicationEnabled: "true"
     replication.storage.dell.com/mode: "METRO"
     replication.storage.dell.com/remoteSystem: "JW4SK63-6T2CTZ3"
     csi.storage.k8s.io/fstype: "ext4"
   ```

3. **Create**.
4. Optional: to make it the default, open the StorageClass > **Actions > Edit annotations** > add
   `storageclass.kubernetes.io/is-default-class` = `true` (and set the old default's annotation to `false`).

## M5. OpenShift Virtualization (if used)

1. *Home > Search* > Resources = **StorageProfile** > `powerstore-metro` > **YAML**. `status.claimPropertySets`
   should list `ReadWriteMany` + `Block` first (CDI fills this in automatically for the PowerStore
   provisioner). RWX Block is required for VM live migration.
2. Optional: to create new VMs and boot sources on metro by default, set the virtualization default class:
   StorageClass `powerstore-metro` > **Actions > Edit annotations** > add
   `storageclass.kubevirt.io/is-default-virt-class` = `true`.

## M6. Verify metro

1. **Procedure B** with *SC* = `powerstore-metro`. PVC **Bound**, pod/VM **Running**.
2. PowerStore Manager > **Protection > Replication**: a new metro session for the test volume, state
   **OK** (it may show *Switching to Metro Sync* for a short time after creation). With a witness registered,
   **Protection > Metro Witness** shows it **OK** and the session shows the witness engaged.
3. Paths on the node running the test pod/VM: *Compute > Nodes* > node > **Terminal** > `chroot /host` >
   `multipath -ll`. The metro device shows two path groups, `prio=50 status=active` with paths to **both**
   arrays and `prio=10 status=enabled`; no `failed`/`faulty` paths. (In this lab: 8 paths, 4 per array.)
4. VM test: create or clone a VM onto `powerstore-metro`, start it, **Actions > Migrate**, take and delete a
   snapshot.
5. Delete the test resources. The test volume and its metro session disappear from both arrays.

## Rollback (Part 2)

| Step | Rollback |
|---|---|
| M4/M5 | Delete PVCs on `powerstore-metro`, then delete the StorageClass (and remove any default annotations) |
| M3 | On both arrays set the `csi-node-...` hosts back to **Local Connectivity** (no metro volumes may be mapped) |
| M2 | Edit Secret back to the backup from step 1.3, then restart the node pods (**Procedure C**) |
| M1 | *Compute > Nodes > Edit labels* - remove `topology.kubernetes.io/zone` |

Part 1 cannot be rolled back in the console (no in-place operator downgrade); see the Rollback section of
the CLI runbooks.

## Reference - real run on this cluster (2026-12-11)

- Every operator hop needed the `csm-upgrade/resync` annotation before the next InstallPlan appeared.
- CSM 1.16.3 -> 1.18.0 worked in one edit. CSM 1.15 could not mount metro volumes; 1.16+ could.
- Step 3 via the console (2026-12-13): the downloaded CR needed 15 `image:` lines, 5 `configVersion:` lines
  and the `NGINX_PROXY_IMAGE` env removed plus `version: v1.16.3` added; after **Save** the driver came up
  as csi-powerstore v2.16.0.
- After switching the secret to `hostConnectivity`, existing hosts kept their connectivity; one host
  (hebe3222 on .45) had to be changed to **Co-located Both** in PowerStore Manager.
- Final state: 57/57 metro sessions OK with witness engaged; metro test volume had 8 paths (4 per array).
