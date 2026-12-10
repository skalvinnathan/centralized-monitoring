# Runbooks

One section per alert. Each section: what it means, first three checks, typical fix.
Anchors are the alert name in lowercase, as used by the `runbook` annotation.

## Watchdog

Always fires on purpose. It proves vmalert, Alertmanager and the hub are alive. It is sent to Healthchecks, not to people.

First checks:

1. Healthchecks check for the metric path shows a late ping.
2. Is vmalert running and evaluating? `curl hub:8880/api/v1/rules`.
3. Is Alertmanager up and is the `deadman` receiver healthy (`alertmanager_notifications_failed_total`)?

Typical fix: Restart the failing component. Check that `/etc/alertmanager/secrets/deadman_url` is present and correct.

## LogsWatchdog

Always fires on purpose from the Loki ruler. It proves the log alert path is alive.

First checks:

1. Is the Loki ruler enabled and are rule files loaded (`/loki/api/v1/rules`)?
2. Does the ruler have the Alertmanager URL set?
3. Is the `deadman-logs` receiver failing in Alertmanager?

Typical fix: Fix the ruler config or restart Loki. Check `/etc/alertmanager/secrets/deadman_logs_url`.

## SpokeSilent

A cluster or VM stopped sending any `up` sample for over 10 minutes. It stays active up to 14 days, then drops out.

First checks:

1. Is the cluster itself up? Check from the cloud console or `kubectl get nodes`.
2. Is Alloy running there (`kubectl -n monitoring get pods`) and what do its logs say (401/403 from vmauth, DNS, TLS)?
3. On the hub: does vmauth show requests for that username (`vmauth_user_requests_total{username=...}`)? Did a token or certificate expire?

Typical fix: Restart or fix the collector, renew the credential, or restore the network path. For a retired cluster, silence it, or delete its series: `curl -X POST 'hub:8428/api/v1/admin/tsdb/delete_series?match[]=cluster:spoke_last_seen:timestamp_seconds{cluster="NAME"}'`.

## HubIngestStopped

VictoriaMetrics is not accepting samples.

First checks:

1. Is the VictoriaMetrics container up and is its disk writable and not full?
2. `docker logs` or `kubectl logs` for VictoriaMetrics: read-only mode, `too many` errors.
3. Is vmauth up and reaching VictoriaMetrics?

Typical fix: Free disk or extend it, restart the container, fix the vmauth upstream.

## HubDiskFillingSoon

The VictoriaMetrics data disk will be full within 24 hours at the current rate.

First checks:

1. `df -h` on the hub; which path in the alert.
2. Ingest growth: a new spoke or a cardinality explosion (`/api/v1/status/tsdb`).
3. Retention setting `-retentionPeriod`.

Typical fix: Extend the disk, shorten retention, or drop the high-cardinality series. VictoriaMetrics goes read-only below its free-space limit, so act today.

## HubDiskFilling

The VictoriaMetrics data disk will be full within 7 days at the current rate.

First checks:

1. Same as HubDiskFillingSoon.
2. Check growth over the last 30 days in Grafana.
3. Is the trend from one new source?

Typical fix: Plan more disk or shorter retention this week.

## AlloyDown

An Alloy self-metrics target has not been scrapable for 10 minutes.

First checks:

1. Is the Alloy pod or service running on that cluster or host?
2. Alloy logs: config reload errors, OOM.
3. Did the pod get evicted or the node go NotReady?

Typical fix: Restart Alloy, raise its memory limit, fix the config error shown in its logs.

## LokiIngestStopped

Loki on the hub is receiving no log bytes.

First checks:

1. Loki pod up? Storage reachable (object store or disk)?
2. Loki logs: `ingester`, `distributor` errors, rate limits.
3. Are spokes sending (Alloy logs: 429 or 5xx on the Loki write)?

Typical fix: Fix storage or limits, restart Loki. Spokes buffer for a while and resend.

## RuleEvaluationFailing

A vmalert rule group returns errors, so its alerts may not fire.

First checks:

1. vmalert UI `/api/v1/rules`: find the group and read `lastError`.
2. Is VictoriaMetrics reachable from vmalert, and is the query valid?
3. Did a rule file change recently? Run `bin/check-alerts.py`.

Typical fix: Fix the expression or the datasource URL and reload vmalert (`kill -HUP` or `/-/reload`).

## AlertSendFailing

vmalert cannot deliver alerts to Alertmanager.

First checks:

1. Is Alertmanager running (`/-/healthy`)?
2. Is the `-notifier.url` in vmalert right?
3. Network or DNS between the two containers.

Typical fix: Restart Alertmanager or fix the URL. Until fixed, rely on the dead-man's switch.

## AlertmanagerNotificationsFailing

Alertmanager cannot deliver to an integration (ntfy, Teams, Healthchecks).

First checks:

1. `alertmanager` logs: the error names the integration and HTTP status.
2. Does the secret file exist and hold the right URL? (`ls -l /etc/alertmanager/secrets/`)
3. Is the target service reachable from the hub (ntfy up, Teams workflow enabled)?

Typical fix: Fix the URL file, renew the Teams workflow webhook, restart ntfy. The file is re-read on each send, so no restart is needed after a file change.

## NodeDiskUsageHigh

A filesystem is over 85% (warning) or 95% (critical).

First checks:

1. Which mountpoint and node: `df -h`, `du -xh --max-depth=1 /`.
2. Container images and logs: `crictl images`, `/var/log`.
3. Is there a runaway pod writing to its node disk?

Typical fix: Prune unused images, rotate logs, move the writer to a PVC, or grow the disk.

## NodeDiskFullIn24h

A filesystem is on track to fill within 24 hours.

First checks:

1. Same as NodeDiskUsageHigh.
2. Look at the 6 hour graph for a steady slope or one step.
3. Find what grows: `du -xh --max-depth=2`.

Typical fix: Stop the growth or add disk before it hits zero.

## NodeMemoryHigh

Available memory is under 10% (warning) or 3% (critical).

First checks:

1. `kubectl top node` and `kubectl top pod -A --sort-by=memory`.
2. Any pod without a memory limit?
3. Recent OOMKilled events (`dmesg`, ContainerOOMKilled).

Typical fix: Set limits, move workloads to another node, add nodes or memory.

## NodeCPUHigh

Average CPU above 90% for 30 minutes.

First checks:

1. `kubectl top pod -A --sort-by=cpu` on that node.
2. Was there a deploy or traffic spike?
3. Is it steal time on a VM (`mode="steal"`)?

Typical fix: Scale out, raise requests so the scheduler spreads pods, or fix the busy loop.

## NodeNotReady

A Kubernetes node has not been Ready for 10 minutes.

First checks:

1. `kubectl describe node NAME`: conditions and events.
2. Is the VM running in the cloud console? Is the kubelet running?
3. Disk, memory or PID pressure on the node.

Typical fix: Restart the kubelet, reboot or replace the node. Pod alerts on this node are suppressed meanwhile.

## NodeExporterDown

The node-exporter target cannot be scraped.

First checks:

1. Is the node-exporter pod or service running?
2. Is the node itself up (NodeNotReady firing)?
3. Port or firewall change on the host.

Typical fix: Restart the exporter or fix the network rule.

## PodCrashLooping

A container is in CrashLoopBackOff for 15 minutes.

First checks:

1. `kubectl -n NS logs POD -c CONTAINER --previous`.
2. `kubectl -n NS describe pod POD`: exit code, probes, events.
3. Config or secret change, or a dependency that is down.

Typical fix: Fix the config or image, roll back the last deploy.

## DeploymentUnavailable

A deployment has zero available replicas for 10 minutes.

First checks:

1. `kubectl -n NS get deploy,rs,pods`.
2. `kubectl -n NS describe deploy NAME`: events, quota, image pull errors.
3. Are nodes available (NodeNotReady, Pending pods)?

Typical fix: Roll back (`kubectl rollout undo`), fix the image or quota, add capacity.

## DeploymentReplicasMismatch

A deployment has fewer available replicas than desired for 20 minutes.

First checks:

1. `kubectl -n NS rollout status deploy/NAME`.
2. Pods Pending: resources, taints, PVC binding.
3. Readiness probe failing.

Typical fix: Fix what blocks the pods. If the rollout is stuck, undo it.

## StatefulSetNotReady

A StatefulSet has fewer ready pods than desired for 20 minutes.

First checks:

1. `kubectl -n NS get sts,pods`; which ordinal is not ready.
2. Its PVC bound and mountable? (`kubectl get pvc`)
3. Pod logs and events.

Typical fix: Fix the failing pod. Do not delete PVCs to get unstuck.

## PodNotReady

A pod has been Pending, Unknown or Failed for 15 minutes.

First checks:

1. `kubectl -n NS describe pod POD`: scheduling events.
2. Is the node healthy? Enough CPU and memory requests free?
3. Image pull or PVC problems.

Typical fix: Free capacity, fix the image or volume, delete a Failed pod so its controller recreates it.

## JobFailed

A Job has failed pods.

First checks:

1. `kubectl -n NS logs job/NAME`.
2. `kubectl -n NS describe job NAME`: backoff limit, reason.
3. Did a dependency or credential change?

Typical fix: Fix the cause and re-run. Delete the failed Job object to clear the alert, or set `ttlSecondsAfterFinished`.

## ContainerOOMKilled

A container was killed for exceeding its memory limit and restarted.

First checks:

1. `kubectl -n NS describe pod POD`: Last State OOMKilled.
2. Memory graph for the container against its limit.
3. Is it a leak (steady rise) or a spike (load, big input)?

Typical fix: Raise the limit, fix the leak, reduce concurrency.

## PVCFillingUp

A volume has under 15% free space.

First checks:

1. Which PVC and pod uses it.
2. What is written: logs, WAL, uploads.
3. Is the storage class expandable?

Typical fix: Clean data, or expand the PVC (`kubectl edit pvc`), then restart the pod if the filesystem needs it.

## PVCFullIn24h

A volume will fill within 24 hours at the current rate.

First checks:

1. Same as PVCFillingUp.
2. Look at the 6 hour slope.
3. Is retention or compaction not running?

Typical fix: Expand the volume or fix the writer today.

## ContainerCPUThrottling

A container is CPU-throttled in over half of its periods. Info only.

First checks:

1. CPU usage against the limit in Grafana.
2. Is the limit very low (under 200m)?
3. Is latency affected?

Typical fix: Raise or remove the CPU limit. Keep the request.

## ServiceHighErrorRatio

Many spans from a service end in error (over 5% warning, 25% critical).

First checks:

1. Traces Drilldown: filter by service, status error.
2. Logs for the service in that cluster.
3. Did a deploy or a dependency change at the time the ratio rose?

Typical fix: Roll back, or fix the failing dependency.

## ServiceHighLatencyP95

The p95 span duration of a service is over 2 seconds.

First checks:

1. Traces Drilldown: slowest spans for the service.
2. Downstream dependency latency (database, other service).
3. CPU throttling or saturation of its pods.

Typical fix: Scale out, fix the slow query or call. Change the threshold if 2s is normal for this service.

## UptimeCheckDown

An endpoint fails its probe from two or more locations (or from all locations).

First checks:

1. Open the URL yourself and check the error (`probe_http_status_code`, `probe_failed_due_to_regex`).
2. Is the service, ingress or DNS down?
3. Certificate expired (see CertificateExpiringSoon)?

Typical fix: Restore the service or the DNS and ingress path.

## UptimeCheckFailingOneLocation

An endpoint fails from one probe location only.

First checks:

1. Which `probe_location` fails; is the prober itself healthy?
2. DNS or routing from that location.
3. Is it a firewall or geo rule on the target?

Typical fix: Usually transient. If it persists, fix the path or the prober.

## CertificateExpiringSoon

A TLS certificate expires in under 21 days (warning) or 7 days (critical).

First checks:

1. `openssl s_client -connect HOST:443 -servername HOST | openssl x509 -noout -dates`.
2. Is cert-manager or the renewal job running? `kubectl get certificate -A`.
3. ACME challenge failing (DNS, HTTP path)?

Typical fix: Fix the renewal and force it, or install a new certificate.

## LogErrorSpike

More than 20% of a namespace's log lines contain error-like words, for 10 minutes.

First checks:

1. Logs Drilldown for the namespace, filter on the error text.
2. Which pod or container is noisiest?
3. Did a deploy or an outage in a dependency start it?

Typical fix: Fix the cause. If the lines are harmless noise, lower their log level or narrow the rule.
