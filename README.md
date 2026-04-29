# NimbusScan — Infrastructure EC2 Phase 1

## Décision architecturale

| Critère | Valeur |
|---------|--------|
| Instance | **t3a.xlarge** (4 vCPU / 16 GB) |
| OS | Ubuntu 24.04 LTS |
| Stockage | 80 GB EBS gp3 (3000 IOPS / 125 MB/s) |
| IP | Elastic IP statique (EIP) |
| Région | ca-central-1 (Canada) |
| Source code | GitHub privé — cloné au boot via PAT |
| Coût estimé | ~150-165 $/mois On-Demand |

### Pourquoi t3a.xlarge ?

```
Services base (idle) :   ~2.6 GB RAM  /  2.0 vCPU
Prowler x2 concurrent :  ~3.0 GB RAM  /  2.0 vCPU
OS + Docker daemon :     ~1.0 GB RAM  /  0.5 vCPU
Swap buffer :            ~0.9 GB RAM
────────────────────────────────────────────────────
TOTAL requis :           ~7.5 GB RAM  /  4.5 vCPU

t3a.xlarge = 16 GB / 4 vCPU + CPU Unlimited burst ✓
```

---

## Prérequis

```bash
terraform -version   # >= 1.6
aws configure        # AWS CLI configuré
aws sts get-caller-identity

# Droits IAM requis :
# EC2, S3, IAM, VPC, CloudWatch, SSM, SecretsManager
```

### Créer un GitHub PAT (Personal Access Token)

1. Aller sur : https://github.com/settings/tokens/new
2. Note : `NimbusScan EC2 Deploy`
3. Expiration : 90 jours (ou selon votre politique)
4. Scopes : cocher **`repo`** (lecture seule suffit)
5. Copier le token `ghp_...`

---

## Déploiement

```bash
# 1. Configurer
cp terraform.tfvars.example terraform.tfvars
vim terraform.tfvars
# → Remplir : github_token, mots de passe

# 2. Déployer
terraform init
terraform plan -out=tfplan
terraform apply tfplan

# 3. Outputs importants
terraform output elastic_ip
terraform output ssh_command
terraform output frontend_url
```

---

## Après le déploiement

```bash
# Surveiller le bootstrap (~5-8 minutes)
ssh -i nimbusscan-key.pem ubuntu@<EIP> \
    'tail -f /var/log/nimbusscan-bootstrap.log'

# Le stack démarre automatiquement via systemd
# Vérifier :
ssh -i nimbusscan-key.pem ubuntu@<EIP> 'nimbusscan status'
```

---

## Flux de déploiement (user-data)

```
EC2 boot
   │
   ├─ 1. apt update + Docker install
   ├─ 2. Swap 4GB activé
   ├─ 3. git clone (PAT) → /opt/nimbusscan
   │      └── Votre repo GitHub privé
   │          ├── docker-compose.yml
   │          ├── api/
   │          ├── worker/
   │          ├── frontend/
   │          └── keycloak/
   ├─ 4. Génération .env (variables Terraform)
   ├─ 5. docker compose build (api, worker, frontend)
   ├─ 6. docker compose up -d
   ├─ 7. systemd timer S3 activé (23h55 UTC)
   └─ 8. SSM bootstrap status → "completed"
```

---

## Mettre à jour le code (après un push GitHub)

```bash
# Option 1 : depuis SSH
ssh ubuntu@<EIP> 'nimbusscan update'

# Option 2 : via SSM (sans SSH)
aws ssm start-session --target <instance-id> --region ca-central-1
# → nimbusscan update

# Ce que fait nimbusscan update :
# 1. git pull origin main
# 2. docker compose pull (nouvelles images)
# 3. docker compose up -d --remove-orphans
```

---

## Logs S3 — Hiérarchie quotidienne

```
s3://nimbusscan-test-logs-XXXX/
└── logs/
    └── 2025/
        └── 04/
            └── 29/
                └── 23/
                    ├── _index.txt
                    ├── _system/snapshot-*.json
                    ├── _compose/all-services-*.log.gz
                    ├── nimbusscan-api/
                    │   └── container-2025-04-29_23-55-00.log.gz
                    ├── nimbusscan-worker/
                    │   └── container-*.log.gz
                    ├── nimbusscan-keycloak/
                    │   └── container-*.log.gz
                    └── ...
```

```bash
# Commandes S3
aws s3 ls s3://<BUCKET>/logs/$(date +%Y/%m/%d)/ --recursive
aws s3 cp s3://<BUCKET>/logs/.../container.log.gz - | gunzip | less

# Export immédiat
nimbusscan ship
```

---

## URLs d'accès

```
Frontend  → http://<EIP>:3000
Keycloak  → http://<EIP>:8080/admin
           Login : admin / <keycloak_admin_password>
```

---

## Commandes nimbusscan

```bash
nimbusscan start     # Démarrer
nimbusscan stop      # Arrêter
nimbusscan status    # Etat conteneurs
nimbusscan logs api  # Logs d'un service
nimbusscan stats     # CPU/RAM
nimbusscan scans     # Scans Prowler actifs
nimbusscan ship      # Export logs → S3
nimbusscan update    # git pull + redémarrage
nimbusscan git       # Status git du repo
```

---

## Destruction

```bash
terraform destroy
# ATTENTION : supprime instance, EIP, bucket S3 et tous les logs
```

## Décision architecturale

| Critère | Valeur |
|---------|--------|
| Instance | **t3a.xlarge** (4 vCPU / 16 GB) |
| OS | Ubuntu 24.04 LTS |
| Stockage | 80 GB EBS gp3 (3000 IOPS / 125 MB/s) |
| IP | Elastic IP statique (EIP) |
| Région | ca-central-1 (Canada, PIPEDA) |
| Coût estimé | ~150-165 $/mois On-Demand |

### Pourquoi t3a.xlarge ?

```
Services base (idle) :   ~2.6 GB RAM  /  2.0 vCPU
Prowler x2 concurrent :  ~3.0 GB RAM  /  2.0 vCPU
OS + Docker daemon :     ~1.0 GB RAM  /  0.5 vCPU
Swap buffer :            ~0.9 GB RAM
────────────────────────────────────────────────────
TOTAL requis :           ~7.5 GB RAM  /  4.5 vCPU

t3a.xlarge = 16 GB / 4 vCPU + CPU Unlimited burst ✓
```

---

## Prérequis

```bash
# Terraform >= 1.6
terraform -version

# AWS CLI configuré
aws configure
aws sts get-caller-identity

# Accès AWS avec les droits :
# EC2, S3, IAM, VPC, CloudWatch, SSM
```

---

## Déploiement rapide

```bash
# 1. Cloner et configurer
git clone <votre-repo>
cd nimbusscan-infra

cp terraform.tfvars.example terraform.tfvars
vim terraform.tfvars   # Remplir les mots de passe

# 2. Initialiser Terraform
terraform init

# 3. Vérifier le plan
terraform plan -out=tfplan

# 4. Déployer
terraform apply tfplan

# 5. Récupérer les outputs
terraform output
```

---

## Après le déploiement

```bash
# L'instance bootstrap pendant ~5-8 minutes
# Surveiller le cloud-init :
ssh -i nimbusscan-key.pem ubuntu@<EIP> \
    'tail -f /var/log/nimbusscan-bootstrap.log'

# Quand le bootstrap est terminé, démarrer le stack :
ssh -i nimbusscan-key.pem ubuntu@<EIP> \
    'cd /opt/nimbusscan && nimbusscan start'

# Vérifier les services
ssh -i nimbusscan-key.pem ubuntu@<EIP> 'nimbusscan status'
```

---

## URLs d'accès

```
Frontend    → http://<EIP>:3000
Keycloak    → http://<EIP>:8080/admin
             Login : admin / <keycloak_admin_password>
```

---

## Logs S3 — Hiérarchie quotidienne

```
s3://nimbusscan-test-logs-XXXX/
└── logs/
    └── 2025/
        └── 04/
            └── 29/
                └── 23/                         ← Heure UTC
                    ├── _index.txt              ← Index de session
                    ├── _system/
                    │   └── snapshot-*.json     ← État système
                    ├── _compose/
                    │   └── all-services-*.log.gz ← Logs compose global
                    ├── nimbusscan-api/
                    │   └── container-*.log.gz
                    ├── nimbusscan-worker/
                    │   └── container-*.log.gz
                    ├── nimbusscan-keycloak/
                    │   └── container-*.log.gz
                    ├── nimbusscan-postgres/
                    │   └── container-*.log.gz
                    └── ...
```

### Commandes utiles S3

```bash
# Lister les logs du jour
aws s3 ls s3://<BUCKET>/logs/$(date +%Y/%m/%d)/ --recursive

# Télécharger les logs worker d'aujourd'hui
aws s3 cp \
    s3://<BUCKET>/logs/$(date +%Y/%m/%d)/23/nimbusscan-worker/ \
    ./worker-logs/ --recursive

# Lire un log gzip directement
aws s3 cp s3://<BUCKET>/logs/.../container.log.gz - | gunzip | less

# Exporter manuellement maintenant
ssh ubuntu@<EIP> 'nimbusscan ship'
```

---

## Commandes de gestion

```bash
# Sur l'instance (via SSH ou SSM)
nimbusscan start      # Démarrer tous les services
nimbusscan stop       # Arrêter
nimbusscan restart    # Redémarrer
nimbusscan status     # État des conteneurs
nimbusscan logs api   # Logs d'un service spécifique
nimbusscan stats      # CPU/RAM par conteneur
nimbusscan scans      # Scans Prowler actifs
nimbusscan ship       # Export immédiat logs → S3

# Accès sans SSH (SSM Session Manager)
aws ssm start-session --target <instance-id> --region ca-central-1
```

---

## Timer S3 automatique

Le timer systemd exporte les logs chaque jour à **23h55 UTC** :

```bash
# Vérifier le timer
systemctl status nimbusscan-logs.timer
systemctl list-timers nimbusscan-logs

# Logs de l'export
tail -f /var/log/nimbusscan/exports/ship-logs.log

# Forcer un export maintenant
systemctl start nimbusscan-logs.service
```

---

## Destruction

```bash
# ATTENTION : supprime l'instance, l'EIP, le bucket S3 et TOUS les logs
terraform destroy

# Pour conserver les logs S3, mettre force_destroy = false dans s3.tf avant destroy
```

---

## Évolution vers ECS (Phase 2)

Cette architecture Phase 1 (docker-compose sur EC2) est la base.
La migration vers ECS consiste à :

1. **Fargate** : API + Frontend + Keycloak (stateless)
2. **EC2 ECS** : Worker Prowler (docker.sock obligatoire)
3. **RDS** : remplace les conteneurs PostgreSQL
4. **ElastiCache** : remplace Redis
5. **S3** : déjà en place depuis Phase 1
6. **ALB** : remplace le port 3000 direct
