# Everything on Cloudflare: tunnel, DNS, Access, backup buckets and locks.
# One state per environment (tofu workspace new staging).
terraform {
  required_version = ">= 1.8"
  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.30"
    }
  }
  # State holds tokens, so it is encrypted. It is a local file: keep a copy
  # somewhere safe, or move it to a private remote backend once two people apply.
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

provider "cloudflare" {} # reads CLOUDFLARE_API_TOKEN

locals {
  ssh_host = "${var.name}-ssh.${var.domain}"
  api_host = "${var.name}-api.${var.domain}"
}

resource "cloudflare_zero_trust_tunnel_cloudflared" "server" {
  account_id = var.account_id
  name       = var.name
  config_src = "cloudflare"
}

data "cloudflare_zero_trust_tunnel_cloudflared_token" "server" {
  account_id = var.account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.server.id
}

resource "cloudflare_zero_trust_tunnel_cloudflared_config" "server" {
  account_id = var.account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.server.id
  config = {
    ingress = [
      { hostname = local.ssh_host, service = "ssh://localhost:22" },
      { hostname = local.api_host, service = "http://localhost:8000" },
      { service = "http_status:404" },
    ]
  }
}

# SSH: people by email, CI by service token.
resource "cloudflare_zero_trust_access_policy" "people" {
  account_id = var.account_id
  name       = "${var.name} people"
  decision   = "allow"
  include    = [for e in var.team_emails : { email = { email = e } }]
}

resource "cloudflare_zero_trust_access_service_token" "ci" {
  account_id = var.account_id
  name       = "${var.name} deploy"
}

resource "cloudflare_zero_trust_access_policy" "ci" {
  account_id = var.account_id
  name       = "${var.name} deploy"
  decision   = "non_identity"
  include    = [{ service_token = { token_id = cloudflare_zero_trust_access_service_token.ci.id } }]
}

resource "cloudflare_zero_trust_access_application" "ssh" {
  account_id           = var.account_id
  name                 = "${var.name} SSH"
  type                 = "self_hosted"
  domain               = local.ssh_host
  session_duration     = "24h"
  app_launcher_visible = false
  policies = [
    { id = cloudflare_zero_trust_access_policy.people.id, precedence = 1 },
    { id = cloudflare_zero_trust_access_policy.ci.id, precedence = 2 },
  ]
}

# Guarded hostnames get DNS only after Access exists. The API is public unless
# api_public = false (staging): then only the team can reach it.
resource "cloudflare_zero_trust_access_application" "api" {
  count      = var.api_public ? 0 : 1
  account_id = var.account_id
  name       = "${var.name} API"
  type       = "self_hosted"
  domain     = local.api_host
  policies   = [{ id = cloudflare_zero_trust_access_policy.people.id, precedence = 1 }]
}

resource "cloudflare_dns_record" "tunnel" {
  for_each = toset([local.ssh_host, local.api_host])
  zone_id  = var.zone_id
  name     = each.value
  type     = "CNAME"
  content  = "${cloudflare_zero_trust_tunnel_cloudflared.server.id}.cfargotunnel.com"
  proxied  = true
  ttl      = 1
  depends_on = [
    cloudflare_zero_trust_access_application.ssh,
    cloudflare_zero_trust_access_application.api,
  ]
}

# pgBackRest rewrites and expires its own files, so this bucket can't be locked.
resource "cloudflare_r2_bucket" "backups" {
  account_id = var.account_id
  name       = "${var.name}-backups"
}

# The vault only ever gets new dated files: locked 30 days, deleted after 35.
resource "cloudflare_r2_bucket" "vault" {
  account_id = var.account_id
  name       = "${var.name}-vault"
}

resource "cloudflare_r2_bucket_lock" "vault" {
  account_id  = var.account_id
  bucket_name = cloudflare_r2_bucket.vault.name
  rules = [{
    id        = "keep-30-days"
    enabled   = true
    prefix    = ""
    condition = { type = "Age", max_age_seconds = 30 * 86400 }
  }]
}

resource "cloudflare_r2_bucket_lifecycle" "vault" {
  account_id  = var.account_id
  bucket_name = cloudflare_r2_bucket.vault.name
  rules = [{
    id         = "delete-after-35-days"
    enabled    = true
    conditions = { prefix = "" }
    delete_objects_transition = {
      condition = { type = "Age", max_age = 35 * 86400 }
    }
  }]
}

output "tunnel_token" {
  value     = data.cloudflare_zero_trust_tunnel_cloudflared_token.server.token
  sensitive = true
}
output "ssh_host" { value = local.ssh_host }
output "api_host" { value = local.api_host }
output "ci_client_id" { value = cloudflare_zero_trust_access_service_token.ci.client_id }
output "ci_client_secret" {
  value     = cloudflare_zero_trust_access_service_token.ci.client_secret
  sensitive = true
}
