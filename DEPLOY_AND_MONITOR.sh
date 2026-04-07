#!/bin/bash
# ═══════════════════════════════════════════════════════════════
#   NewsPortal — Complete VPS Deployment Guide
#   EC2 Ubuntu 22.04 | Django 5.2 + Prometheus + Grafana + Loki
# ═══════════════════════════════════════════════════════════════
#
#   এই file টি guide হিসেবে পড়ো।
#   প্রতিটি section আলাদাভাবে terminal-এ run করো।
#
# ═══════════════════════════════════════════════════════════════

# ──────────────────────────────────────────────────────────────
# PART 1 — EC2 / VPS Initial Setup
# ──────────────────────────────────────────────────────────────

# Step 1.1: SSH দিয়ে EC2 তে connect করো
# ssh -i your-key.pem ubuntu@YOUR_EC2_IP

# Step 1.2: System update
sudo apt update && sudo apt upgrade -y

# Step 1.3: প্রয়োজনীয় packages install
sudo apt install -y python3 python3-pip python3-venv python3-dev \
    git nginx curl wget unzip build-essential \
    libpq-dev libssl-dev libffi-dev ufw

# Step 1.4: Firewall configure করো
sudo ufw allow 22/tcp      # SSH
sudo ufw allow 80/tcp      # HTTP
sudo ufw allow 443/tcp     # HTTPS
sudo ufw allow 8000/tcp    # Django (development only — remove in prod)
sudo ufw allow 3000/tcp    # Grafana
sudo ufw enable
sudo ufw status

# ──────────────────────────────────────────────────────────────
# PART 2 — Django Project Deploy করো
# ──────────────────────────────────────────────────────────────

# Step 2.1: Project upload করো (local থেকে)
# Local machine এ: zip করো
# zip -r newsportal.zip newsportal/
# scp -i your-key.pem newsportal.zip ubuntu@YOUR_EC2_IP:~/

# Step 2.2: VPS তে unzip করো
cd ~
unzip newsportal.zip
cd newsportal

# Step 2.3: Virtual environment তৈরি ও packages install
python3 -m venv venv
source venv/bin/activate
pip install --upgrade pip
pip install -r requirements.txt

# Step 2.4: .env file তৈরি করো
cp .env.example .env
nano .env
# নিচের values change করো:
# SECRET_KEY=একটা লম্বা random string দাও
# DEBUG=False
# ALLOWED_HOSTS=YOUR_EC2_IP,yourdomain.com

# Step 2.5: Static files ও database setup
python manage.py collectstatic --noinput
python manage.py migrate
python manage.py loaddata news/fixtures/initial_data.json

# Step 2.6: Superuser তৈরি করো
python manage.py createsuperuser

# Step 2.7: Log directory তৈরি করো
sudo mkdir -p /var/log/newsportal
sudo chown ubuntu:ubuntu /var/log/newsportal

# ──────────────────────────────────────────────────────────────
# PART 3 — Gunicorn systemd service তৈরি করো
# ──────────────────────────────────────────────────────────────

sudo tee /etc/systemd/system/newsportal.service > /dev/null <<EOF
[Unit]
Description=NewsPortal Django App (Gunicorn)
After=network.target

[Service]
User=ubuntu
Group=www-data
WorkingDirectory=/home/ubuntu/newsportal
Environment="PATH=/home/ubuntu/newsportal/venv/bin"
EnvironmentFile=/home/ubuntu/newsportal/.env
ExecStart=/home/ubuntu/newsportal/venv/bin/gunicorn \
    --config gunicorn.conf.py \
    newsportal.wsgi:application
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl start newsportal
sudo systemctl enable newsportal
sudo systemctl status newsportal

# ──────────────────────────────────────────────────────────────
# PART 4 — Nginx configure করো
# ──────────────────────────────────────────────────────────────

sudo tee /etc/nginx/sites-available/newsportal > /dev/null <<'EOF'
server {
    listen 80;
    server_name YOUR_EC2_IP;   # তোমার IP বা domain দাও

    client_max_body_size 10M;

    # Static files
    location /static/ {
        alias /home/ubuntu/newsportal/staticfiles/;
        expires 30d;
        add_header Cache-Control "public, immutable";
    }

    # Media files
    location /media/ {
        alias /home/ubuntu/newsportal/media/;
        expires 7d;
    }

    # Django app
    location / {
        proxy_pass http://127.0.0.1:8000;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_redirect off;
        proxy_connect_timeout 30s;
        proxy_read_timeout 30s;
    }

    # Grafana reverse proxy
    location /grafana/ {
        proxy_pass http://127.0.0.1:3000/;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
    }
}
EOF

sudo ln -sf /etc/nginx/sites-available/newsportal /etc/nginx/sites-enabled/
sudo rm -f /etc/nginx/sites-enabled/default
sudo nginx -t
sudo systemctl restart nginx
sudo systemctl enable nginx

# ──────────────────────────────────────────────────────────────
# PART 5 — Prometheus Install করো
# ──────────────────────────────────────────────────────────────

# Step 5.1: User তৈরি করো
sudo useradd --no-create-home --shell /bin/false prometheus 2>/dev/null || true

# Step 5.2: Directories তৈরি করো
sudo mkdir -p /etc/prometheus /var/lib/prometheus

# Step 5.3: Download ও install করো
cd /tmp
wget -q https://github.com/prometheus/prometheus/releases/download/v2.51.0/prometheus-2.51.0.linux-amd64.tar.gz
tar xf prometheus-2.51.0.linux-amd64.tar.gz
cd prometheus-2.51.0.linux-amd64

sudo cp prometheus promtool /usr/local/bin/
sudo cp -r consoles console_libraries /etc/prometheus/
sudo chown -R prometheus:prometheus /etc/prometheus /var/lib/prometheus
sudo chown prometheus:prometheus /usr/local/bin/prometheus /usr/local/bin/promtool

# Step 5.4: Prometheus config তৈরি করো
sudo tee /etc/prometheus/prometheus.yml > /dev/null <<'EOF'
global:
  scrape_interval: 15s
  evaluation_interval: 15s

alerting:
  alertmanagers:
    - static_configs:
        - targets: ['localhost:9093']

rule_files:
  - "/etc/prometheus/alert_rules.yml"

scrape_configs:

  # Prometheus itself
  - job_name: 'prometheus'
    static_configs:
      - targets: ['localhost:9090']

  # Server metrics (Node Exporter)
  - job_name: 'node_exporter'
    static_configs:
      - targets: ['localhost:9100']
    relabel_configs:
      - source_labels: [__address__]
        target_label: instance
        replacement: 'newsportal-server'

  # Django application metrics
  - job_name: 'django_newsportal'
    static_configs:
      - targets: ['localhost:8000']
    metrics_path: '/metrics'
    scrape_interval: 30s
    relabel_configs:
      - source_labels: [__address__]
        target_label: instance
        replacement: 'newsportal-app'

  # Nginx metrics (if nginx-prometheus-exporter installed)
  - job_name: 'nginx'
    static_configs:
      - targets: ['localhost:9113']
EOF

sudo chown prometheus:prometheus /etc/prometheus/prometheus.yml

# Step 5.5: Alert rules তৈরি করো
sudo tee /etc/prometheus/alert_rules.yml > /dev/null <<'EOF'
groups:
  - name: server_health
    rules:

      - alert: InstanceDown
        expr: up == 0
        for: 1m
        labels:
          severity: critical
        annotations:
          summary: "Service {{ $labels.job }} is DOWN"
          description: "{{ $labels.instance }} has been down for >1 minute."

      - alert: HighCPUUsage
        expr: 100 - (avg by(instance)(rate(node_cpu_seconds_total{mode="idle"}[5m])) * 100) > 85
        for: 5m
        labels:
          severity: warning
        annotations:
          summary: "High CPU on {{ $labels.instance }}"
          description: "CPU usage is {{ printf \"%.1f\" $value }}% for 5+ minutes."

      - alert: HighMemoryUsage
        expr: (1 - (node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)) * 100 > 90
        for: 5m
        labels:
          severity: critical
        annotations:
          summary: "High RAM on {{ $labels.instance }}"
          description: "Memory usage is {{ printf \"%.1f\" $value }}%."

      - alert: DiskSpaceLow
        expr: (1 - (node_filesystem_avail_bytes{fstype!~"tmpfs|devtmpfs"} / node_filesystem_size_bytes)) * 100 > 85
        for: 2m
        labels:
          severity: warning
        annotations:
          summary: "Low disk on {{ $labels.instance }}"
          description: "Disk {{ $labels.mountpoint }} is {{ printf \"%.1f\" $value }}% full."

  - name: django_app
    rules:

      - alert: DjangoHighErrorRate
        expr: rate(django_http_responses_total_by_status_view_method_total{status=~"5.."}[5m]) > 0.05
        for: 2m
        labels:
          severity: critical
        annotations:
          summary: "Django 5xx errors spike"
          description: "{{ printf \"%.2f\" $value }} errors/sec on {{ $labels.view }}."

      - alert: DjangoSlowRequests
        expr: histogram_quantile(0.95, rate(django_http_requests_latency_seconds_by_view_method_bucket[5m])) > 3
        for: 5m
        labels:
          severity: warning
        annotations:
          summary: "Django slow responses"
          description: "P95 latency is {{ printf \"%.2f\" $value }}s."

      - alert: DjangoHighRequestRate
        expr: rate(django_http_requests_total_by_method_total[5m]) > 100
        for: 2m
        labels:
          severity: info
        annotations:
          summary: "High traffic on Django"
          description: "{{ printf \"%.0f\" $value }} requests/sec."
EOF

sudo chown prometheus:prometheus /etc/prometheus/alert_rules.yml

# Step 5.6: Systemd service তৈরি করো
sudo tee /etc/systemd/system/prometheus.service > /dev/null <<'EOF'
[Unit]
Description=Prometheus Monitoring
Wants=network-online.target
After=network-online.target

[Service]
User=prometheus
Group=prometheus
Type=simple
ExecStart=/usr/local/bin/prometheus \
    --config.file=/etc/prometheus/prometheus.yml \
    --storage.tsdb.path=/var/lib/prometheus/ \
    --web.console.templates=/etc/prometheus/consoles \
    --web.console.libraries=/etc/prometheus/console_libraries \
    --storage.tsdb.retention.time=15d \
    --web.enable-lifecycle
Restart=always

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl start prometheus
sudo systemctl enable prometheus
echo "✅ Prometheus running at http://localhost:9090"

# ──────────────────────────────────────────────────────────────
# PART 6 — Node Exporter Install করো
# ──────────────────────────────────────────────────────────────

cd /tmp
wget -q https://github.com/prometheus/node_exporter/releases/download/v1.7.0/node_exporter-1.7.0.linux-amd64.tar.gz
tar xf node_exporter-1.7.0.linux-amd64.tar.gz
sudo cp node_exporter-1.7.0.linux-amd64/node_exporter /usr/local/bin/

sudo useradd --no-create-home --shell /bin/false node_exporter 2>/dev/null || true
sudo chown node_exporter:node_exporter /usr/local/bin/node_exporter

sudo tee /etc/systemd/system/node_exporter.service > /dev/null <<'EOF'
[Unit]
Description=Node Exporter — Server Metrics
Wants=network-online.target
After=network-online.target

[Service]
User=node_exporter
Group=node_exporter
Type=simple
ExecStart=/usr/local/bin/node_exporter \
    --collector.systemd \
    --collector.processes
Restart=always

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl start node_exporter
sudo systemctl enable node_exporter
echo "✅ Node Exporter running at http://localhost:9100/metrics"

# ──────────────────────────────────────────────────────────────
# PART 7 — Grafana Install করো
# ──────────────────────────────────────────────────────────────

# Repository add করো
sudo apt install -y apt-transport-https software-properties-common
wget -q -O - https://apt.grafana.com/gpg.key | gpg --dearmor | \
    sudo tee /etc/apt/keyrings/grafana.gpg > /dev/null
echo "deb [signed-by=/etc/apt/keyrings/grafana.gpg] https://apt.grafana.com stable main" | \
    sudo tee /etc/apt/sources.list.d/grafana.list

sudo apt update -q
sudo apt install grafana -y

# Grafana config — default port 3000 রাখছি
sudo tee -a /etc/grafana/grafana.ini > /dev/null <<'EOF'

# NewsPortal custom config
[server]
http_port = 3000
domain = localhost
root_url = %(protocol)s://%(domain)s/grafana/
serve_from_sub_path = true

[security]
admin_user = admin
admin_password = admin123

[auth.anonymous]
enabled = false
EOF

sudo systemctl daemon-reload
sudo systemctl start grafana-server
sudo systemctl enable grafana-server
echo "✅ Grafana running at http://YOUR_IP:3000"
echo "   Login: admin / admin123"

# ──────────────────────────────────────────────────────────────
# PART 8 — Loki Install করো
# ──────────────────────────────────────────────────────────────

cd /tmp
wget -q https://github.com/grafana/loki/releases/download/v3.0.0/loki-linux-amd64.zip
unzip -q loki-linux-amd64.zip
sudo mv loki-linux-amd64 /usr/local/bin/loki
sudo chmod +x /usr/local/bin/loki

sudo mkdir -p /etc/loki /var/lib/loki/chunks /var/lib/loki/rules

sudo tee /etc/loki/loki-config.yml > /dev/null <<'EOF'
auth_enabled: false

server:
  http_listen_port: 3100
  grpc_listen_port: 9096
  log_level: warn

common:
  instance_addr: 127.0.0.1
  path_prefix: /var/lib/loki
  storage:
    filesystem:
      chunks_directory: /var/lib/loki/chunks
      rules_directory: /var/lib/loki/rules
  replication_factor: 1
  ring:
    kvstore:
      store: inmemory

schema_config:
  configs:
    - from: 2024-01-01
      store: tsdb
      object_store: filesystem
      schema: v13
      index:
        prefix: index_
        period: 24h

limits_config:
  retention_period: 30d
  ingestion_rate_mb: 4
  ingestion_burst_size_mb: 6

ruler:
  alertmanager_url: http://localhost:9093

compactor:
  working_directory: /var/lib/loki/compactor
  retention_enabled: true
EOF

sudo tee /etc/systemd/system/loki.service > /dev/null <<'EOF'
[Unit]
Description=Loki Log Aggregation System
After=network.target

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/loki -config.file=/etc/loki/loki-config.yml
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl start loki
sudo systemctl enable loki
echo "✅ Loki running at http://localhost:3100"

# ──────────────────────────────────────────────────────────────
# PART 9 — Promtail Install করো
# ──────────────────────────────────────────────────────────────

cd /tmp
wget -q https://github.com/grafana/loki/releases/download/v3.0.0/promtail-linux-amd64.zip
unzip -q promtail-linux-amd64.zip
sudo mv promtail-linux-amd64 /usr/local/bin/promtail
sudo chmod +x /usr/local/bin/promtail

sudo mkdir -p /etc/promtail

sudo tee /etc/promtail/promtail-config.yml > /dev/null <<'EOF'
server:
  http_listen_port: 9080
  grpc_listen_port: 0

positions:
  filename: /tmp/promtail-positions.yaml

clients:
  - url: http://localhost:3100/loki/api/v1/push

scrape_configs:

  # System logs
  - job_name: system
    static_configs:
      - targets: [localhost]
        labels:
          job: syslog
          host: newsportal-server
          __path__: /var/log/syslog

  # Nginx access log
  - job_name: nginx_access
    static_configs:
      - targets: [localhost]
        labels:
          job: nginx
          log_type: access
          host: newsportal-server
          __path__: /var/log/nginx/access.log
    pipeline_stages:
      - regex:
          expression: '^(?P<ip>\S+) \S+ \S+ \[(?P<timestamp>[^\]]+)\] "(?P<method>\S+) (?P<path>\S+)[^"]*" (?P<status>\d+) (?P<bytes>\d+)'
      - labels:
          method:
          status:

  # Nginx error log
  - job_name: nginx_error
    static_configs:
      - targets: [localhost]
        labels:
          job: nginx
          log_type: error
          host: newsportal-server
          __path__: /var/log/nginx/error.log

  # Django application log
  - job_name: django_app
    static_configs:
      - targets: [localhost]
        labels:
          job: django
          app: newsportal
          host: newsportal-server
          __path__: /home/ubuntu/newsportal/logs/app.log
    pipeline_stages:
      - regex:
          expression: '^(?P<level>DEBUG|INFO|WARNING|ERROR|CRITICAL)\s+(?P<timestamp>\d{4}-\d{2}-\d{2}\s\d{2}:\d{2}:\d{2},\d+)'
      - labels:
          level:

  # Django error log
  - job_name: django_errors
    static_configs:
      - targets: [localhost]
        labels:
          job: django
          log_type: error
          app: newsportal
          host: newsportal-server
          __path__: /home/ubuntu/newsportal/logs/errors.log
    pipeline_stages:
      - regex:
          expression: '^(?P<level>ERROR|CRITICAL)'
      - labels:
          level:

  # Gunicorn logs
  - job_name: gunicorn
    static_configs:
      - targets: [localhost]
        labels:
          job: gunicorn
          app: newsportal
          host: newsportal-server
          __path__: /var/log/newsportal/*.log
EOF

sudo tee /etc/systemd/system/promtail.service > /dev/null <<'EOF'
[Unit]
Description=Promtail — Log Shipper for Loki
After=network.target loki.service

[Service]
Type=simple
User=root
ExecStart=/usr/local/bin/promtail -config.file=/etc/promtail/promtail-config.yml
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl start promtail
sudo systemctl enable promtail
echo "✅ Promtail running — shipping logs to Loki"

# ──────────────────────────────────────────────────────────────
# PART 10 — AlertManager Install করো
# ──────────────────────────────────────────────────────────────

cd /tmp
wget -q https://github.com/prometheus/alertmanager/releases/download/v0.27.0/alertmanager-0.27.0.linux-amd64.tar.gz
tar xf alertmanager-0.27.0.linux-amd64.tar.gz
cd alertmanager-0.27.0.linux-amd64

sudo cp alertmanager amtool /usr/local/bin/
sudo mkdir -p /etc/alertmanager /var/lib/alertmanager
sudo chown -R prometheus:prometheus /etc/alertmanager /var/lib/alertmanager

sudo tee /etc/alertmanager/alertmanager.yml > /dev/null <<'EOF'
global:
  resolve_timeout: 5m

  # Gmail SMTP — App Password লাগবে
  # smtp_smarthost: 'smtp.gmail.com:587'
  # smtp_from: 'alerts@yourdomain.com'
  # smtp_auth_username: 'your@gmail.com'
  # smtp_auth_password: 'your-app-password'

route:
  group_by: ['alertname', 'job']
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 12h
  receiver: 'slack-alerts'

  routes:
    - match:
        severity: critical
      receiver: 'slack-alerts'
      repeat_interval: 1h

    - match:
        severity: warning
      receiver: 'slack-alerts'
      repeat_interval: 6h

receivers:
  - name: 'slack-alerts'
    slack_configs:
      - api_url: 'https://hooks.slack.com/services/YOUR/SLACK/WEBHOOK'
        channel: '#alerts'
        send_resolved: true
        title: '{{ if eq .Status "firing" }}🔥{{ else }}✅{{ end }} [{{ .Status | toUpper }}] {{ .GroupLabels.alertname }}'
        text: |
          {{ range .Alerts }}
          *Alert:* {{ .Annotations.summary }}
          *Description:* {{ .Annotations.description }}
          *Severity:* {{ .Labels.severity }}
          *Instance:* {{ .Labels.instance }}
          {{ end }}

  # Email receiver (uncomment and configure above)
  # - name: 'email-alerts'
  #   email_configs:
  #     - to: 'team@yourdomain.com'
  #       send_resolved: true

inhibit_rules:
  - source_match:
      severity: 'critical'
    target_match:
      severity: 'warning'
    equal: ['alertname', 'instance']
EOF

sudo chown prometheus:prometheus /etc/alertmanager/alertmanager.yml

sudo tee /etc/systemd/system/alertmanager.service > /dev/null <<'EOF'
[Unit]
Description=AlertManager — Alert Routing
Wants=network-online.target
After=network-online.target prometheus.service

[Service]
User=prometheus
Group=prometheus
Type=simple
ExecStart=/usr/local/bin/alertmanager \
    --config.file=/etc/alertmanager/alertmanager.yml \
    --storage.path=/var/lib/alertmanager/ \
    --web.listen-address=:9093
Restart=always

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl start alertmanager
sudo systemctl enable alertmanager
echo "✅ AlertManager running at http://localhost:9093"

# ──────────────────────────────────────────────────────────────
# PART 11 — Grafana এ Data Sources ও Dashboards configure করো
# ──────────────────────────────────────────────────────────────

# Browser এ যাও: http://YOUR_IP:3000
# Login: admin / admin123

# --- Prometheus Data Source যোগ করো ---
# 1. Left sidebar → Connections → Data Sources
# 2. "Add data source" → Prometheus
# 3. URL: http://localhost:9090
# 4. "Save & Test" → "Successfully queried"

# --- Loki Data Source যোগ করো ---
# 1. "Add data source" → Loki
# 2. URL: http://localhost:3100
# 3. "Save & Test" → "Data source connected"

# --- Dashboard Import করো ---
# 1. Left sidebar → Dashboards → Import
# 2. নিচের Dashboard IDs দিয়ে import করো:

# Dashboard ID: 1860
# → Node Exporter Full (server metrics — CPU, RAM, Disk, Network সব দেখাবে)

# Dashboard ID: 17658
# → Django Prometheus Dashboard

# Dashboard ID: 13639
# → Loki Logs Dashboard

# Dashboard ID: 3662
# → Prometheus 2.0 Overview

# ──────────────────────────────────────────────────────────────
# PART 12 — সব Service Status Verify করো
# ──────────────────────────────────────────────────────────────

echo ""
echo "═══════════════════════════════════════════"
echo "  Checking all services..."
echo "═══════════════════════════════════════════"

services=("newsportal" "nginx" "prometheus" "node_exporter" "grafana-server" "loki" "promtail" "alertmanager")

for svc in "${services[@]}"; do
    status=$(systemctl is-active "$svc" 2>/dev/null)
    if [ "$status" = "active" ]; then
        echo "  ✅ $svc — running"
    else
        echo "  ❌ $svc — $status"
    fi
done

echo ""
echo "  Health checks:"
curl -sf http://localhost:9090/-/healthy > /dev/null && echo "  ✅ Prometheus healthy" || echo "  ❌ Prometheus not ready"
curl -sf http://localhost:9100/metrics > /dev/null && echo "  ✅ Node Exporter healthy" || echo "  ❌ Node Exporter not ready"
curl -sf http://localhost:3000/api/health > /dev/null && echo "  ✅ Grafana healthy" || echo "  ❌ Grafana not ready"
curl -sf http://localhost:3100/ready > /dev/null && echo "  ✅ Loki ready" || echo "  ❌ Loki not ready"
curl -sf http://localhost:9093/-/healthy > /dev/null && echo "  ✅ AlertManager healthy" || echo "  ❌ AlertManager not ready"
curl -sf http://localhost:8000/metrics > /dev/null && echo "  ✅ Django metrics endpoint OK" || echo "  ❌ Django metrics not ready"

echo ""
echo "═══════════════════════════════════════════"
echo "  DEPLOYMENT COMPLETE! 🎉"
echo "═══════════════════════════════════════════"
echo ""
echo "  URLs:"
echo "  🌐 NewsPortal App  → http://YOUR_EC2_IP/"
echo "  📊 Grafana         → http://YOUR_EC2_IP:3000"
echo "  📈 Prometheus      → http://YOUR_EC2_IP:9090  (internal only in prod)"
echo "  🔔 AlertManager    → http://YOUR_EC2_IP:9093  (internal only in prod)"
echo "  📋 Django Metrics  → http://YOUR_EC2_IP/metrics"
echo "  🔌 REST API        → http://YOUR_EC2_IP/api/"
echo "  ⚙️  Admin Panel     → http://YOUR_EC2_IP/admin/"
echo ""

# ──────────────────────────────────────────────────────────────
# PART 13 — কিছু কাজের PromQL Queries
# ──────────────────────────────────────────────────────────────

# Prometheus UI তে (http://YOUR_IP:9090) এগুলো try করো:

# --- Server Metrics ---
# CPU usage %:
# 100 - (avg by(instance)(rate(node_cpu_seconds_total{mode="idle"}[5m])) * 100)

# RAM usage %:
# (1 - (node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)) * 100

# Disk usage %:
# (1 - (node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"})) * 100

# Network incoming (bytes/sec):
# rate(node_network_receive_bytes_total{device="eth0"}[5m])

# Network outgoing (bytes/sec):
# rate(node_network_transmit_bytes_total{device="eth0"}[5m])

# --- Django App Metrics ---
# Total HTTP requests per second:
# rate(django_http_requests_total_by_method_total[5m])

# HTTP 5xx errors per second:
# rate(django_http_responses_total_by_status_view_method_total{status=~"5.."}[5m])

# HTTP 4xx errors per second:
# rate(django_http_responses_total_by_status_view_method_total{status=~"4.."}[5m])

# P95 response time:
# histogram_quantile(0.95, rate(django_http_requests_latency_seconds_by_view_method_bucket[5m]))

# Database query rate:
# rate(django_db_execute_total[5m])

# ──────────────────────────────────────────────────────────────
# PART 14 — কাজের LogQL Queries (Grafana → Explore → Loki)
# ──────────────────────────────────────────────────────────────

# Django error logs:
# {job="django"} |= "ERROR"

# Django specific view errors:
# {job="django"} |= "ERROR" | pattern `<_> <_> <module> <_> <_> <message>`

# Nginx 5xx responses:
# {job="nginx", log_type="access"} | status=~"5.."

# Nginx 4xx responses last 1 hour:
# {job="nginx", log_type="access"} | status=~"4.."

# All critical errors across all services:
# {host="newsportal-server"} |= "ERROR" or |= "CRITICAL"

# Django login attempts:
# {job="django"} |= "login"

# ──────────────────────────────────────────────────────────────
# PART 15 — Troubleshooting
# ──────────────────────────────────────────────────────────────

# Service logs দেখো:
# sudo journalctl -u newsportal -f
# sudo journalctl -u prometheus -f
# sudo journalctl -u grafana-server -f
# sudo journalctl -u loki -f
# sudo journalctl -u promtail -f
# sudo journalctl -u alertmanager -f

# Config validate করো:
# promtool check config /etc/prometheus/prometheus.yml
# promtool check rules /etc/prometheus/alert_rules.yml
# /usr/local/bin/loki -config.file=/etc/loki/loki-config.yml -verify-config
# amtool check-config /etc/alertmanager/alertmanager.yml

# Prometheus targets দেখো:
# curl http://localhost:9090/api/v1/targets | python3 -m json.tool

# Django metrics manually check করো:
# curl http://localhost:8000/metrics | grep django_http

# Firewall status check:
# sudo ufw status verbose
