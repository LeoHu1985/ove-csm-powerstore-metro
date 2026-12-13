# CSM PowerStore: Enable Resiliency Module (podmon) – Manual Runbook (CLI and GUI)

Environment: OCP 4.20 compact cluster (hebe3221/22/23), CSM operator 1.13.3, CSM `powerstore` v1.18.0
(csi-powerstore v2.18), namespace `powerstore`, metro uniform (Co-located Both) to PowerStore .40 / .45.
CLI commands run from the jump server (sruser@192.168.30.24). Credentials: see `Login Info.txt`.

Current state: CSM CR has no `modules` section (Resiliency off). Controller pods 6/6, node pods 2/2.

Each step has a **CLI** and a **GUI** (OpenShift web console) variant; use either. Console navigation used
below (on newer consoles the **Operators** menu is named **Ecosystem**):

- **Dell CSM page** = *Operators > Installed Operators*, project **openshift-operators**, click
  **Dell Container Storage Modules**.
- **CSM instance** = Dell CSM page > **Container Storage Module** tab > **powerstore**.

---

## 1. Pre-checks and backup

**CLI:**

```bash
oc get csm -n powerstore                 # STATE Succeeded
oc get pods -n powerstore                # all Running
mkdir -p ~/metro-backup
oc get csm powerstore -n powerstore -o yaml > ~/metro-backup/csm-before-resiliency.yaml
```

**GUI:**

1. **CSM instance**: status **Succeeded**.
2. *Workloads > Pods*, project `powerstore`: all **Running**; `powerstore-controller-...` pods show
   **6/6** ready, `powerstore-node-...` pods **2/2**.
3. **CSM instance** > **YAML** tab > **Download**. Keep the file as `csm-before-resiliency.yaml`.

## 2. Add the resiliency module to the CSM CR

**CLI:**

```bash
oc edit csm powerstore -n powerstore
```

**GUI:** **CSM instance** > **YAML** tab (edit in the console YAML editor).

Add `modules:` under `spec:` (same level as `driver:`). Do NOT change `version: v1.18.0`.
Values below are from the operator's built-in v1.18 sample, with `enabled: true`.

```yaml
spec:
  driver:
    ...                                   # unchanged
  modules:
    - name: resiliency
      enabled: true
      components:
        - name: podmon-controller
          imagePullPolicy: IfNotPresent
          args:
            - "--labelvalue=csi-powerstore"
            - "--arrayConnectivityPollRate=60"
            - "--skipArrayConnectionValidation=false"
            - "--driverPodLabelValue=dell-storage"
            - "--ignoreVolumelessPods=false"
            - "--arrayConnectivityConnectionLossThreshold=3"
            - "--csisock=unix:/var/run/csi/csi.sock"
            - "--mode=controller"
            - "--driver-config-params=/powerstore-config-params/driver-config-params.yaml"
            - "--driverPath=csi-powerstore.dellemc.com"
        - name: podmon-node
          imagePullPolicy: IfNotPresent
          envs:
            - name: X_CSI_PODMON_API_PORT
              value: "8083"
          args:
            - "--labelvalue=csi-powerstore"
            - "--arrayConnectivityPollRate=60"
            - "--leaderelection=false"
            - "--driverPodLabelValue=dell-storage"
            - "--ignoreVolumelessPods=false"
            - "--csisock=unix:/var/lib/kubelet/plugins/csi-powerstore.dellemc.com/csi_sock"
            - "--mode=node"
            - "--driver-config-params=/powerstore-config-params/driver-config-params.yaml"
            - "--driverPath=csi-powerstore.dellemc.com"
```

GUI: click **Save**. If the editor reports an error, fix the indentation (`modules:` must line up with
`driver:`) and save again. Expect the message *powerstore has been updated to version ...*.

The operator rolls the controller and node pods. Existing attached volumes / running VMs are not expected
to be affected, but do this in a quiet window.

## 3. Verify the sidecars

**CLI:**

```bash
oc get csm -n powerstore                  # Succeeded
oc get pods -n powerstore                 # controller 7/7, node 3/3
oc get pod -n powerstore -l app=powerstore-node -o jsonpath='{.items[0].spec.containers[*].name}'   # includes podmon
oc logs -n powerstore deploy/powerstore-controller -c podmon | grep -i labelSelector
# expect: labelSelector: {map[podmon.dellemc.com/driver:csi-powerstore]}
```

**GUI:**

1. **CSM instance**: status may show **Pending** for up to a minute while pods restart, then **Succeeded**.
2. *Workloads > Pods*, project `powerstore`: all **Running**; controller pods **7/7**, node pods **3/3**.
3. Open a `powerstore-node-...` pod > **Details** tab > **Containers** section lists **podmon**
   (image `podmon:v1.17.0`).
4. Open each `powerstore-controller-...` pod > **Logs** tab > container **podmon** > search
   `labelSelector`. The leader controller shows
   `labelSelector: {map[podmon.dellemc.com/driver:csi-powerstore]}`.

## 4. Label workloads to protect

Resiliency only acts on pods labelled `podmon.dellemc.com/driver=csi-powerstore`.

**VMs** – label the VM template so it propagates to the `virt-launcher` pod:

CLI:

```bash
oc patch vm <vm> -n <ns> --type merge \
  -p '{"spec":{"template":{"metadata":{"labels":{"podmon.dellemc.com/driver":"csi-powerstore"}}}}}'
```

GUI: *Virtualization > VirtualMachines*, project `<ns>` > `<vm>` > **YAML** tab. Under
`spec.template.metadata.labels` add the line below, then **Save**. (Do not use **Overview > Labels** - that
edits the VM object's own labels, not the template.)

```yaml
spec:
  template:
    metadata:
      labels:
        podmon.dellemc.com/driver: csi-powerstore
```

The VM template label only reaches the VMI/virt-launcher pod on the next VM **restart**. Live migration does NOT
apply it (the target pod copies labels from the existing VMI). To protect a running VM without downtime, also
label the VMI (so future migrations keep it) and the current virt-launcher pod:

CLI:

```bash
oc label vmi <vm> -n <ns> podmon.dellemc.com/driver=csi-powerstore --overwrite
oc label pod -n <ns> -l vm.kubevirt.io/name=<vm> --field-selector=status.phase=Running \
  podmon.dellemc.com/driver=csi-powerstore --overwrite
```

GUI:

1. VMI: *Home > Search*, project `<ns>`, Resources = **VirtualMachineInstance** > `<vm>` >
   **Actions > Edit labels** > add `podmon.dellemc.com/driver=csi-powerstore` > **Save**.
2. Pod: *Workloads > Pods*, project `<ns>` > the **Running** `virt-launcher-<vm>-...` pod >
   **Actions > Edit labels** > add `podmon.dellemc.com/driver=csi-powerstore` > **Save**.
   (Or *Virtualization > VirtualMachines > `<vm>` > Overview* > **Pod** link to open it directly.)

Confirm podmon picked it up (node podmon log on the VM's node shows `podMonitorHandler ... <virt-launcher pod>`):

CLI:

```bash
oc logs -n powerstore <powerstore-node-pod-on-vm-node> -c podmon --since=5m | grep <vm>
```

GUI: note the VM's node (*Virtualization > VirtualMachines > `<vm>` > Overview* > **Node**). Then
*Workloads > Pods*, project `powerstore` > the `powerstore-node-...` pod whose **Node** column matches >
**Logs** tab > container **podmon** > search `<vm>` - a `podMonitorHandler` line names the virt-launcher pod.

**StatefulSets / other pods** – add the label in `spec.template.metadata.labels`.
GUI: *Workloads > StatefulSets* (or **Deployments**) > `<name>` > **YAML** tab > add the label under
`spec.template.metadata.labels` > **Save** (this rolls the pods).

Check protected pods:

CLI:

```bash
oc get pods -A -l podmon.dellemc.com/driver=csi-powerstore
```

GUI: *Home > Search*, project **All Projects**, Resources = **Pod**, **Label** filter =
`podmon.dellemc.com/driver=csi-powerstore`.

## 5. Test before relying on it

1. Label a test VM (step 4) and note its node: `oc get vmi -A -o wide`
   (GUI: *Virtualization > VirtualMachines > `<vm>` > Overview* > **Node**).
2. Take that node offline for at least 2-3 minutes (bare metal: power off via iDRAC web UI >
   **Power / Thermal** (or Dashboard) > **Power Off System**).
3. Confirm the VM restarts on a healthy node and podmon logs the action:
   `oc logs -n powerstore deploy/powerstore-controller -c podmon --since=10m`
   GUI: *Virtualization > VirtualMachines > `<vm>`* - status returns to **Running** with a different
   **Node**; **Events** tab shows the reschedule. Controller pod (*Workloads > Pods*, project `powerstore`) >
   **Logs** > container **podmon** shows the taint / pod cleanup for the failed node.
4. Power the node back on. Confirm the podmon taint is removed automatically:
   `oc describe node <node> | grep -i taint`
   GUI: *Compute > Nodes* > `<node>` > **Details** tab > **Taints**: no taint with `storage.dell.com` in
   its key; node status **Ready**.

## Considerations for this cluster

- **RWX volumes**: Dell notes Resiliency "has not yet been verified" with ReadWriteMany volumes or non-StatefulSet
  controllers. All VM disks here are RWX Block (required for live migration). OpenShift Virtualization is listed
  as supported for Resiliency, but test carefully.
- **Compact 3-node cluster**: a node failure also removes an etcd/control-plane member; 2 nodes must stay up
  for the cluster and recovery to work.
- **Array upgrades**: disable Resiliency (`enabled: false`) before PowerStore upgrades, or it may evict pods
  when paths flap. GUI: **CSM instance** > **YAML** tab > set `enabled: false` under the resiliency module >
  **Save**.
- **Taints**: never manually remove a podmon node taint. If it persists 5-10 min after the node is back,
  reboot that node instead.
- **Recovery delay**: `kubevirt-ipam-controller-manager` (openshift-cnv) is a single replica; if it was on the
  failed node, VM recovery waits for it to reschedule.
- **Metro**: with uniform host connectivity (Co-located Both), Resiliency also covers complete site failure
  for metro volumes, as long as the surviving array is reachable.

## Rollback

CLI:

- Set `enabled: false` on the resiliency module (`oc edit csm powerstore -n powerstore`), or
- `oc replace -f ~/metro-backup/csm-before-resiliency.yaml`
- Optionally remove labels: `oc label pods <pod> -n <ns> podmon.dellemc.com/driver-` and remove the label from
  the VM template.

GUI:

- **CSM instance** > **YAML** tab > set `enabled: false` on the resiliency module (or delete the whole
  `modules:` block to match the backup) > **Save**. Wait for status **Succeeded**; controller pods return to
  **6/6**, node pods **2/2**.
- Optionally remove labels: VM **YAML** tab - delete the label from `spec.template.metadata.labels`;
  VMI and virt-launcher pod - **Actions > Edit labels** > remove `podmon.dellemc.com/driver` > **Save**.
