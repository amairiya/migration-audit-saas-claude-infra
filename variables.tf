variable "aws_region"      { default = "ca-central-1" }
variable "project_name"    { default = "nimbusscan" }
variable "my_ip"           { description = "Votre IP publique ex: 1.2.3.4/32" }
variable "ssh_public_key"  { description = "Contenu de votre cle SSH publique" }
variable "github_repo"     { default = "git@github.com:amairiya/migration-audit-saas-claude.git" }
