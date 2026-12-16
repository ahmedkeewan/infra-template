# Alerts and dashboard in Grafana Cloud. Separate from ../tofu so each applies
# with its own credentials: export GRAFANA_URL, GRAFANA_AUTH (service account
# token, Editor plus alerting write) and TF_VAR_state_passphrase.
terraform {
  required_version = ">= 1.8"
  required_providers {
    grafana = {
      source  = "grafana/grafana"
      version = "~> 5.3"
    }
  }
  encryption {
    key_provider "pbkdf2" "main" {
      passphrase = var.state_passphrase
    }
    method "aes_gcm" "main" {
      keys = key_provider.pbkdf2.main
    }
    state {
      method   = method.aes_gcm.main
      enforced = true
    }
    plan {
      method   = method.aes_gcm.main
      enforced = true
    }
  }
}

provider "grafana" {}

variable "state_passphrase" {
  type      = string
  sensitive = true
}
variable "server_name" {
  type        = string
  description = "Same value as SERVER_NAME in grafana.env"
}
variable "discord_webhook" {
  type      = string
  sensitive = true
}
variable "prometheus_uid" {
  type    = string
  default = "grafanacloud-prom"
}
variable "loki_uid" {
  type    = string
  default = "grafanacloud-logs"
}

locals {
  i    = "instance=\"${var.server_name}\""
  core = "app-(api|worker|postgres|qdrant)-1"
  logs = "host=\"${var.server_name}\",container"

  # name => query, fires when gt/lt the value for that long.
  alerts = {
    "CPU above 85%"                       = { q = "100 * (1 - avg(rate(node_cpu_seconds_total{${local.i},mode=\"idle\"}[5m])))", op = "gt", v = 85, for = "10m" }
    "Memory above 85%"                    = { q = "100 * (1 - node_memory_MemAvailable_bytes{${local.i}} / node_memory_MemTotal_bytes{${local.i}})", op = "gt", v = 85, for = "5m" }
    "Swap above 60%"                      = { q = "100 * (1 - node_memory_SwapFree_bytes{${local.i}} / node_memory_SwapTotal_bytes{${local.i}})", op = "gt", v = 60, for = "15m" }
    "Disk above 80%"                      = { q = "max(100 * (1 - node_filesystem_avail_bytes{${local.i},mountpoint=~\"/|/srv\"} / node_filesystem_size_bytes{${local.i},mountpoint=~\"/|/srv\"}))", op = "gt", v = 80, for = "10m" }
    "Server silent"                       = { q = "count(node_uname_info{${local.i}}) or vector(0)", op = "lt", v = 1, for = "5m" }
    "Container memory above 90% of limit" = { q = "100 * container_memory_working_set_bytes{${local.i},name=~\"app-.*\"} / (container_spec_memory_limit_bytes{${local.i},name=~\"app-.*\"} > 0)", op = "gt", v = 90, for = "10m" }
    "Core container not running"          = { q = "count(container_last_seen{${local.i},name=~\"${local.core}\"}) or vector(0)", op = "lt", v = 4, for = "5m" }
    "Alloy cannot see new containers"     = { q = "sum(count_over_time({${local.logs}=\"app-alloy-1\"} |= \"Failed to create existing container\" [10m])) or vector(0)", op = "gt", v = 2, for = "0s", loki = true }
    # EDIT the pattern to match your access log.
    "API 5xx errors (5+ in 15 min)" = { q = "sum(count_over_time({${local.logs}=\"app-api-1\"} |~ \"HTTP/1.1\\\" 5[0-9][0-9]\" [15m])) or vector(0)", op = "gt", v = 4, for = "1m", loki = true }
    "Postgres connections above 80" = { q = "sum(pg_stat_activity_count{${local.i}})", op = "gt", v = 80, for = "5m" }
    "Postgres not answering"        = { q = "pg_up{${local.i}}", op = "lt", v = 1, for = "3m" }
    "Qdrant not answering"          = { q = "up{${local.i},job=\"qdrant\"}", op = "lt", v = 1, for = "3m" }
  }

  panels = {
    "CPU %"                  = local.alerts["CPU above 85%"].q
    "Memory %"               = local.alerts["Memory above 85%"].q
    "Disk %"                 = local.alerts["Disk above 80%"].q
    "Swap %"                 = local.alerts["Swap above 60%"].q
    "Container memory bytes" = "container_memory_working_set_bytes{${local.i},name=~\"app-.*\"}"
    "Postgres connections"   = local.alerts["Postgres connections above 80"].q
  }
}

resource "grafana_folder" "server" {
  title = var.server_name
}

resource "grafana_contact_point" "discord" {
  name = "${var.server_name}-discord"
  discord {
    url = var.discord_webhook
  }
}

resource "grafana_rule_group" "server" {
  name             = var.server_name
  folder_uid       = grafana_folder.server.uid
  interval_seconds = 60

  dynamic "rule" {
    for_each = local.alerts
    content {
      name      = rule.key
      for       = rule.value.for
      condition = "B"
      # No data means the metric is gone; "Server silent" covers a dead server.
      no_data_state  = "OK"
      exec_err_state = "Error"
      notification_settings {
        contact_point = grafana_contact_point.discord.name
      }
      data {
        ref_id         = "A"
        datasource_uid = try(rule.value.loki, false) ? var.loki_uid : var.prometheus_uid
        relative_time_range {
          from = 900
          to   = 0
        }
        model = jsonencode({ refId = "A", expr = rule.value.q, instant = true, queryType = "instant" })
      }
      data {
        ref_id         = "B"
        datasource_uid = "__expr__"
        relative_time_range {
          from = 0
          to   = 0
        }
        model = jsonencode({
          refId      = "B"
          type       = "threshold"
          expression = "A"
          conditions = [{ evaluator = { type = rule.value.op, params = [rule.value.v] } }]
        })
      }
    }
  }
}

resource "grafana_dashboard" "server" {
  folder = grafana_folder.server.uid
  config_json = jsonencode({
    title = var.server_name
    time  = { from = "now-24h", to = "now" }
    panels = concat(
      [for n, title in keys(local.panels) : {
        id         = n + 1
        title      = title
        type       = "timeseries"
        datasource = { type = "prometheus", uid = var.prometheus_uid }
        gridPos    = { x = (n % 2) * 12, y = floor(n / 2) * 8, w = 12, h = 8 }
        targets    = [{ refId = "A", expr = local.panels[title] }]
      }],
      [{
        id         = 100
        title      = "Container logs"
        type       = "logs"
        datasource = { type = "loki", uid = var.loki_uid }
        gridPos    = { x = 0, y = 24, w = 24, h = 12 }
        targets    = [{ refId = "A", expr = "{host=\"${var.server_name}\"}" }]
      }],
    )
  })
}
