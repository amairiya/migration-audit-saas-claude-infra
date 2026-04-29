#!/bin/bash
###############################################################################
# user-data.sh — Bootstrap EC2 NimbusScan
# Exécuté une seule fois au démarrage de l'instance via cloud-init
#
# Flux:
#   1. Mise à jour OS + installation outils
#   2. Docker Engine + Compose Plugin
#   3. Swap 4 GB (filet sécurité Prowler concurrents)
#   4. Clone repo GitHub privé → /opt/nimbusscan
#   5. Génération .env depuis les variables Terraform
#   6. Script ship-logs-to-s3.sh + systemd timer
#   7. Script de gestion nimbusscan CLI
#   8. Fail2ban + kernel tuning
#   9. Auto-démarrage docker compose au boot
###############################################################################

set -euxo pipefail
exec > /var/log/nimbusscan-bootstrap.log 2>&1
echo "================================================================"
echo " NimbusScan Bootstrap démarré : $(date -u)"
echo " Instance : $(curl -s http://169.254.169.254/latest/meta-data/instance-id 2>/dev/null || echo unknown)"
echo "================================================================"

###############################################################################
# 0. VARIABLES INJECTÉES PAR TERRAFORM (templatefile)
###############################################################################

# Réseau
PUBLIC_IP="${public_ip}"
APP_DOMAIN="${app_domain}"
AWS_REGION="${aws_region}"
ENVIRONMENT="${environment}"

# GitHub
GITHUB_REPO_URL="${github_repo_url}"
GITHUB_TOKEN="${github_token}"
GITHUB_BRANCH="${github_branch}"
APP_DEPLOY_DIR="${app_deploy_dir}"

# Secrets app
KC_ADMIN_PASS="${keycloak_admin_password}"
PG_PASS="${postgres_password}"
MINIO_PASS="${minio_root_password}"
STRIPE_KEY="${stripe_secret_key}"

# SMTP
SMTP_HOST="${smtp_host}"
SMTP_PORT="${smtp_port}"
SMTP_FROM="${smtp_from}"
SMTP_USER="${smtp_user}"
SMTP_PASS="${smtp_password}"

# S3
S3_BUCKET="${s3_bucket_name}"

# URL publique
if [[ -n "$APP_DOMAIN" ]]; then
    APP_URL="http://$APP_DOMAIN"
    KC_URL="http://$APP_DOMAIN/auth"
else
    APP_URL="http://$PUBLIC_IP:3000"
    KC_URL="http://$PUBLIC_IP:8080"
fi

###############################################################################
# 1. MISE À JOUR SYSTÈME
###############################################################################

export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get upgrade -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold"
apt-get install -y \
    curl wget git unzip jq \
    ca-certificates gnupg lsb-release \
    htop ncdu tree \
    python3 python3-pip \
    awscli \
    logrotate \
    fail2ban \
    ntp

systemctl enable ntp && systemctl start ntp

###############################################################################
# 2. DOCKER ENGINE
###############################################################################

apt-get remove -y docker docker-engine docker.io containerd runc 2>/dev/null || true

install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
    | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
chmod a+r /etc/apt/keyrings/docker.gpg

echo \
  "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
  https://download.docker.com/linux/ubuntu \
  $(lsb_release -cs) stable" \
  > /etc/apt/sources.list.d/docker.list

apt-get update -y
apt-get install -y \
    docker-ce \
    docker-ce-cli \
    containerd.io \
    docker-buildx-plugin \
    docker-compose-plugin

# Daemon Docker : logs json-file, overlay2, live-restore
cat > /etc/docker/daemon.json << 'DOCKERJSON'
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "100m",
    "max-file": "5",
    "tag": "{{.Name}}/{{.ID}}"
  },
  "storage-driver": "overlay2",
  "live-restore": true,
  "default-ulimits": {
    "nofile": {
      "Name": "nofile",
      "Hard": 65536,
      "Soft": 65536
    }
  }
}
DOCKERJSON

systemctl enable docker
systemctl restart docker
usermod -aG docker ubuntu

###############################################################################
# 3. SWAP 4 GB — Filet de sécurité pour 2 scans Prowler concurrents
###############################################################################

if [[ ! -f /swapfile ]]; then
    fallocate -l 4G /swapfile
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
    echo '/swapfile none swap sw 0 0' >> /etc/fstab
    echo "Swap 4GB activé"
fi

sysctl -w vm.swappiness=10
echo 'vm.swappiness=10' >> /etc/sysctl.conf
echo 'net.core.somaxconn=65535' >> /etc/sysctl.conf
echo 'fs.file-max=1048576' >> /etc/sysctl.conf
sysctl -p 2>/dev/null || true

cat >> /etc/security/limits.conf << 'LIMEOF'
ubuntu soft nofile 65536
ubuntu hard nofile 65536
ubuntu soft nproc  65536
ubuntu hard nproc  65536
LIMEOF

###############################################################################
# 4. CLONE DU REPO GITHUB PRIVÉ
###############################################################################

echo "================================================================"
echo " CLONE GitHub : $GITHUB_REPO_URL (branche: $GITHUB_BRANCH)"
echo "================================================================"

# Créer le répertoire parent
mkdir -p "$(dirname "$APP_DEPLOY_DIR")"

# Construire l'URL authentifiée avec le token (jamais loggée en clair)
# Format : https://TOKEN@github.com/org/repo.git
GITHUB_AUTHENTICATED_URL=$(echo "$GITHUB_REPO_URL" | sed "s|https://|https://${GITHUB_TOKEN}@|")

# Configurer Git pour ne PAS logger l'URL (sécurité)
git config --global core.askPass echo
git config --global url."https://".insteadOf git://

# Clone
if git clone \
    --branch "$GITHUB_BRANCH" \
    --depth 1 \
    --single-branch \
    "$GITHUB_AUTHENTICATED_URL" \
    "$APP_DEPLOY_DIR" \
    2>&1 | sed "s/${GITHUB_TOKEN}/***TOKEN***/g"; then
    echo "Clone réussi → $APP_DEPLOY_DIR"
else
    echo "ERREUR: Clone GitHub échoué" >&2
    echo "Vérifier GITHUB_TOKEN et les droits d'accès au repo" >&2
    exit 1
fi

# Sécuriser : effacer le token de la config git locale
git -C "$APP_DEPLOY_DIR" remote set-url origin "$GITHUB_REPO_URL"
git config --global --unset url."https://".insteadOf 2>/dev/null || true

# Vérification que le docker-compose.yml est présent
if [[ ! -f "$APP_DEPLOY_DIR/docker-compose.yml" ]]; then
    echo "ERREUR: docker-compose.yml introuvable dans $APP_DEPLOY_DIR" >&2
    echo "Contenu du répertoire :"
    ls -la "$APP_DEPLOY_DIR/" || true
    echo "Recherche docker-compose dans les sous-dossiers :"
    find "$APP_DEPLOY_DIR" -name "docker-compose*.yml" -o -name "docker-compose*.yaml" 2>/dev/null | head -10
    echo "ATTENTION: Continuer sans docker-compose.yml — vérifier la structure du repo"
fi

# Permissions
chown -R ubuntu:docker "$APP_DEPLOY_DIR"
chmod -R g+rw "$APP_DEPLOY_DIR"

echo "Répertoire déployé :"
ls -la "$APP_DEPLOY_DIR/"

###############################################################################
# 5. SCRIPT DE MISE À JOUR AUTOMATIQUE (git pull + restart)
###############################################################################

cat > /usr/local/bin/nimbusscan-update << UPDATEEOF
#!/bin/bash
# nimbusscan-update — Pull dernières modifications GitHub + redémarrage
set -euo pipefail
cd "$APP_DEPLOY_DIR"

echo "[\$(date -u)] Pull depuis GitHub..."

# Authentification temporaire pour git pull
GITHUB_AUTHENTICATED=\$(echo "$GITHUB_REPO_URL" | sed "s|https://|https://${GITHUB_TOKEN}@|")
git remote set-url origin "\$GITHUB_AUTHENTICATED"
git pull origin "$GITHUB_BRANCH" 2>&1 | sed "s/${GITHUB_TOKEN}/***TOKEN***/g"
git remote set-url origin "$GITHUB_REPO_URL"

echo "[\$(date -u)] Redémarrage des services..."
docker compose --env-file .env pull --quiet
docker compose --env-file .env up -d --remove-orphans

echo "[\$(date -u)] Mise à jour terminée"
docker compose ps
UPDATEEOF

chmod +x /usr/local/bin/nimbusscan-update
chown ubuntu:ubuntu /usr/local/bin/nimbusscan-update

###############################################################################
# 6. GÉNÉRATION DU FICHIER .env
###############################################################################

echo "Génération du fichier .env..."

cat > "$APP_DEPLOY_DIR/.env" << ENVEOF
# =============================================================================
# NimbusScan — Variables d'environnement
# Généré par Terraform le : $(date -u)
# Instance : $PUBLIC_IP  |  Env : $ENVIRONMENT
# NE PAS COMMITTER CE FICHIER
# =============================================================================

# ── Public ────────────────────────────────────────────────────────────────────
PUBLIC_IP=$PUBLIC_IP
APP_DOMAIN=$APP_DOMAIN
APP_PUBLIC_URL=$APP_URL

# ── PostgreSQL Application ────────────────────────────────────────────────────
POSTGRES_DB=scanner
POSTGRES_USER=scanner
POSTGRES_PASSWORD=$PG_PASS
DATABASE_URL=postgresql://scanner:$PG_PASS@postgres:5432/scanner

# ── PostgreSQL Keycloak ───────────────────────────────────────────────────────
KC_DB_PASSWORD=$PG_PASS
KC_DATABASE_URL=postgresql://keycloak:$PG_PASS@keycloak-db:5432/keycloak

# ── Keycloak ──────────────────────────────────────────────────────────────────
KEYCLOAK_ADMIN=admin
KEYCLOAK_ADMIN_PASSWORD=$KC_ADMIN_PASS
KC_HOSTNAME_URL=$KC_URL
KC_HOSTNAME_ADMIN_URL=http://$PUBLIC_IP:8080

# ── Redis ─────────────────────────────────────────────────────────────────────
REDIS_URL=redis://redis:6379

# ── MinIO ─────────────────────────────────────────────────────────────────────
MINIO_ROOT_USER=minioadmin
MINIO_ROOT_PASSWORD=$MINIO_PASS
MINIO_ENDPOINT=http://minio:9000
MINIO_PUBLIC_ENDPOINT=$APP_URL/storage
MINIO_ACCESS_KEY=minioadmin
MINIO_SECRET_KEY=$MINIO_PASS
MINIO_BUCKET=scans

# ── API FastAPI ───────────────────────────────────────────────────────────────
KC_ADMIN_URL=http://keycloak:8080
KC_ADMIN_USER=admin
KC_ADMIN_PASS=$KC_ADMIN_PASS
KC_CLIENT_ID=cloudscanner-frontend
KC_REALM=cloudscanner
CORS_ORIGINS=$APP_URL,http://$PUBLIC_IP:3000,http://$PUBLIC_IP

# ── SMTP ──────────────────────────────────────────────────────────────────────
KC_SMTP_HOST=$SMTP_HOST
KC_SMTP_PORT=$SMTP_PORT
KC_SMTP_FROM=$SMTP_FROM
KC_SMTP_USER=$SMTP_USER
KC_SMTP_PASSWORD=$SMTP_PASS

# ── Stripe ───────────────────────────────────────────────────────────────────
STRIPE_SECRET_KEY=$STRIPE_KEY
STRIPE_WEBHOOK_SECRET=
STRIPE_PRICE_STARTER=
STRIPE_PRICE_PRO=
STRIPE_PRICE_ENTERPRISE=

# ── Prowler Worker ────────────────────────────────────────────────────────────
PROWLER_IMAGE=prowlercloud/prowler:latest

# ── S3 Logs (export quotidien) ────────────────────────────────────────────────
S3_BUCKET_NAME=$S3_BUCKET
AWS_DEFAULT_REGION=$AWS_REGION
ENVEOF

chmod 600 "$APP_DEPLOY_DIR/.env"
chown ubuntu:ubuntu "$APP_DEPLOY_DIR/.env"
echo ".env généré"

###############################################################################
# 7. RÉPERTOIRES SUPPLÉMENTAIRES
###############################################################################

mkdir -p "$APP_DEPLOY_DIR/scripts"
mkdir -p /var/log/nimbusscan/{containers,exports}
chown -R ubuntu:ubuntu /var/log/nimbusscan
chown -R ubuntu:ubuntu "$APP_DEPLOY_DIR"

###############################################################################
# 8. SCRIPT SHIP-LOGS-TO-S3
###############################################################################

cat > "$APP_DEPLOY_DIR/scripts/ship-logs-to-s3.sh" << 'LOGSCRIPT'
#!/bin/bash
###############################################################################
# ship-logs-to-s3.sh — Export quotidien des logs Docker vers S3
#
# Hiérarchie S3 :
#   s3://BUCKET/logs/YYYY/MM/DD/HH/CONTAINER_NAME/container-DATETIME.log.gz
#   s3://BUCKET/logs/YYYY/MM/DD/HH/_system/snapshot-DATETIME.json
#   s3://BUCKET/logs/YYYY/MM/DD/HH/_compose/all-DATETIME.log.gz
#   s3://BUCKET/logs/YYYY/MM/DD/HH/_index.txt
###############################################################################

set -euo pipefail

S3_BUCKET="${S3_BUCKET_NAME:?S3_BUCKET_NAME requis}"
AWS_REGION="${AWS_DEFAULT_REGION:-ca-central-1}"
TIMESTAMP=$(date -u +"%Y/%m/%d/%H")
DATE_LABEL=$(date -u +"%Y-%m-%d_%H-%M-%S")
HOST=$(hostname -s)
LOG_SINCE="${LOG_SINCE:-24h}"
COMPOSE_DIR="$(dirname "$(realpath "$0")")/.."

log()  { echo "[$(date -u '+%Y-%m-%d %H:%M:%S')] $*"; }
ok()   { echo "[$(date -u '+%Y-%m-%d %H:%M:%S')] [OK]    $*"; }
warn() { echo "[$(date -u '+%Y-%m-%d %H:%M:%S')] [WARN]  $*" >&2; }
err()  { echo "[$(date -u '+%Y-%m-%d %H:%M:%S')] [ERROR] $*" >&2; }

log "======================================================================"
log "  NimbusScan — Ship Logs to S3"
log "  Bucket : s3://${S3_BUCKET}/logs/${TIMESTAMP}/"
log "  Periode: depuis ${LOG_SINCE}"
log "======================================================================"

# Vérif bucket
aws s3 ls "s3://${S3_BUCKET}" --region "${AWS_REGION}" >/dev/null 2>&1 || {
    err "Bucket S3 inaccessible : ${S3_BUCKET}"
    exit 1
}

SUCCESS=0; FAILED=0

# ── Snapshot système JSON ─────────────────────────────────────────────────────
SNAP="/tmp/ns_snap_${DATE_LABEL}.json"
python3 - << PYEOF > "$SNAP"
import subprocess, json, datetime

def run(cmd):
    try:
        r = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=15)
        return r.stdout.strip()
    except Exception as e:
        return str(e)

# Containers actifs avec stats
containers_raw = run("docker ps --format '{{.ID}} {{.Names}} {{.Status}} {{.Image}}'")

snapshot = {
    "timestamp": datetime.datetime.utcnow().isoformat() + "Z",
    "host": run("hostname"),
    "uptime": run("uptime -p"),
    "ram": {
        "total": run("free -h | awk '/Mem/{print \$2}'"),
        "used":  run("free -h | awk '/Mem/{print \$3}'"),
        "free":  run("free -h | awk '/Mem/{print \$4}'"),
    },
    "disk": run("df -h / | awk 'NR==2{print \$3\"/\"\$2\" (\"\$5\" used)\"}'"),
    "swap": run("free -h | awk '/Swap/{print \$3\"/\"\$2}'"),
    "docker_version": run("docker version --format '{{.Server.Version}}'"),
    "containers_running": containers_raw.splitlines() if containers_raw else [],
    "active_prowler_scans": run("docker ps --filter 'ancestor=prowlercloud/prowler' --format '{{.Names}}' | grep -c . || echo 0"),
    "docker_disk": run("docker system df --format '{{.Type}}: {{.Size}} ({{.Reclaimable}} reclaimable)'"),
    "log_since": "${LOG_SINCE}",
    "s3_bucket": "${S3_BUCKET}",
    "s3_path": "logs/${TIMESTAMP}/",
}
print(json.dumps(snapshot, indent=2, default=str))
PYEOF

aws s3 cp "$SNAP" \
    "s3://${S3_BUCKET}/logs/${TIMESTAMP}/_system/snapshot-${DATE_LABEL}.json" \
    --region "${AWS_REGION}" \
    --content-type "application/json" \
    --no-progress \
    && ok "Snapshot système exporté" || warn "Snapshot échoué"
rm -f "$SNAP"

# ── Logs docker compose global ────────────────────────────────────────────────
COMPOSE_LOG="/tmp/ns_compose_${DATE_LABEL}.log"
if cd "$COMPOSE_DIR" && docker compose logs --since "${LOG_SINCE}" --timestamps --no-color > "$COMPOSE_LOG" 2>&1; then
    gzip -9 "$COMPOSE_LOG"
    aws s3 cp "${COMPOSE_LOG}.gz" \
        "s3://${S3_BUCKET}/logs/${TIMESTAMP}/_compose/all-services-${DATE_LABEL}.log.gz" \
        --region "${AWS_REGION}" --no-progress \
        && ok "Logs compose globaux exportés" || warn "Logs compose échoués"
    rm -f "${COMPOSE_LOG}.gz"
fi

# ── Logs par conteneur ────────────────────────────────────────────────────────
while IFS='|' read -r CID CNAME; do
    [[ -z "$CID" ]] && continue

    SAFE=$(echo "$CNAME" | sed 's/[^a-zA-Z0-9._-]/-/g; s/^-//; s/-$//')
    TMP="/tmp/ns_${SAFE}_${DATE_LABEL}.log"
    GZ="${TMP}.gz"
    S3KEY="logs/${TIMESTAMP}/${SAFE}/container-${DATE_LABEL}.log.gz"

    log "Export: ${CNAME}"

    if ! docker logs --since "${LOG_SINCE}" --timestamps "${CID}" > "$TMP" 2>&1; then
        warn "${CNAME}: docker logs échoué (conteneur arrêté?)"
        rm -f "$TMP"
        (( FAILED++ )) || true
        continue
    fi

    BYTES=$(wc -c < "$TMP")
    LINES=$(wc -l < "$TMP")

    if [[ "$BYTES" -eq 0 ]]; then
        warn "${CNAME}: aucun log depuis ${LOG_SINCE}"
        rm -f "$TMP"
        (( SUCCESS++ )) || true
        continue
    fi

    gzip -9 "$TMP"

    if aws s3 cp "$GZ" "s3://${S3_BUCKET}/${S3KEY}" \
        --region "${AWS_REGION}" \
        --metadata "container=${CNAME},host=${HOST},since=${LOG_SINCE},bytes=${BYTES},lines=${LINES}" \
        --no-progress; then
        ok "${CNAME} → ${LINES} lignes (${BYTES} bytes) → s3://${S3_BUCKET}/${S3KEY}"
        (( SUCCESS++ )) || true
    else
        err "Upload S3 échoué : ${CNAME}"
        (( FAILED++ )) || true
    fi
    rm -f "$GZ"

done < <(docker ps -a --format "{{.ID}}|{{.Names}}" 2>/dev/null)

# ── Index de la session ───────────────────────────────────────────────────────
cat << IDXEOF | aws s3 cp - "s3://${S3_BUCKET}/logs/${TIMESTAMP}/_index.txt" \
    --region "${AWS_REGION}" --content-type "text/plain" --no-progress
NimbusScan Container Log Export
================================
Date      : $(date -u)
Host      : ${HOST}
Period    : ${LOG_SINCE}
S3 Bucket : s3://${S3_BUCKET}
S3 Path   : logs/${TIMESTAMP}/

Results   : ${SUCCESS} containers OK, ${FAILED} failed

Structure :
  _index.txt                    <- Ce fichier
  _system/snapshot-*.json       <- Etat systeme (RAM, CPU, scans actifs)
  _compose/all-services-*.log.gz <- Tous les services ensemble
  CONTAINER_NAME/container-*.log.gz <- Logs par conteneur
IDXEOF

log "======================================================================"
ok  "  Terminé : ${SUCCESS} exportés, ${FAILED} échec(s)"
log "======================================================================"

[[ $FAILED -gt 0 ]] && exit 1
exit 0
LOGSCRIPT

chmod +x "$APP_DEPLOY_DIR/scripts/ship-logs-to-s3.sh"
chown ubuntu:ubuntu "$APP_DEPLOY_DIR/scripts/ship-logs-to-s3.sh"

###############################################################################
# 9. SYSTEMD — Timer export logs S3 quotidien (23h55 UTC)
###############################################################################

cat > /etc/systemd/system/nimbusscan-logs.service << SVCEOF
[Unit]
Description=NimbusScan — Export logs Docker vers S3
After=docker.service network-online.target
Requires=docker.service

[Service]
Type=oneshot
User=ubuntu
Group=docker
WorkingDirectory=$APP_DEPLOY_DIR
EnvironmentFile=$APP_DEPLOY_DIR/.env
Environment=LOG_SINCE=24h
ExecStart=$APP_DEPLOY_DIR/scripts/ship-logs-to-s3.sh
StandardOutput=append:/var/log/nimbusscan/exports/ship-logs.log
StandardError=append:/var/log/nimbusscan/exports/ship-logs.log
TimeoutStartSec=600
SVCEOF

cat > /etc/systemd/system/nimbusscan-logs.timer << TIMEREOF
[Unit]
Description=NimbusScan — Timer export logs S3 (quotidien 23h55 UTC)
Requires=nimbusscan-logs.service

[Timer]
OnCalendar=*-*-* 23:55:00
Persistent=true
RandomizedDelaySec=120

[Install]
WantedBy=timers.target
TIMEREOF

###############################################################################
# 10. SYSTEMD — Auto-démarrage docker compose au boot
###############################################################################

cat > /etc/systemd/system/nimbusscan-app.service << APPSVCEOF
[Unit]
Description=NimbusScan — Stack docker compose
After=docker.service network-online.target
Requires=docker.service
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
User=ubuntu
Group=docker
WorkingDirectory=$APP_DEPLOY_DIR
EnvironmentFile=$APP_DEPLOY_DIR/.env
ExecStartPre=/usr/bin/docker compose --env-file $APP_DEPLOY_DIR/.env pull --quiet
ExecStart=/usr/bin/docker compose --env-file $APP_DEPLOY_DIR/.env up -d --remove-orphans
ExecStop=/usr/bin/docker compose down
StandardOutput=journal
StandardError=journal
TimeoutStartSec=300
Restart=on-failure
RestartSec=30

[Install]
WantedBy=multi-user.target
APPSVCEOF

systemctl daemon-reload
systemctl enable nimbusscan-app.service
systemctl enable nimbusscan-logs.timer
systemctl start nimbusscan-logs.timer

###############################################################################
# 11. CLI nimbusscan — Commandes de gestion
###############################################################################

cat > /usr/local/bin/nimbusscan << CLIEOF
#!/bin/bash
# nimbusscan — CLI de gestion NimbusScan
DEPLOY_DIR="$APP_DEPLOY_DIR"
cd "\$DEPLOY_DIR" 2>/dev/null || { echo "Répertoire non trouvé: \$DEPLOY_DIR"; exit 1; }

case "\${1:-help}" in
    start)
        echo "Démarrage NimbusScan..."
        docker compose --env-file .env up -d --remove-orphans
        ;;
    stop)
        echo "Arrêt NimbusScan..."
        docker compose down
        ;;
    restart)
        docker compose --env-file .env restart \${2:-}
        ;;
    status)
        docker compose ps
        ;;
    logs)
        docker compose logs -f --tail=100 \${2:-}
        ;;
    pull)
        docker compose pull
        ;;
    update)
        echo "=== Pull GitHub ==="
        nimbusscan-update
        ;;
    build)
        echo "=== Build images ==="
        docker compose --env-file .env build --no-cache \${2:-}
        ;;
    stats)
        docker stats --no-stream
        ;;
    scans)
        echo "=== Scans Prowler actifs ==="
        docker ps --filter "ancestor=prowlercloud/prowler" \
            --format "table {{.Names}}\t{{.Status}}\t{{.RunningFor}}"
        ;;
    ship)
        echo "=== Export logs → S3 maintenant ==="
        sudo systemctl start nimbusscan-logs.service
        sudo journalctl -u nimbusscan-logs.service -n 50 --no-pager
        ;;
    timer)
        systemctl list-timers nimbusscan-logs --no-pager
        ;;
    env)
        echo "=== Variables .env (secrets masqués) ==="
        grep -v "PASSWORD\|SECRET\|TOKEN\|KEY" .env | grep -v "^#" | grep -v "^$"
        ;;
    git)
        echo "=== Git status ==="
        git -C "\$DEPLOY_DIR" log --oneline -5
        git -C "\$DEPLOY_DIR" status
        ;;
    help|*)
        cat << HELPEOF
Usage: nimbusscan <commande> [option]

  start          Démarrer tous les services
  stop           Arrêter tous les services
  restart [svc]  Redémarrer (tout ou un service)
  status         Etat des conteneurs
  logs [svc]     Logs en temps réel
  build [svc]    Rebuild les images Docker
  pull           Pull les dernières images
  update         Git pull + rebuild + redémarrage
  stats          CPU/RAM par conteneur
  scans          Scans Prowler actifs
  ship           Exporter logs vers S3 maintenant
  timer          Statut du timer S3
  env            Afficher .env (sans secrets)
  git            Statut Git du repo

Répertoire : \$DEPLOY_DIR
HELPEOF
        ;;
esac
CLIEOF

chmod +x /usr/local/bin/nimbusscan

###############################################################################
# 12. LOGROTATE
###############################################################################

cat > /etc/logrotate.d/nimbusscan << 'LOGROTEOF'
/var/log/nimbusscan/exports/*.log {
    daily
    rotate 7
    compress
    delaycompress
    missingok
    notifempty
    create 0640 ubuntu ubuntu
}
LOGROTEOF

###############################################################################
# 13. FAIL2BAN — Protection SSH
###############################################################################

cat > /etc/fail2ban/jail.local << 'F2BEOF'
[DEFAULT]
bantime  = 3600
findtime = 600
maxretry = 5

[sshd]
enabled  = true
port     = ssh
maxretry = 3
F2BEOF

systemctl enable fail2ban && systemctl restart fail2ban

###############################################################################
# 14. MOTD SSH
###############################################################################

cat > /etc/motd << MOTDEOF

  ╔══════════════════════════════════════════════════════════════╗
  ║  NimbusScan EC2 — Phase 1  |  t3a.xlarge (4vCPU / 16GB)    ║
  ║  Repo  : $GITHUB_REPO_URL
  ║  Branch: $GITHUB_BRANCH
  ║  Dir   : $APP_DEPLOY_DIR
  ║                                                              ║
  ║  Commandes : nimbusscan {start|stop|status|logs|scans|ship}  ║
  ║  Update    : nimbusscan update                               ║
  ╚══════════════════════════════════════════════════════════════╝

MOTDEOF

###############################################################################
# 15. DÉMARRAGE AUTOMATIQUE DU STACK
###############################################################################

echo "================================================================"
echo " Démarrage du stack NimbusScan..."
echo "================================================================"

cd "$APP_DEPLOY_DIR"

# Build des images custom (api, worker, frontend)
echo "Build des images Docker depuis le source code..."
sudo -u ubuntu docker compose --env-file .env build --no-cache 2>&1 \
    || echo "WARN: build partiel — certaines images peuvent manquer"

# Démarrage
echo "Démarrage docker compose..."
sudo -u ubuntu docker compose --env-file .env up -d --remove-orphans 2>&1 \
    || echo "WARN: démarrage partiel — vérifier les dépendances"

# Statut final
sleep 5
echo ""
echo "=== Statut des conteneurs ==="
sudo -u ubuntu docker compose ps 2>&1 || true

###############################################################################
# 16. SIGNAL BOOTSTRAP TERMINÉ (SSM Parameter Store)
###############################################################################

aws ssm put-parameter \
    --name "/nimbusscan/${ENVIRONMENT}/bootstrap-status" \
    --value "completed-$(date -u +%Y%m%d%H%M%S)" \
    --type "String" \
    --overwrite \
    --region "$AWS_REGION" 2>/dev/null \
    && echo "Status SSM mis à jour" || echo "SSM put-parameter ignoré"

echo ""
echo "================================================================"
echo " Bootstrap NimbusScan terminé : $(date -u)"
echo " IP publique  : $PUBLIC_IP"
echo " Frontend     : $APP_URL"
echo " Keycloak     : http://$PUBLIC_IP:8080/admin"
echo " S3 logs      : s3://$S3_BUCKET/logs/"
echo " Commandes    : nimbusscan help"
echo "================================================================"
