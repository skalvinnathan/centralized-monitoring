# Alerts

Rules and routing for the hub.

- `metrics/*.yml`: metric rules. vmalert evaluates them against VictoriaMetrics.
- `logs/logs.yml`: log rules in LogQL. The Loki ruler evaluates them.
- `alertmanager.yml`: routing, inhibition and time windows.
- `../docs/runbooks.md`: one section per alert.
- `../bin/check-alerts.py`: static checks. Run it before every commit.

Status: checked by reading against the docs and by `check-alerts.py`. Not yet run through `promtool`, `vmalert -dryRun` or `amtool check-config`. Run those on the hub first.

## Add or change a rule

1. Pick the file by topic, or add a new `.yml` with a `groups:` list.
2. Write the rule. Every alerting rule needs:
   - `labels.severity`: `critical`, `warning` or `info`.
   - `annotations.summary`, `description` and `runbook`.
   - Keep `cluster` in the output (use `by (cluster, ...)`) and name cluster, namespace, pod or instance in the text.
   - A realistic `for:`. Use 10 to 15 minutes for most things. Short `for` values flap.
3. Add a section to `docs/runbooks.md`. The heading is the alert name. The `runbook` annotation is `docs/runbooks.md#<alertname in lowercase>`.
4. Run `python3 bin/check-alerts.py`.
5. Reload: vmalert with `curl -X POST hub:8880/-/reload`. Loki loads rule files from its ruler directory, which reloads on its own poll interval.

Two severities with one alert name (for example `NodeDiskUsageHigh` at 85% and 95%) are fine. The critical one hides the warning (see inhibit rules).

Do not write rules on `nginx_ingress_*`. Ingress-nginx is retired. Use the span metrics in `services.yml` for HTTP rate, errors and latency.

## How severities route

| Severity | Where | When |
|---|---|---|
| `critical` | `oncall`: ntfy and Teams | any hour |
| `warning` | `team-chat`: Teams (Slack example in the file) | business hours only |
| `info` | nowhere (`blackhole`) | visible in Grafana only |
| `none` | `Watchdog` and `LogsWatchdog` go to the dead-man's switch | always |

Change the time zone or hours in one place: the `business-hours` interval at the bottom of `alertmanager.yml` (the `location:` line). Warnings raised at night are sent when the window opens, if still firing.

Inhibition: a critical hides the warning with the same alert name, cluster, namespace and instance. `SpokeSilent` hides every other alert from that cluster. `NodeNotReady` hides `PodCrashLooping` and `PodNotReady` for pods on that node (those rules carry the `node` label).

Secret files, read from `/etc/alertmanager/secrets/` (mount them, never commit them):

| File | Content |
|---|---|
| `deadman_url` | Healthchecks ping URL for the metric path |
| `deadman_logs_url` | Healthchecks ping URL for the log path |
| `ntfy_url` | full ntfy topic URL with `?template=alertmanager` (ntfy then formats the Alertmanager payload) |
| `teams_critical_url` | Teams workflow webhook, on-call channel |
| `teams_chat_url` | Teams workflow webhook, team channel |

## Silence an alert

amtool:

    amtool --alertmanager.url=http://hub:9093 silence add cluster=aks-test alertname=NodeCPUHigh \
      --duration=4h --comment="load test" --author=you
    amtool --alertmanager.url=http://hub:9093 silence query
    amtool --alertmanager.url=http://hub:9093 silence expire <id>

Grafana: add the hub Alertmanager as a data source of type Alertmanager. Open Alerting, then Silences, then Create silence. Add matchers such as `cluster=aks-test`. Set the duration and a comment.

For planned work that repeats, use a time interval (`maintenance` example) instead of many silences.

## Spoke silent: how it works

The old idea, `count by (cluster)(last_over_time(up[1d])) unless count by (cluster)(up)`, stops firing after one day, because the cluster leaves the 1-day window. A real outage lasts longer than that.

The rule here uses a recording rule, `cluster:spoke_last_seen:timestamp_seconds`. Each minute it stores the latest `up` timestamp per cluster. If `up` is gone, it re-reads its own last value (`last_over_time(...[7d])`) and writes it again. So the last-seen time survives and the series never goes stale. `SpokeSilent` fires when the last-seen time is more than 10 minutes old, and stops after 14 days so a retired cluster does not alert for ever. No list of clusters is needed: a new spoke is picked up on its first sample.

Costs: it needs vmalert to have remote write to VictoriaMetrics (`-remoteWrite.url`). If the recording series is lost (VictoriaMetrics data loss), the history is lost with it. To drop a retired cluster at once, delete its series (command in the runbook).

## Dead-man's switch

`Watchdog` always fires. Alertmanager sends it to a webhook every minute. The webhook is a Healthchecks ping URL. Healthchecks must run on a different machine (and network) from the hub. If pings stop, Healthchecks tells you the hub (vmalert, Alertmanager or the host) is down. That is the only way to be told when the thing that alerts is itself dead.

Set up:

1. In your self-hosted Healthchecks, create a check with a period of 1 minute and a grace of 3 to 5 minutes. Attach an email, ntfy or Teams integration there.
2. Copy its ping URL into the hub file `deadman_url`.
3. Make a second check for `LogsWatchdog` (from the Loki ruler) and put its URL in `deadman_logs_url`.
4. Test: stop vmalert, wait out the grace time, expect a Healthchecks alert.

## Paging a human

Now, no rota: ntfy.

1. Run ntfy (or use your own). Create a topic with a long random name, or use access control.
2. Put the topic URL in `ntfy_url`, for example `https://ntfy.example.com/oncall?template=alertmanager`. Add `&priority=urgent` if wanted.
3. Everyone on the team subscribes to the topic in the ntfy phone app.

Everyone gets every critical. There is no schedule, no escalation and no acknowledgement.

Later, when you need a rota: GoAlert (Apache-2.0).

1. Run GoAlert and Postgres.
2. Create a Generic API integration key for the service.
3. Replace the ntfy webhook in the `oncall` receiver with a webhook to GoAlert's generic endpoint, with the key in a file. GoAlert's endpoint takes its own JSON, so put a small mapper in front or use its Prometheus Alertmanager integration if present in your version (check the GoAlert docs).
4. Build schedules, escalation policies and rotations in GoAlert. It handles acknowledgement.

GoAlert can notify by push, email and webhook for free. Making a phone ring or sending an SMS needs a carrier account such as Twilio. That is billed per message and per number. Budget for it.
