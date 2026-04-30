# NimbusScan — Terraform Phase 1 (Demo, sans domaine)

Déploiement du stack NimbusScan complet sur une seule EC2 AWS, accessible par IP publique statique.  
Aucun domaine requis. Aucun TLS. Accès HTTP direct.

---

## Architecture déployée

```
Internet
    │ :80 (HTTP)
    ▼
Elastic IP (statique)
    │
    ▼
EC2 c6a.xlarge — 4 vCPU / 8 GB RAM
Ubuntu 24.04 · EBS gp3 60 GB (données)
    │
    ├── nginx (host)  :80 → reverse proxy
    │       ├── /        → frontend :3000
    │       └── /auth/   → keycloak :8080
    │
    └── Docker Compose (scanner_net)
            ├── frontend   (nginx :80)
            ├── api        (FastAPI :8000)
            ├── worker     (Prowler, Docker-in-Docker)
            ├── keycloak   (:8080 — votre IP seulement)
            ├── postgres   (:5432 — interne)
            ├── keycloak-db(:5432 — interne)
            ├── redis      (:6379 — interne)
            └── minio      (:9000 — interne)

Security Group:
    :80    → 0.0.0.0/0        (app publique)
    :22    → votre IP/32      (SSH)
    :8080  → votre IP/32      (Keycloak admin)

S3 nimbusscan-logs-XXXX     → logs containers quotidiens (30 jours)
S3 nimbusscan-backups-XXXX  → dump PostgreSQL quotidien  (90 jours)
IAM Role EC2                → S3 write only (principe moindre privilège)
```

**Coût estimé :** ~$122 USD/mois (ca-central-1)

| Ressource | Prix/mois |
|---|---|
| EC2 c6a.xlarge | ~$110 |
| EBS gp3 60 GB | ~$6 |
| S3 logs + backups | ~$2 |
| Elastic IP | ~$4 |

---

## Fichiers du projet

```
nimbusscan-nodom/
├── main.tf            # Toutes les ressources AWS (EC2, SG, EIP, S3, IAM)
├── variables.tf       # Déclaration des variables
├── outputs.tf         # IP, URLs, SSH command affichés après apply
├── terraform.tfvars   # VOS valeurs (my_ip + ssh_public_key)
├── user_data.sh       # Script bootstrap EC2 (docker, nginx, clone, crons)
├── deploy.ps1         # Script PowerShell tout-en-un
└── README.md          # Ce fichier
```

---

## Prérequis

### 1. Terraform
```powershell
winget install HashiCorp.Terraform
# Vérifier
terraform version   # doit afficher >= 1.6
```

### 2. AWS CLI
```powershell
winget install Amazon.AWSCLI
# Redémarrer PowerShell, puis configurer
aws configure
```

Saisir :
```
AWS Access Key ID     : [votre access key IAM]
AWS Secret Access Key : [votre secret key IAM]
Default region name   : ca-central-1
Default output format : json
```

Vérifier :
```powershell
aws sts get-caller-identity
# Doit retourner votre Account ID et ARN
```

---

## Étape 1 — Clé SSH pour accès EC2

```powershell
# Générer la clé (une seule fois)
ssh-keygen -t ed25519 -C "nimbusscan-demo" -f "$env:USERPROFILE\.ssh\nimbusscan_demo"

# Afficher la clé publique → à coller dans terraform.tfvars
Get-Content "$env:USERPROFILE\.ssh\nimbusscan_demo.pub"
```

La clé publique ressemble à :
```
ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA... nimbusscan-demo
```

---

## Étape 2 — Remplir terraform.tfvars

Ouvrir `terraform.tfvars` et remplacer les 2 valeurs :

```hcl
# Votre IP publique actuelle
# Obtenir dans PowerShell : (Invoke-RestMethod ifconfig.me/ip) + "/32"
my_ip = "X.X.X.X/32"

# Contenu complet de nimbusscan_demo.pub (toute la ligne)
ssh_public_key = "ssh-ed25519 AAAA... nimbusscan-demo"
```

---

## Étape 3 — (Optionnel mais recommandé) Secrets dans AWS SSM

Les secrets sont récupérés automatiquement par l'EC2 au démarrage via SSM Parameter Store.  
Sans eux, SMTP et le clone GitHub devront être configurés manuellement sur l'EC2.

### Clé deploy GitHub (repo privé)

```powershell
# 1. Générer une clé dédiée au déploiement
ssh-keygen -t ed25519 -C "nimbusscan-github-deploy" `
  -f "$env:USERPROFILE\.ssh\github_deploy_key" -N ""

# 2. Afficher la clé publique
Get-Content "$env:USERPROFILE\.ssh\github_deploy_key.pub"
```

Ajouter cette clé publique dans GitHub :  
`https://github.com/amairiya/migration-audit-saas-claude` → **Settings** → **Deploy keys** → **Add deploy key** (Read-only)

```powershell
# 3. Stocker la clé PRIVÉE dans SSM
aws ssm put-parameter `
  --name "/nimbusscan/github-deploy-key" `
  --value (Get-Content "$env:USERPROFILE\.ssh\github_deploy_key" -Raw) `
  --type SecureString `
  --region ca-central-1
```

### SMTP (pour emails MFA + notifications)

```powershell
aws ssm put-parameter `
  --name "/nimbusscan/smtp-user" `
  --value "votre@gmail.com" `
  --type SecureString `
  --region ca-central-1

# App Password Gmail : Google Account → Sécurité → Mots de passe d'application
aws ssm put-parameter `
  --name "/nimbusscan/smtp-password" `
  --value "xxxx-xxxx-xxxx-xxxx" `
  --type SecureString `
  --region ca-central-1

aws ssm put-parameter `
  --name "/nimbusscan/smtp-from" `
  --value "noreply@nimbusscan.io" `
  --type String `
  --region ca-central-1
```

---

## Étape 4 — Déployer

```powershell
# Autoriser les scripts PS (une seule fois)
Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser

cd C:\chemin\vers\nimbusscan-nodom

# Vérifier le plan sans déployer
.\deploy.ps1 -PlanOnly

# Déploiement complet (~3 min pour Terraform, ~10 min pour bootstrap EC2)
.\deploy.ps1
```

Le script vérifie automatiquement :
- Terraform et AWS CLI installés
- AWS configuré et accessible
- `terraform.tfvars` correctement rempli
- Paramètres SSM présents (avertissement si manquants)
- Votre IP publique actuelle vs celle dans tfvars

---

## Étape 5 — Vérifier le déploiement

Après `terraform apply`, noter l'**Elastic IP** affiché dans les outputs.

```powershell
# Se connecter à l'EC2
$ip = terraform output -raw public_ip
ssh -i "$env:USERPROFILE\.ssh\nimbusscan_demo" ubuntu@$ip

# Sur l'EC2 — suivre le bootstrap (10 min environ)
sudo tail -f /var/log/nimbusscan-init.log

# Vérifier que tous les containers sont up
sudo -u ubuntu docker compose \
  -f /opt/nimbusscan/docker-compose.yml \
  -f /opt/nimbusscan/docker-compose.override.yml \
  ps
```

Tous les containers doivent être en état `running`.

---

## Accès à l'application

| URL | Description |
|---|---|
| `http://<IP>` | Application NimbusScan |
| `http://<IP>:8080/admin` | Keycloak Admin Console (votre IP seulement) |
| `http://<IP>/auth/realms/cloudscanner` | Endpoint OIDC Keycloak |

> Keycloak admin n'est accessible que depuis l'IP définie dans `my_ip`.  
> Pour changer votre IP : `terraform apply` avec la nouvelle valeur.

---

## Logs et backups S3

### Structure des logs containers

Exportés chaque nuit à 01h00 UTC :

```
s3://nimbusscan-logs-XXXX/
  containers/
    2026/04/29/
      ip-10-0-x-x/
        nimbusscan-api-1.log.gz
        nimbusscan-worker-1.log.gz
        nimbusscan-keycloak-1.log.gz
        nimbusscan-postgres-1.log.gz
        nimbusscan-frontend-1.log.gz
        nimbusscan-redis-1.log.gz
        nimbusscan-minio-1.log.gz
```

Rétention automatique : **30 jours**.

### Backups PostgreSQL

Exportés chaque nuit à 02h00 UTC :

```
s3://nimbusscan-backups-XXXX/
  postgres/
    scanner-20260429-0200.sql.gz    (base applicative)
    keycloak-20260429-0200.sql.gz   (base Keycloak / users)
```

Rétention automatique : **90 jours**.

### Consulter les logs manuellement

```powershell
# Lister les logs du jour
aws s3 ls s3://$(terraform output -raw s3_logs)/containers/ --recursive

# Télécharger et lire un log
aws s3 cp s3://$(terraform output -raw s3_logs)/containers/2026/04/29/ip-x/nimbusscan-worker-1.log.gz .
gzip -d nimbusscan-worker-1.log.gz
```

---

## Opérations courantes

### Arrêter l'EC2 (économiser ~$110/mois quand non utilisé)

```powershell
# Arrêter (l'EIP reste réservé — $4/mois)
aws ec2 stop-instances `
  --instance-ids $(terraform output -raw instance_id) `
  --region ca-central-1

# Redémarrer
aws ec2 start-instances `
  --instance-ids $(terraform output -raw instance_id) `
  --region ca-central-1
```

### Mettre à jour le code (pull depuis GitHub)

```powershell
$ip = terraform output -raw public_ip
ssh -i "$env:USERPROFILE\.ssh\nimbusscan_demo" ubuntu@$ip

# Sur l'EC2
cd /opt/nimbusscan
git pull
sudo -u ubuntu docker compose \
  -f docker-compose.yml \
  -f docker-compose.override.yml \
  up -d --build
```

### Changer votre IP (si votre IP change)

```powershell
# Mettre à jour my_ip dans terraform.tfvars, puis
terraform apply
```

### Voir les logs en direct d'un container

```powershell
ssh -i "$env:USERPROFILE\.ssh\nimbusscan_demo" ubuntu@$(terraform output -raw public_ip)
# Sur l'EC2
docker logs nimbusscan-worker-1 -f --tail 50
docker logs nimbusscan-api-1    -f --tail 50
```

### Restaurer un backup PostgreSQL

```powershell
# Sur l'EC2
aws s3 cp s3://<BUCKET>/postgres/scanner-20260429-0200.sql.gz .
gzip -d scanner-20260429-0200.sql.gz
docker exec -i nimbusscan-postgres-1 \
  psql -U scanner scanner < scanner-20260429-0200.sql
```

---

## Destruction complète

```powershell
.\deploy.ps1 -Destroy
# Taper "destroy" pour confirmer
```

Supprime : EC2, EBS, EIP, SG, IAM Role, S3 buckets (et toutes les données).

---

## Dépannage

### Bootstrap lent ou incomplet

```bash
# Sur l'EC2
sudo cat /var/log/nimbusscan-init.log
sudo journalctl -u cloud-final -f
```

### Git clone échoué (deploy key manquante)

```bash
# Sur l'EC2 — cloner manuellement
cd /opt
sudo git clone git@github.com:amairiya/migration-audit-saas-claude.git nimbusscan
sudo chown -R ubuntu:ubuntu nimbusscan
cd nimbusscan
sudo -u ubuntu docker compose \
  -f docker-compose.yml \
  -f docker-compose.override.yml \
  up -d --build
```

### Container en erreur

```bash
docker compose -f docker-compose.yml -f docker-compose.override.yml logs <service>
# Exemple
docker compose logs worker --tail 50
docker compose logs keycloak --tail 50
```

### Port 8080 inaccessible

Vérifier que votre IP correspond à `my_ip` dans tfvars.  
Votre IP change ? Mettre à jour et relancer `terraform apply`.

### Espace disque insuffisant

```bash
df -h /data
docker system prune -f   # nettoyer images/volumes non utilisés
```

---

## Variables disponibles

| Variable | Défaut | Description |
|---|---|---|
| `aws_region` | `ca-central-1` | Région AWS |
| `project_name` | `nimbusscan` | Préfixe des ressources |
| `my_ip` | — | Votre IP publique `x.x.x.x/32` |
| `ssh_public_key` | — | Contenu de votre clé publique SSH |
| `github_repo` | repo privé | URL SSH du repo GitHub |

---

## Migration vers Phase 2 (avec domaine + TLS)

Quand vous aurez un domaine :

1. Pointer le DNS A record vers l'Elastic IP
2. Activer `create_dns = true` dans tfvars (optionnel — Route53)
3. Sur l'EC2 : `sudo certbot --nginx -d nimbusscan.io`
4. Mettre à jour `KC_HOSTNAME_URL` dans `/opt/nimbusscan/.env`
5. `docker compose restart keycloak`

Le reste de l'infrastructure ne change pas.
