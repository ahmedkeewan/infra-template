variable "account_id" { type = string }
variable "zone_id" { type = string }
variable "domain" { type = string }
variable "name" {
  type        = string
  description = "Prefix for everything, e.g. acme-prod"
}
variable "team_emails" { type = set(string) }
variable "api_public" {
  type    = bool
  default = true
}
variable "state_passphrase" {
  type        = string
  sensitive   = true
  description = "At least 16 characters; keep it in the password manager."
}
