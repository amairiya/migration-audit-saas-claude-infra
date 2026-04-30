aws_region    = "ca-central-1"
project_name  = "nimbusscan"
github_repo   = "git@github.com:amairiya/migration-audit-saas-claude.git"

# Remplir ces 2 valeurs avant de lancer deploy.ps1 :

# 1. Votre IP publique — dans PowerShell : (Invoke-RestMethod ifconfig.me) + "/32"
my_ip = "142.189.249.15/32"

# 2. Contenu de votre cle SSH publique
#    Generer : ssh-keygen -t ed25519 -C "nimbusscan" -f "$env:USERPROFILE\.ssh\nimbusscan_demo"
#    Lire    : Get-Content "$env:USERPROFILE\.ssh\nimbusscan_demo.pub"
ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKZ7P9G0Rk/fTk/j2LzwTQg7X8DOMVfZsp1nm4fTTrDJ nimbusscan-demo"
# SHA256:B2hB3en9Zdk2Dwwn16cso7luI+xSzoLTpmDgf25HIWE
