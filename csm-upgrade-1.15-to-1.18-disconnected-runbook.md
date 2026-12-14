# CSM PowerStore: Upgrade CSM 1.15 -> 1.18 (Operator 1.10 -> 1.14) - Disconnected / Local Registry Runbook

Premise: the OpenShift cluster has **no Internet access**. All images come from a **local (mirror) registry**.
A separate **connected workstation** (Linux, Internet access, `oc` + `oc-mirror` v2, podman) prepares the
content, which is transferred to the disconnected side (disk or a host that can reach both networks).

This runbook covers what is **different** when disconnected. The upgrade order, CR edits, checks and
rollback are the same as in:
- `csm-upgrade-1.15-to-1.18-gui-runbook.md` (console) or
- `csm-upgrade-1.15-to-1.18-nonmetro-runbook.md` / `csm-upgrade-1.15-to-1.18-runbook.md` (CLI).

Status: image lists below are taken from Dell's `csm-operator` source (tags v1.11.3, v1.13.3, v1.14.0) and match
what ran on this lab cluster. The disconnected mechanics (oc-mirror, ITMS) have **not** been executed on this
lab cluster, which has Internet access via a proxy. Every step has a verification gate.

| | Start | End |
|---|---|---|
| Operator | 1.10.x | 1.14.0 |
| CSM / driver | 1.15 / csi-powerstore v2.15.x | 1.18.0 / csi-powerstore v2.18.0 |

Order (unchanged):

```
Operator 1.11.3 -> CSM 1.16.3 -> Operator 1.12.2 -> 1.13.3 -> CSM 1.18.0 -> Operator 1.14.0
```

---

## What changes when disconnected

| Area | Connected cluster | Disconnected cluster |
|---|---|---|
| Operator versions | OLM pulls bundles from `certified-operators` (registry.redhat.io) | Mirror the `dell-csm-operator-certified` package (1.10.2 ... 1.14.0) with oc-mirror; subscription points at the **mirrored CatalogSource** |
| Operator / CSM 1.15 images | pulled by digest from registry.connect.redhat.com | mirrored by oc-mirror (bundle related images) and redirected by an **ImageDigestMirrorSet** (IDMS) |
| CSM 1.16+ driver images | pulled by **tag** from `quay.io/dell/container-storage-modules` and `registry.k8s.io/sig-storage` | mirror these tags as additional images, redirect with an **ImageTagMirrorSet** (ITMS), or set `customRegistry` / an image ConfigMap in the CR |
| Test images (mount test) | `registry.access.redhat.com/ubi9/ubi-minimal` | mirror it too, or use any image already in the local registry |
| virtctl | cluster download | cluster download (works offline: *?* menu > Command line tools) |

---

## Part A - Connected workstation: build the mirror content

### A1. Image list

CSM 1.16 and later set no images in the CR; the operator uses these defaults (from `csm-operator`
`operatorconfig/driverconfig/powerstore/<driver>/` and `moduleconfig/podmon`):

| Needed for | Image (tag) |
|---|---|
| CSM 1.16.3 (driver v2.16.0) | `quay.io/dell/container-storage-modules/csi-powerstore:v2.16.0` |
| | `registry.k8s.io/sig-storage/csi-attacher:v4.10.0` |
| | `registry.k8s.io/sig-storage/csi-provisioner:v6.1.0` |
| | `registry.k8s.io/sig-storage/csi-resizer:v2.0.0` |
| | `registry.k8s.io/sig-storage/csi-snapshotter:v8.4.0` |
| | `registry.k8s.io/sig-storage/csi-external-health-monitor-controller:v0.16.0` |
| | `registry.k8s.io/sig-storage/csi-node-driver-registrar:v2.15.0` |
| | `quay.io/dell/container-storage-modules/podmon:v1.15.0` (resiliency) |
| CSM 1.16.3 under operator 1.13.x (adds a 7th controller container) | `quay.io/dell/container-storage-modules/csi-metadata-retriever:v1.13.0` |
| CSM 1.18.0 (driver v2.18.0) | `quay.io/dell/container-storage-modules/csi-powerstore:v2.18.0` |
| | `quay.io/dell/container-storage-modules/csi-metadata-retriever:v1.15.0` |
| | `registry.k8s.io/sig-storage/csi-attacher:v4.13.0` |
| | `registry.k8s.io/sig-storage/csi-provisioner:v6.3.0` |
| | `registry.k8s.io/sig-storage/csi-resizer:v2.2.1` |
| | `registry.k8s.io/sig-storage/csi-snapshotter:v8.6.0` |
| | `registry.k8s.io/sig-storage/csi-external-health-monitor-controller:v0.18.0` |
| | `registry.k8s.io/sig-storage/csi-node-driver-registrar:v2.18.0` |
| | `quay.io/dell/container-storage-modules/podmon:v1.17.0` (resiliency) |
| Mount test | `registry.access.redhat.com/ubi9/ubi-minimal:latest` |

Operator 1.12.x re-reconciles CSM 1.16.3 in passing; its config layout differs and was not inspected. To get an
authoritative list for any operator version, run Dell's bundle script in **list/collect** mode at that tag
(`git clone -b v1.12.2 https://github.com/dell/csm-operator && bash scripts/csm-offline-bundle.sh -c`) and add
any image not in the table. Missing images show up as `ImagePullBackOff` (gate in Part C).

If other modules are enabled (authorization, replication, observability), add their images the same way.

### A2. ImageSetConfiguration

```yaml
# imageset-csm.yaml
apiVersion: mirror.openshift.io/v2alpha1
kind: ImageSetConfiguration
mirror:
  operators:
    - catalog: registry.redhat.io/redhat/certified-operator-index:v4.20
      packages:
        - name: dell-csm-operator-certified
          channels:
            - name: stable
              minVersion: 1.10.2      # keep 1.10.2 for rollback
              maxVersion: 1.14.0
  additionalImages:
    - name: quay.io/dell/container-storage-modules/csi-powerstore:v2.16.0
    - name: quay.io/dell/container-storage-modules/csi-powerstore:v2.18.0
    - name: quay.io/dell/container-storage-modules/csi-metadata-retriever:v1.13.0
    - name: quay.io/dell/container-storage-modules/csi-metadata-retriever:v1.15.0
    - name: quay.io/dell/container-storage-modules/podmon:v1.15.0
    - name: quay.io/dell/container-storage-modules/podmon:v1.17.0
    - name: registry.k8s.io/sig-storage/csi-attacher:v4.10.0
    - name: registry.k8s.io/sig-storage/csi-attacher:v4.13.0
    - name: registry.k8s.io/sig-storage/csi-provisioner:v6.1.0
    - name: registry.k8s.io/sig-storage/csi-provisioner:v6.3.0
    - name: registry.k8s.io/sig-storage/csi-resizer:v2.0.0
    - name: registry.k8s.io/sig-storage/csi-resizer:v2.2.1
    - name: registry.k8s.io/sig-storage/csi-snapshotter:v8.4.0
    - name: registry.k8s.io/sig-storage/csi-snapshotter:v8.6.0
    - name: registry.k8s.io/sig-storage/csi-external-health-monitor-controller:v0.16.0
    - name: registry.k8s.io/sig-storage/csi-external-health-monitor-controller:v0.18.0
    - name: registry.k8s.io/sig-storage/csi-node-driver-registrar:v2.15.0
    - name: registry.k8s.io/sig-storage/csi-node-driver-registrar:v2.18.0
    - name: registry.access.redhat.com/ubi9/ubi-minimal:latest
```

The operator bundles' related images (operator image, kube-rbac-proxy, and the CSM 1.15 driver/sidecar images
pinned by digest in the 1.10.2 CSV) are included automatically by oc-mirror.

### A3. Mirror to disk

```bash
# credentials for registry.redhat.io / registry.connect.redhat.com in ${XDG_RUNTIME_DIR}/containers/auth.json
podman login registry.redhat.io
oc-mirror -c imageset-csm.yaml file:///data/csm-mirror --v2
ls /data/csm-mirror        # mirror_000001.tar (+ working-dir)
```

Transfer `/data/csm-mirror` (tar files and `imageset-csm.yaml`) to the disconnected side.
If one host can reach both the Internet and the local registry, skip the disk step and mirror directly:
`oc-mirror -c imageset-csm.yaml --workspace file:///data/csm-mirror docker://mirror.example.local:8443 --v2`.

---

## Part B - Disconnected side: load the registry and configure the cluster

Variables used below:

```bash
export MIRROR=mirror.example.local:8443      # local registry FQDN:port
export WORK=/data/csm-mirror                 # transferred directory
```

### B1. Disk to mirror

```bash
podman login $MIRROR
oc-mirror -c imageset-csm.yaml --from file://$WORK docker://$MIRROR --v2
ls $WORK/working-dir/cluster-resources/     # idms-oc-mirror.yaml, itms-oc-mirror.yaml, cs-*.yaml
```

Check a few images are present (tag images keep their path under the mirror):

```bash
skopeo inspect --tls-verify=true docker://$MIRROR/dell/container-storage-modules/csi-powerstore:v2.18.0 | head -5
skopeo inspect docker://$MIRROR/sig-storage/csi-provisioner:v6.3.0 | head -5
```

### B2. Cluster resources (IDMS, ITMS, CatalogSource)

The local registry's CA must already be trusted by the cluster (`image.config.openshift.io/cluster`
`additionalTrustedCA`) and its pull secret must be in the global pull secret - both are standard for a
disconnected cluster.

```bash
oc apply -f $WORK/working-dir/cluster-resources/idms-oc-mirror.yaml
oc apply -f $WORK/working-dir/cluster-resources/itms-oc-mirror.yaml
oc apply -f $WORK/working-dir/cluster-resources/cs-certified-operator-index-v4-20.yaml
oc get mcp                                   # wait UPDATED=True (registries.conf change, normally no reboot)
oc get catalogsource -n openshift-marketplace
oc get pods -n openshift-marketplace | grep certified-operator-index     # Running
```

If default OperatorHub sources are not already disabled: `oc patch operatorhub cluster --type merge -p
'{"spec":{"disableAllDefaultSources":true}}'`.

Check that the ITMS covers both tag sources (names may differ; content must map them to `$MIRROR`):

```bash
oc get imagetagmirrorset -o yaml | grep -E 'source:|mirrors:|- '"$MIRROR"
# expect sources quay.io/dell/container-storage-modules and registry.k8s.io/sig-storage
```

### B3. Gate - nodes can pull every image through the mirror

```bash
for img in quay.io/dell/container-storage-modules/csi-powerstore:v2.16.0 \
           quay.io/dell/container-storage-modules/csi-powerstore:v2.18.0 \
           quay.io/dell/container-storage-modules/podmon:v1.17.0 \
           registry.k8s.io/sig-storage/csi-provisioner:v6.3.0 \
           registry.k8s.io/sig-storage/csi-node-driver-registrar:v2.18.0; do
  oc debug node/<node> -q -- chroot /host crictl pull $img >/dev/null 2>&1 && echo "OK   $img" || echo "FAIL $img"
done
```

All must show `OK` (pull uses the original name; CRI-O redirects to `$MIRROR`). Repeat for one image on each
node if registries differ per node.

### B4. Point the subscription at the mirrored catalog

```bash
oc get packagemanifest -n openshift-marketplace -l catalog=cs-certified-operator-index-v4-20 | grep dell
oc get packagemanifest dell-csm-operator-certified -n openshift-marketplace \
  -o jsonpath='{range .status.channels[*]}{.name}: {range .entries[*]}{.name} {end}{"\n"}{end}'
# must list v1.10.2 ... v1.14.0

oc patch sub dell-csm-operator-certified -n openshift-operators --type merge \
  -p '{"spec":{"source":"cs-certified-operator-index-v4-20","sourceNamespace":"openshift-marketplace","installPlanApproval":"Manual"}}'
oc get sub dell-csm-operator-certified -n openshift-operators \
  -o custom-columns=SOURCE:.spec.source,INSTALLED:.status.installedCSV,APPROVAL:.spec.installPlanApproval
```

GUI: Dell CSM page > **Subscription** tab > **Actions > Edit Subscription** > `spec.source` /
`sourceNamespace`; set **Update approval = Manual**.

---

## Part C - Upgrade

Follow the normal runbook steps; the disconnected additions are marked **[offline]**.

1. **Operator 1.10 -> 1.11.3**: approve the InstallPlan (resync annotation if no plan appears).
   **[offline]** if the InstallPlan stays pending with bundle unpack errors, a bundle image is missing from the
   mirror - check `oc get jobs,pods -n openshift-marketplace` and the IDMS.
2. **CSM 1.15 -> 1.16.3**: same CR edit (add `version: v1.16.3`; delete 15 `image:`, 5 `configVersion:` lines and
   any `*_IMAGE` env).
   **[offline]** choose one image method:
   - **ITMS (recommended on OpenShift)**: no extra CR fields; nodes redirect the default tags to `$MIRROR`.
   - **customRegistry** (Dell method, if ITMS is not wanted): add to `spec:`
     ```yaml
     customRegistry: mirror.example.local:8443   # FQDN[:port] only, no path
     retainImageRegistryPath: true              # keeps dell/container-storage-modules/... and sig-storage/...
     ```
     Requires the mirror to hold the images under their original paths (oc-mirror does this) and **no path
     prefix** in the mirror target.
   - **Image ConfigMap** (Dell method, highest priority): needed only if mirror paths differ from the original
     ones; see Dell's *ConfigMap and CustomRegistry configuration* page. Do not combine with `customRegistry`.
3. **Gate after every CSM change and every operator hop [offline]:**
   ```bash
   oc get pods -n powerstore
   oc get events -n powerstore --field-selector reason=Failed | grep -iE 'pull|image' | tail
   ```
   Any `ImagePullBackOff` / `ErrImagePull`: note the exact image, mirror it (add to `additionalImages`,
   repeat A3/B1), the pod retries automatically.
4. **Operator 1.11.3 -> 1.12.2 -> 1.13.3**: approve each InstallPlan. Operator 1.13.x adds
   `csi-metadata-retriever:v1.13.0` to CSM 1.16.3 (7th controller container) - it must be in the mirror.
5. **CSM 1.16.3 -> 1.18.0**: patch `spec.version: v1.18.0`. Images switch to the 1.18 set in A1.
6. **Operator 1.13.3 -> 1.14.0**: approve the InstallPlan. Keep approval **Manual** in a disconnected cluster -
   newer versions only exist once you mirror them.
7. Verification and mount test as in the normal runbook; the test pod image must come from the mirror (the
   ubi9-minimal tag in A2 is redirected by the ITMS, or reference `$MIRROR/ubi9/ubi-minimal:latest` directly).

---

## Part D - Convert local to uniform metro (Co-located Both)

Do this **after** Part C. CSM 1.15 (driver v2.15.x) cannot mount metro volumes; driver v2.16+ (CSM 1.16+) is
required. Starting point: driver secret lists only the local array (.40), hosts are `Local_Only`, no metro
StorageClass. Lab values: .40 = `PSdc9f71d6d57f` (preferred), .45 = `PSaed80fa320a2`, remote system name of .45
as seen on .40 = `JW4SK63-6T2CTZ3`, node zone label `zone-ab`.

**[offline]** Metro needs **no additional container images**: metro volumes are created by the CSI driver itself
(no replication module, no extra sidecars). Only the optional witness (D7) needs files from outside.

### D0. Prerequisites

| Check | How |
|---|---|
| CSM 1.16+ running | `oc get csm powerstore -n powerstore -o jsonpath='{.spec.version}'` (v1.16.x or later) |
| Arrays paired for metro | PowerStore Manager on .40: *Protection > Remote Systems* lists .45 with *Block Metro Active Active*; API: `curl -sk -u admin:<pw> 'https://192.168.30.40/api/rest/remote_system?select=name,capabilities'` |
| Every node zoned (FC) to **both** arrays | `oc debug node/<node> -- chroot /host sh -c 'for r in /sys/class/fc_remote_ports/rport-*; do cat $r/port_name; done \| sort -u'` lists target WWPNs of both arrays |
| Multipath enabled | `oc debug node/<node> -- chroot /host systemctl is-active multipathd` = `active` (else apply `99-master-multipath.yaml`, rolling reboot) |
| Backup | `oc get secret powerstore-config -n powerstore -o jsonpath='{.data.config}' \| base64 -d > secret-local.yaml` |

### D1. Label the nodes

```bash
for n in $(oc get nodes -o name); do oc label $n topology.kubernetes.io/zone=zone-ab --overwrite; done
oc get nodes -L topology.kubernetes.io/zone
```

GUI: *Compute > Nodes > node > Actions > Edit labels*.

### D2. Driver secret: both arrays + hostConnectivity

```bash
cat > secret-metro.yaml <<'EOF'
arrays:
  - endpoint: "https://192.168.30.40/api/rest"
    globalID: "PSdc9f71d6d57f"
    username: "admin"
    password: "<password>"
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
    password: "<password>"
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
EOF
oc create secret generic powerstore-config -n powerstore --from-file=config=secret-metro.yaml \
  --dry-run=client -o yaml | oc replace -f -
```

GUI: *Workloads > Secrets > powerstore-config > Actions > Edit Secret* > `config` value.

### D3. Restart node pods and check topology

Restart the `powerstore-node` pods one at a time (GUI: Procedure C of the GUI runbook):

```bash
for n in $(oc get pods -n powerstore -l app=powerstore-node -o name); do
  oc delete $n -n powerstore --wait=true
  oc rollout status ds/powerstore-node -n powerstore --timeout=180s
done
oc get csinode -o json | python3 -c 'import json,sys; [print(n["metadata"]["name"], [d.get("topologyKeys") for d in n["spec"]["drivers"] or [] if "powerstore" in d["name"]]) for n in json.load(sys.stdin)["items"]]'
```

Every node must list `...192.168.30.40-fc`, `...192.168.30.45-fc` and `topology.kubernetes.io/zone`.
The driver registers each node on .45 now (new hosts, created **Co-located Both**). A just-created host often
has no FC sessions at that instant, so that array is missing from the node's keys: once the host shows active
sessions (PowerStore Manager > host > Initiators), delete that node's pod once more.

### D4. Existing hosts on the local array -> Co-located Both

The driver does not change hosts that already existed (.40 hosts stay `Local_Only`). Change each `csi-node-*`
host on .40, one node at a time, starting with the node with the fewest attached volumes:

```bash
curl -sk -u admin:'<pw>' 'https://192.168.30.40/api/rest/host?select=id,name,host_connectivity'
curl -sk -u admin:'<pw>' -X PATCH -H 'Content-Type: application/json' -w 'HTTP %{http_code}\n' \
  -d '{"host_connectivity":"Metro_Optimize_Both"}' https://192.168.30.40/api/rest/host/<host-id>   # 204
oc debug node/<node> -- chroot /host sh -c 'multipath -ll | grep -cE "failed|faulty"'                 # 0
```

GUI: PowerStore Manager > *Compute > Hosts & Host Groups* > host > **Modify** > *Metro Connectivity -
Co-located Both*. Leave non-CSI hosts (e.g. the jump host) unchanged. Check both arrays: all `csi-node-*` hosts
`Metro_Optimize_Both`.

### D5. Metro StorageClass

```bash
cat <<'EOF' | oc apply -f -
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
EOF
oc get storageprofile powerstore-metro -o jsonpath='{.status.claimPropertySets[0]}{"\n"}'   # RWX Block first (VM live migration)
```

`arrayID` = preferred array's `globalID`; `remoteSystem` = name of the other array in the preferred array's
*Remote Systems* list.

### D6. Optional - VM defaults

New VMs/boot sources on metro by default: annotate the StorageClass
`storageclass.kubevirt.io/is-default-virt-class=true` (and/or `storageclass.kubernetes.io/is-default-class=true`,
removing it from the old default). **[offline]** OpenShift Virtualization boot sources come from the mirrored
`DataImportCron` images; if boot sources should live on metro, they must be re-imported, which needs those OS
images in the local registry.

### D7. Optional - Metro witness **[offline]**

The witness runs on a separate Linux host/VM (third failure domain recommended) and needs:

| Item | Offline source |
|---|---|
| `dell-witness-service-<ver>.noarch.rpm` | download from Dell support on the connected workstation, verify SHA-256, transfer |
| `java-17-openjdk`, `sqlite` (and dependencies) | local RHEL repository (Satellite / mirrored repo / mounted RHEL ISO `BaseOS`+`AppStream`) |
| Time sync with the arrays | local NTP server (same as the arrays: PowerStore Manager *Settings > NTP*) |
| TCP 443 from both arrays' management IPs | firewall rule on the witness host |

```bash
# on the witness host, with a local repo configured
sudo dnf -y install java-17-openjdk sqlite
sudo dnf -y --nogpgcheck install ./dell-witness-service-<ver>.noarch.rpm     # or import Dell's key first
sudo firewall-cmd --permanent --add-service=https && sudo firewall-cmd --reload
sudo /opt/dell-witness-service/scripts/generate_token.sh                     # token valid 10 min
```

Register on **both** arrays: PowerStore Manager > *Protection > Metro Witness > Add* (name, IP, token), or API
`POST /api/rest/witness` with `{"name","address","token"}`. Sessions show witness `Engaged`.

### D8. Verify metro

1. Mount test with a `powerstore-metro` PVC (test image from the local registry): PVC Bound, pod Running, data written.
2. PowerStore Manager > *Protection > Replication*: the test volume's metro session `OK` (briefly
   *Switching to Metro Sync* after creation); witness engaged if D7 was done.
3. On the node: `multipath -ll` for the metro device shows a `prio=50 status=active` group with paths to **both**
   arrays and no failed paths (lab: 8 paths, 4 per array).
4. VM test: VM on `powerstore-metro` starts, live-migrates, snapshot create/delete works.

### Reverting metro to local (summary)

Delete metro VMs/PVCs (snapshots first) -> delete StorageClass `powerstore-metro` -> secret back to the local array
only, no `hostConnectivity` -> set .40 `csi-node-*` hosts to `Local_Only` -> delete the `csi-node-*` hosts on .45
(only when 0 volumes mapped) -> restart node pods -> keep node labels (existing PVs reference
`topology.kubernetes.io/zone` and `...45-fc`). Done on this lab on 2026-12-13.

## Rollback (disconnected)

As in the normal runbooks (clean reinstall with `startingCSV: dell-csm-operator-certified.v1.10.2`), with the
subscription `source` set to the mirrored catalog. The 1.10.2 bundle and the CSM 1.15 images it pins by digest
are in the mirror because `minVersion: 1.10.2` was used in A2.

## Later updates

A disconnected cluster only sees what was mirrored. To move to a newer CSM/operator later: add the new operator
version range and the new CSM default images to `imageset-csm.yaml`, re-run A3/B1 (oc-mirror v2 only transfers
the delta), re-apply the generated cluster resources, then follow the upgrade order for that release.

## Troubleshooting

| Symptom | Cause / action |
|---|---|
| No InstallPlan appears | resync annotation on the subscription; check `spec.source` is the mirrored CatalogSource and the catalog pod is Running |
| InstallPlan `Failed` / bundle unpack job error | bundle image not mirrored or IDMS not applied - check `oc get idms`, mirror logs |
| Driver pods `ImagePullBackOff` on a `quay.io/dell/...` or `registry.k8s.io/...` tag | tag not mirrored or ITMS missing that source - B2/B3 |
| `customRegistry` set but pulls fail | mirror uses a path prefix, or `retainImageRegistryPath` wrong - use ITMS or an image ConfigMap |
| `env NGINX_PROXY_IMAGE is forbidden when spec.version is set` | remove `*_IMAGE` envs from the CR (same as connected) |
| Mount test pod `ErrImagePull` | test image not mirrored - use an image from the local registry |
