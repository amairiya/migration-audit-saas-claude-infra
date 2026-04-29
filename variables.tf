###############################################################################
# variables.tf — NimbusScan EC2 Phase 1
###############################################################################

variable "aws_region" {
  description = "Région AWS de déploiement"
  type        = string
  default     = "ca-central-1" # Canada — bonne latence Québec, données au Canada
}

variable "environment" {
  description = "Environnement (test / staging / prod)"
  type        = string
  default     = "test"

  validation {
    condition     = contains(["test", "staging", "prod"], var.environment)
    error_message = "Valeurs acceptées : test, staging, prod."
  }
}

variable "owner_email" {
  description = "Email du responsable (pour les tags AWS)"
  type        = string
  default     = "devops@nimbusscan.io"
}

variable "vpc_id" {
  description = "ID du VPC cible. Laisser vide pour utiliser le VPC par défaut."
  type        = string
  default     = ""
}

# ── Instance EC2 ──────────────────────────────────────────────────────────────

variable "instance_type" {
  description = <<-EOT
    Type d'instance EC2.
    Recommandé pour 2 scans Prowler concurrents :
      t3a.xlarge  → 4 vCPU / 16 GB  (optimal, ~0.15 $/h)
      t3a.2xlarge → 8 vCPU / 32 GB  (si >2 scans simultanés)
  EOT
  type    = string
  default = "t3a.xlarge"
}

variable "root_volume_size_gb" {
  description = "Taille du volume EBS racine en GB (OS + Docker images + data)"
  type        = number
  default     = 80

  validation {
    condition     = var.root_volume_size_gb >= 60
    error_message = "Minimum 60 GB requis pour Docker images + données."
  }
}

variable "key_pair_name" {
  description = <<-EOT
    Nom de la key pair EC2 existante pour SSH.
    Si vide, une nouvelle clé RSA est générée et sauvegardée localement.
  EOT
  type    = string
  default = ""
}

# ── Réseau / accès ────────────────────────────────────────────────────────────

variable "allowed_ssh_cidrs" {
  description = "CIDRs autorisés pour SSH (port 22). Utiliser votre IP /32 en production."
  type        = list(string)
  default     = ["0.0.0.0/0"] # À restreindre en prod !
}

variable "allowed_app_cidrs" {
  description = "CIDRs autorisés pour l'application (ports 80/443/3000)"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "allowed_keycloak_cidrs" {
  description = "CIDRs autorisés pour Keycloak admin (port 8080)"
  type        = list(string)
  default     = ["0.0.0.0/0"] # À restreindre à votre IP en prod
}

# ── NimbusScan Application ────────────────────────────────────────────────────

variable "app_domain" {
  description = "Domaine public de l'application (ex: app.nimbusscan.io). Laissez vide pour utiliser l'IP."
  type        = string
  default     = ""
}

variable "keycloak_admin_password" {
  description = "Mot de passe admin Keycloak"
  type        = string
  sensitive   = true
  default     = "NimbusScan2025!Admin"
}

variable "postgres_password" {
  description = "Mot de passe PostgreSQL"
  type        = string
  sensitive   = true
  default     = "NimbusScan2025!DB"
}

variable "minio_root_password" {
  description = "Mot de passe MinIO root"
  type        = string
  sensitive   = true
  default     = "NimbusScan2025!Minio"
}

variable "stripe_secret_key" {
  description = "Clé secrète Stripe (laisser vide si non utilisé)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "smtp_host" {
  description = "Serveur SMTP pour les emails Keycloak"
  type        = string
  default     = "smtp.gmail.com"
}

variable "smtp_port" {
  description = "Port SMTP"
  type        = number
  default     = 587
}

variable "smtp_from" {
  description = "Email expéditeur"
  type        = string
  default     = "noreply@nimbusscan.io"
}

variable "smtp_user" {
  description = "Utilisateur SMTP"
  type        = string
  default     = ""
}

variable "smtp_password" {
  description = "Mot de passe SMTP"
  type        = string
  sensitive   = true
  default     = ""
}

# ── S3 Logs ───────────────────────────────────────────────────────────────────

variable "log_retention_days" {
  description = "Nombre de jours de rétention des logs dans S3 avant archivage Glacier"
  type        = number
  default     = 90
}

variable "log_glacier_days" {
  description = "Nombre de jours avant transition vers Glacier Instant Retrieval"
  type        = number
  default     = 365
}

variable "log_cron_schedule" {
  description = "Cron systemd pour l'export des logs vers S3 (format systemd OnCalendar)"
  type        = string
  default     = "*-*-* 23:55:00" # Tous les jours à 23h55
}

# ── GitHub (repo source NimbusScan) ──────────────────────────────────────────

variable "github_repo_url" {
  description = "URL du repo GitHub privé NimbusScan (HTTPS)"
  type        = string
  default     = "https://github.com/amairiya/migration-audit-saas-claude.git"
}

variable "github_token" {
  description = <<-EOT
    GitHub Personal Access Token (PAT) pour cloner le repo privé.
    Permissions minimales requises : repo (read)
    Créer sur : https://github.com/settings/tokens/new
    Ce token est injecté dans user-data et JAMAIS loggué.
  EOT
  type      = string
  sensitive = true
}

variable "github_branch" {
  description = "Branche Git à cloner"
  type        = string
  default     = "main"
}

variable "app_deploy_dir" {
  description = "Répertoire de déploiement sur l'instance EC2"
  type        = string
  default     = "/opt/nimbusscan"
}
