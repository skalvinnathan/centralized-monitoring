# VM spokes: Grafana Alloy on Linux and Windows

One Alloy service per machine. It sends host metrics, Alloy's own metrics, logs and OTLP from local apps to the hub, with the labels `cluster` (from `CLUSTER`) and `host` (the machine's hostname).

| File | For |
|---|---|
| `linux/config.alloy` | Debian, Ubuntu, RHEL and similar. Node Exporter metrics, `/var/log/*.log`, `/var/log/syslog` or `/var/log/messages`, the systemd journal (label `unit`), OTLP on 127.0.0.1:4317/4318. |
| `windows/config.alloy` | Windows Server. Windows exporter metrics, Application and System event logs, OTLP on 127.0.0.1:4317/4318. |

Before you start, get three values. On the hub, `bin/add-spoke.sh <name>` creates the spoke and prints its token.

| Variable | Example | Meaning |
|---|---|---|
| `HUB_URL` | `https://ingest.obs.example.com` | the hub's ingest address, `https://$INGEST_HOST`, no trailing slash |
| `HUB_TOKEN` | (from add-spoke) | the spoke's bearer token |
| `CLUSTER` | `vm-fleet-eu` | the spoke name. Several machines can share one spoke name; `host` tells them apart. |

The machine needs outbound HTTPS (443) to `HUB_URL`. Nothing inbound.

## Linux

Install from Grafana's package repository (commands from the Alloy install guide).

Debian or Ubuntu:

```bash
sudo apt-get install -y gpg wget
sudo mkdir -p /etc/apt/keyrings
sudo wget -O /etc/apt/keyrings/grafana.asc https://apt.grafana.com/gpg-full.key
sudo chmod 644 /etc/apt/keyrings/grafana.asc
echo "deb [signed-by=/etc/apt/keyrings/grafana.asc] https://apt.grafana.com stable main" | sudo tee /etc/apt/sources.list.d/grafana.list
sudo apt-get update
sudo apt-get install -y alloy
```

RHEL, Rocky, Alma or Fedora:

```bash
wget -q -O gpg.key https://rpm.grafana.com/gpg.key
sudo rpm --import gpg.key
echo -e '[grafana]\nname=grafana\nbaseurl=https://rpm.grafana.com\nrepo_gpgcheck=1\nenabled=1\ngpgcheck=1\ngpgkey=https://rpm.grafana.com/gpg.key\nsslverify=1' | sudo tee /etc/yum.repos.d/grafana.repo
sudo dnf install -y alloy
```

Then, on both:

```bash
# 1. The config.
sudo cp collectors/vm/linux/config.alloy /etc/alloy/config.alloy

# 2. The environment, readable by root only, loaded by a systemd drop-in.
sudo install -m 600 /dev/null /etc/alloy/hub.env
sudo tee /etc/alloy/hub.env >/dev/null <<'EOF'
HUB_URL=https://ingest.obs.example.com
HUB_TOKEN=<token from add-spoke>
CLUSTER=vm-fleet-eu
EOF
sudo mkdir -p /etc/systemd/system/alloy.service.d
printf '[Service]\nEnvironmentFile=/etc/alloy/hub.env\n' | sudo tee /etc/systemd/system/alloy.service.d/hub.conf

# 3. Let Alloy read log files and the journal.
sudo usermod -aG adm,systemd-journal alloy

# 4. Start.
sudo systemctl daemon-reload
sudo systemctl enable --now alloy
sudo systemctl restart alloy
```

On RHEL, `/var/log/messages` is readable by root only. Either leave it out (the journal has the same lines) or grant read access with an ACL: `sudo setfacl -m u:alloy:r /var/log/messages` (log rotation recreates the file; add the ACL to the logrotate `postrotate` or a default ACL on `/var/log`).

On Debian and Ubuntu, `/var/log/syslog` holds the same lines as the journal. To avoid storing them twice, delete the `/var/log/syslog` and `/var/log/messages` lines in `config.alloy`.

Roll out to many machines with Ansible or any config tool: the same three files on every machine, only `hub.env` differs.

## Windows

1. Download `alloy-installer-windows-amd64.exe.zip` from the latest release at https://github.com/grafana/alloy/releases/latest and unzip it. Or use `winget install GrafanaLabs.Alloy`.
2. In an Administrator PowerShell, install silently with the config and the three variables (the installer stores them for the service):

```powershell
Copy-Item collectors\vm\windows\config.alloy C:\ProgramData\alloy-config.alloy
& .\alloy-installer-windows-amd64.exe /S /CONFIG=C:\ProgramData\alloy-config.alloy /DISABLEREPORTING=yes `
  "/ENVIRONMENT=HUB_URL=https://ingest.obs.example.com\0HUB_TOKEN=<token>\0CLUSTER=vm-fleet-eu"
```

To change the variables later, edit the service's `Environment` value (one `KEY=VALUE` per line) and restart:

```powershell
Set-ItemProperty -Path 'HKLM:\SOFTWARE\GrafanaLabs\Alloy' -Name Environment -Type MultiString `
  -Value @('HUB_URL=https://ingest.obs.example.com', 'HUB_TOKEN=<token>', 'CLUSTER=vm-fleet-eu')
Restart-Service Alloy
```

The default config path is `C:\Program Files\GrafanaLabs\Alloy\config.alloy` if you install without `/CONFIG`. The registry key also holds `Arguments`, the command-line flags; leave them as installed.

## Check that it works

1. **Alloy UI.** On the machine, open http://127.0.0.1:12345. Every component should be green ("healthy"). Click `prometheus.remote_write.hub`, `loki.write.hub` or `otelcol.exporter.otlphttp.hub` to see their arguments and errors. Over SSH: `ssh -L 12345:127.0.0.1:12345 <host>` and open the same URL locally.
2. **Service logs.** Linux: `sudo journalctl -u alloy -f`. Windows: Event Viewer, Windows Logs, Application, source `Alloy`. A 401 means a wrong token; a TLS or DNS error means a wrong `HUB_URL`.
3. **Alloy's own counters** at http://127.0.0.1:12345/metrics. These should stay at 0 or not grow:
   - `prometheus_remote_storage_samples_failed_total`
   - `loki_write_dropped_entries_total`
   - `otelcol_exporter_send_failed_spans_total`
4. **On the hub**, in Grafana Explore:
   - metrics: `up{cluster="vm-fleet-eu", host="<hostname>"}` shows the `integrations/node_exporter` (or `integrations/windows-exporter`) and `integrations/alloy` jobs at 1;
   - logs: `{cluster="vm-fleet-eu", host="<hostname>"}` shows lines from `job="varlogs"`, `job="journal"` or `job="windows-eventlog"`;
   - traces: search Tempo for `resource.cluster="vm-fleet-eu"` after a local app has sent some.

## When the hub is down

Metrics wait in Alloy's write-ahead log for up to 8 hours and are sent when the hub returns. Log batches are retried for about an hour each while reading pauses, so lines wait in the files, the journal or the event log. Traces are retried for 30 minutes in memory, then dropped.
