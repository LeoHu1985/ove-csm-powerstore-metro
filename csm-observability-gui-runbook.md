# CSM Observability for PowerStore - GUI Runbook

Deploy the CSM Observability module, a dedicated Prometheus and Grafana, and Dell's PowerStore dashboards using
the **OpenShift web console** (including its built-in Helm support) and the **Grafana UI**.

Environment (lab values, adjust for yours):

| Item | Value |
|---|---|
| OpenShift | 4.20 console `https://console-openshift-console.apps.s-ps-ocp.hol.local` (newer consoles: *Operators* menu = *Ecosystem*) |
| CSM | operator 1.14.0, CSM 1.18.0 (driver v2.18.0), namespace `powerstore`, CR `powerstore` |
| Monitoring namespace | `csm-monitoring` (Prometheus + Grafana) |
| Internet | via cluster proxy (Helm charts, container images, dashboards from GitHub) |

Status: the result was built on this lab on 2026-12-16 with the CLI equivalents of each step (see appendix);
the console click paths themselves were not walked through.

Architecture:

```
PowerStore arrays --REST--> karavi-metrics-powerstore --OTLP--> otel-collector :8443 (TLS, /metrics)
                                                                      ^ scrape (https, insecure)
                                         Grafana --datasource--> Prometheus (csm-monitoring)
```

The module itself contains **no Prometheus and no Grafana** - it only collects and exposes metrics. Dell ships the
Grafana dashboards as JSON files (`github.com/dell/karavi-observability`, folder `grafana/dashboards`).

---

## 1. Prerequisites

| Check | Where | Expected |
|---|---|---|
| CSM 1.16+ running | *Operators > Installed Operators* (project `openshift-operators`) > Dell CSM > **Container Storage Module** tab | `powerstore` **Succeeded** |
| cert-manager | *Operators > Installed Operators* (all projects): is *cert-manager Operator for Red Hat OpenShift* installed? | if **not** installed: use the module's bundled cert-manager (step 2). If installed: leave the module's `cert-manager` component disabled |
| A StorageClass for Prometheus data | *Storage > StorageClasses* | e.g. `powerstore-sc-immediate` |
| Cluster can reach the internet (or a mirror) | - | Helm repos `prometheus-community.github.io`, `grafana.github.io`; images from quay.io / docker.io |

## 2. Enable the Observability module

1. *Operators > Installed Operators* > **Dell Container Storage Modules** > **Container Storage Module** tab >
   `powerstore` > **YAML**.
2. **Ctrl+F** `name: observability` (under `spec.modules`) and set it to:

   ```yaml
     - name: observability
       enabled: true
       components:
         - name: otel-collector
           enabled: true
           certificate: ""
           privateKey: ""
         - name: cert-manager
           enabled: true            # false if Red Hat cert-manager is already installed
         - name: metrics-powerstore
           enabled: true
           envs:
             - {name: POWERSTORE_MAX_CONCURRENT_QUERIES, value: "10"}
             - {name: POWERSTORE_VOLUME_METRICS_ENABLED, value: "true"}
             - {name: POWERSTORE_VOLUME_IO_POLL_FREQUENCY, value: "20"}
             - {name: POWERSTORE_SPACE_POLL_FREQUENCY, value: "300"}
             - {name: POWERSTORE_ARRAY_POLL_FREQUENCY, value: "300"}
             - {name: POWERSTORE_FILE_SYSTEM_POLL_FREQUENCY, value: "20"}
             - {name: POWERSTORE_TOPOLOGY_METRICS_ENABLED, value: "true"}
             - {name: POWERSTORE_TOPOLOGY_POLL_FREQUENCY, value: "30"}
             - {name: POWERSTORE_LOG_LEVEL, value: "info"}
             - {name: POWERSTORE_LOG_FORMAT, value: "json"}
             - {name: ZIPKIN_URI, value: ""}
             - {name: ZIPKIN_SERVICE_NAME, value: "metrics-powerstore"}
             - {name: ZIPKIN_PROBABILITY, value: "0.0"}
             - {name: COLLECTOR_ADDRESS, value: "otel-collector:55680"}
       metrics:
         enabled: false             # no OpenShift-monitoring ServiceMonitor / PrometheusRule
         port: 8443
         prometheusRule: {enabled: false}
         serviceMonitor: {enabled: false, insecureSkipVerify: false, interval: 30s, scrapeTimeout: ""}
         tlsCertSecret: ""
   ```

   No `image:` / `configVersion:` lines (CSM 1.16+ uses `spec.version`).
3. **Save** (conflict: **Reload**, re-apply, Save).
4. Verify after 1-2 minutes, *Workloads > Pods*, project **`powerstore`** (operator 1.14 deploys observability into
   the driver namespace, not `karavi`):
   - `karavi-metrics-powerstore-...` 1/1 Running
   - `otel-collector-...` 2/2 Running
   - `cert-manager-...`, `cert-manager-cainjector-...`, `cert-manager-webhook-...` 1/1 Running
   - CSM instance back to **Succeeded**; driver pods unchanged.
5. Optional check: *Workloads > Pods* > `karavi-metrics-powerstore-...` > **Logs** - no `"level":"error"` lines.
   Warnings `unable to parse volume handle` for metro volumes are expected (see Notes).

`metrics.serviceMonitor` would let OpenShift's own user-workload monitoring scrape the module; this runbook uses a
dedicated Prometheus for the CSM Grafana instead, so it stays disabled.

## 3. Create the monitoring project

*Home > Projects > Create Project*: name **`csm-monitoring`** > **Create**.

## 4. Add the Helm chart repositories (console)

Switch to the **Developer** perspective (or *Helm* in the left menu on 4.20) > **Helm** > **Repositories** tab >
**Create > Repository** (*ProjectHelmChartRepository*, project `csm-monitoring`). Create two:

| Name | URL |
|---|---|
| `prometheus-community` | `https://prometheus-community.github.io/helm-charts` |
| `grafana` | `https://grafana.github.io/helm-charts` |

They appear in *+Add > Helm Chart* (filter by repository).

## 5. Install Prometheus (console Helm)

1. *+Add > Helm Chart* > search **prometheus** (repository `prometheus-community`, chart `prometheus`) >
   **Create** > chart version **31.2.0** (or a release at least a week old).
2. Release name **`prometheus`** > switch to **YAML view**, replace the content with:

   ```yaml
   alertmanager: {enabled: false}
   prometheus-pushgateway: {enabled: false}
   prometheus-node-exporter: {enabled: false}
   kube-state-metrics: {enabled: false}
   configmapReload:
     prometheus:
       containerSecurityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
   server:
     securityContext: null          # let OpenShift assign UID/fsGroup (restricted-v2 SCC)
     containerSecurityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
     persistentVolume:
       enabled: true
       size: 10Gi
       storageClass: powerstore-sc-immediate
     retention: 15d
     global:
       scrape_interval: 20s
       evaluation_interval: 1m
   serverFiles:
     prometheus.yml:
       scrape_configs:
         - job_name: csm-otel-collector      # do NOT add a job named "prometheus" - the chart adds it
           scheme: https
           scrape_interval: 20s
           tls_config:
             insecure_skip_verify: true
           static_configs:
             - targets: ['otel-collector.powerstore.svc:8443']
   ```

3. **Create**. *Helm > Releases* > `prometheus` > **Resources**: `prometheus-server` Deployment **2/2** Running,
   PVC `prometheus-server` **Bound**.
4. Check scraping (optional): *Networking > Routes > Create Route*: name `prometheus`, service
   `prometheus-server`, target port 80, **Secure route**, TLS termination **Edge** > Create. Open the route >
   *Status > Target health*: `csm-otel-collector` **UP**. Query `powerstore_volume_read_iops_per_second` returns
   series. Delete the route afterwards if Prometheus should not be exposed.

## 6. Grafana admin secret

*Workloads > Secrets* (project `csm-monitoring`) > **Create > Key/value secret**: name **`grafana-admin`**,
keys `admin-user` = `admin`, `admin-password` = a strong password > **Create**.

## 7. Install Grafana (console Helm)

1. *+Add > Helm Chart* > **grafana** (repository `grafana`) > **Create** > a chart version whose app version is
   **11.x** (lab: chart **8.15.0** = Grafana 11.6.1; Dell documents Grafana 11.x).
2. Release name **`grafana`** > **YAML view**:

   ```yaml
   admin:
     existingSecret: grafana-admin
     userKey: admin-user
     passwordKey: admin-password
   securityContext: null            # OpenShift restricted-v2
   containerSecurityContext:
     allowPrivilegeEscalation: false
     capabilities: {drop: [ALL]}
     seccompProfile: {type: RuntimeDefault}
   initChownData: {enabled: false}
   persistence: {enabled: false}      # dashboards come from ConfigMaps / re-import; enable a PVC to keep UI changes
   testFramework: {enabled: false}
   datasources:
     datasources.yaml:
       apiVersion: 1
       datasources:
         - name: Prometheus
           uid: prometheus
           type: prometheus
           access: proxy
           url: http://prometheus-server.csm-monitoring.svc:80
           isDefault: true
           editable: true
   sidecar:
     securityContext:
       allowPrivilegeEscalation: false
       capabilities: {drop: [ALL]}
       seccompProfile: {type: RuntimeDefault}
     dashboards:
       enabled: true
       label: grafana_dashboard
       labelValue: "1"
   ```

3. **Create**; *Helm > Releases* > `grafana` > Resources: Deployment **2/2** Running.
4. *Networking > Routes > Create Route*: name `grafana`, service `grafana`, target port `80 -> 3000`,
   **Secure route**, TLS termination **Edge**, insecure traffic **Redirect** > **Create**.
   Lab URL: `https://grafana-csm-monitoring.apps.s-ps-ocp.hol.local`.

## 8. Import the Dell dashboards (Grafana UI)

1. Download from `https://github.com/dell/karavi-observability/tree/main/grafana/dashboards`:
   - `powerstore/volume_io_metrics.json` - PowerStore Volume IO Metrics
   - `powerstore/storage_consumption.json` - PowerStore Storage Class Capacity
   - `topology/topology.json` - CSM Topology Dashboard
   - optional: `powerstore/filesystem_io_metrics.json` (NFS only), `kubevirt/`, `k8smetrics/`
2. Open the Grafana route, log in as `admin` with the password from step 6.
3. Check the data source: *Connections > Data sources > Prometheus* > **Save & test** > *Successfully queried the
   Prometheus API*.
4. *Dashboards > New > Import* > **Upload dashboard JSON file** > select a file > for the Prometheus input select
   **Prometheus** > **Import**. Repeat for each file.

Alternative (survives Grafana pod restarts without a PVC): *Workloads > ConfigMaps > Create ConfigMap* in
`csm-monitoring`, one per dashboard, key `<name>.json` = file content, label `grafana_dashboard=1`. Replace
`${DS_PROMETHEUS}` in the JSON with `prometheus` first. The Grafana sidecar loads them automatically.

## 9. Verify

| Check | Expected |
|---|---|
| *PowerStore Volume IO Metrics* | panels list the PowerStore PVs; IOPS/bandwidth/latency move while a workload runs (e.g. a fio VM) |
| *PowerStore Storage Class Capacity* | used / provisioned per StorageClass and array |
| *CSM Topology Dashboard* | PV -> PVC -> namespace -> StorageClass -> array volume mapping |
| Lab result | 16 CSM metric types, 28 volumes in topology, data source health OK |

---

## Notes

- **Metro volumes**: metrics-powerstore cannot parse metro volume handles (`<id>/<array>/scsi:<id>/<array>`) and
  logs warnings; metro volumes may be missing from per-volume I/O panels. Non-metro and async-replicated volumes
  are reported (replicated volumes also show mirror bandwidth / data remaining).
- **Extra Prometheus targets**: the Prometheus chart adds generic Kubernetes jobs (nodes, cAdvisor, API servers,
  service endpoints); several show *down* due to OpenShift's internal certificates. Harmless for the CSM
  dashboards.
- **OpenShift security**: both charts set fixed UIDs/fsGroups by default, which `restricted-v2` rejects
  (*fsGroup ... is not an allowed group*). `securityContext: null` is required - `{}` is not enough because Helm
  merges maps.
- **Disconnected clusters**: mirror the chart images and the dashboard JSON, use an internal Helm repository
  (*Helm > Repositories*) and set image registries in the values.
- **Removal**: *Helm > Releases* > uninstall `grafana`, `prometheus`; delete project `csm-monitoring` (also deletes
  the Prometheus PVC); in the CSM instance set `observability.enabled: false`.

## Appendix - CLI equivalents (as executed on the lab)

```bash
# module: patch spec.modules[observability] in CSM CR (see step 2), then:
oc get pods -n powerstore | grep -E 'karavi|otel|cert-manager'
oc create ns csm-monitoring
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo add grafana https://grafana.github.io/helm-charts
helm upgrade --install prometheus prometheus-community/prometheus --version 31.2.0 -n csm-monitoring -f prometheus-values.yaml --wait
oc create secret generic grafana-admin -n csm-monitoring --from-literal=admin-user=admin --from-literal=admin-password='<password>'
helm upgrade --install grafana grafana/grafana --version 8.15.0 -n csm-monitoring -f grafana-values.yaml --wait
oc create route edge grafana -n csm-monitoring --service=grafana --insecure-policy=Redirect
oc get secret grafana-admin -n csm-monitoring -o jsonpath='{.data.admin-password}' | base64 -d
```

Files on the jump host: `~/csm-observability/grafana/` (values files, dashboard JSON).
