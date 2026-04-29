#!/bin/bash
###############################################################################
# /opt/nimbusscan/scripts/ship-logs-to-s3.sh
#
# Export quotidien des logs Docker vers S3
# Hiérarchie : logs/YYYY/MM/DD/HH/CONTAINER_NAME/container.log.gz
#
# Appelé par systemd timer : nimbusscan-logs.timer
# Peut aussi tourner en mode continu (--watch) pour logs temps réel
###############################################################################

set -euo pipefail

# ── Configuration ──────────────────────────────────────────────────────────────
S3_BUCKET="${S3_BUCKET_NAME}"
AWS_REGION="${AWS_DEFAULT_REGION:-ca-central-1}"
LOG_DIR="/var/log/nimbusscan/containers"
COMPOSE_DIR="/opt/nimbusscan"
TIMESTAMP=$(date -u +"%Y/%m/%d/%H")
DATE_LABEL=$(date -u +"%Y-%m-%d_%H-%M-%S")
HOSTNAME_LABEL=$(hostname -s)

# Couleurs pour les logs
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info()  { echo -e "${BLUE}[INFO]${NC}  $(date -u '+%Y-%m-%d %H:%M:%S') $*"; }
log_ok()    { echo -e "${GREEN}[OK]${NC}    $(date -u '+%Y-%m-%d %H:%M:%S') $*"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC}  $(date -u '+%Y-%m-%d %H:%M:%S') $*"; }
log_error() { echo -e "${RED}[ERROR]${NC} $(date -u '+%Y-%m-%d %H:%M:%S') $*" >&2; }

# ── Vérifications préliminaires ────────────────────────────────────────────────

check_prerequisites() {
    local errors=0

    if ! command -v docker &>/dev/null; then
        log_error "docker non trouvé"
        ((errors++))
    fi

    if ! command -v aws &>/dev/null; then
        log_error "aws CLI non trouvé"
        ((errors++))
    fi

    if ! command -v gzip &>/dev/null; then
        log_error "gzip non trouvé"
        ((errors++))
    fi

    if [[ -z "${S3_BUCKET}" ]]; then
        log_error "S3_BUCKET_NAME non défini"
        ((errors++))
    fi

    # Test accès S3
    if ! aws s3 ls "s3://${S3_BUCKET}" --region "${AWS_REGION}" &>/dev/null; then
        log_error "Impossible d'accéder au bucket S3 : ${S3_BUCKET}"
        ((errors++))
    fi

    [[ $errors -gt 0 ]] && { log_error "${errors} erreur(s) de prérequis"; exit 1; }
    log_ok "Prérequis OK — bucket: ${S3_BUCKET}"
}

# ── Export logs d'un conteneur ─────────────────────────────────────────────────

export_container_logs() {
    local container_id="$1"
    local container_name="$2"
    local since="${3:-24h}"   # Par défaut: dernières 24h

    # Sanitize container name pour path S3
    local safe_name
    safe_name=$(echo "${container_name}" | sed 's/[^a-zA-Z0-9._-]/-/g' | sed 's/^-*//' | sed 's/-*$//')

    local tmp_log="/tmp/nimbusscan_log_${safe_name}_${DATE_LABEL}.log"
    local tmp_gz="${tmp_log}.gz"
    local s3_key="logs/${TIMESTAMP}/${safe_name}/container-${DATE_LABEL}.log.gz"

    log_info "Exportation : ${container_name} → s3://${S3_BUCKET}/${s3_key}"

    # Collecter les logs Docker avec timestamp
    if ! docker logs \
        --since "${since}" \
        --timestamps \
        "${container_id}" \
        > "${tmp_log}" 2>&1; then
        log_warn "Impossible de lire les logs de ${container_name} (conteneur peut-être arrêté)"
        rm -f "${tmp_log}"
        return 1
    fi

    # Vérifier si le fichier a du contenu
    local log_size
    log_size=$(wc -c < "${tmp_log}")
    if [[ ${log_size} -eq 0 ]]; then
        log_warn "${container_name} : aucun log dans les dernières ${since}"
        rm -f "${tmp_log}"
        return 0
    fi

    # Compresser
    gzip -9 "${tmp_log}"

    # Uploader vers S3
    if aws s3 cp \
        "${tmp_gz}" \
        "s3://${S3_BUCKET}/${s3_key}" \
        --region "${AWS_REGION}" \
        --storage-class STANDARD \
        --metadata "container=${container_name},host=${HOSTNAME_LABEL},exported_at=${DATE_LABEL},log_since=${since},size_bytes=${log_size}" \
        --no-progress; then
        log_ok "${container_name} → ${log_size} bytes → s3://${S3_BUCKET}/${s3_key}"
    else
        log_error "Échec upload S3 pour ${container_name}"
        rm -f "${tmp_gz}"
        return 1
    fi

    # Nettoyage local
    rm -f "${tmp_gz}"
    return 0
}

# ── Export méta-données du système ────────────────────────────────────────────

export_system_snapshot() {
    local tmp_snap="/tmp/nimbusscan_system_${DATE_LABEL}.json"
    local s3_key="logs/${TIMESTAMP}/_system/snapshot-${DATE_LABEL}.json"

    log_info "Export snapshot système..."

    # Collecte docker stats + compose ps
    python3 << PYEOF > "${tmp_snap}"
import subprocess, json, datetime

def run(cmd):
    try:
        r = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=30)
        return r.stdout.strip()
    except Exception as e:
        return str(e)

snapshot = {
    "timestamp": datetime.datetime.utcnow().isoformat() + "Z",
    "hostname": run("hostname"),
    "uptime": run("uptime -p"),
    "disk_usage": run("df -h / | tail -1"),
    "memory": {
        "total": run("free -h | grep Mem | awk '{print \$2}'"),
        "used":  run("free -h | grep Mem | awk '{print \$3}'"),
        "free":  run("free -h | grep Mem | awk '{print \$4}'")
    },
    "docker_version": run("docker version --format '{{.Server.Version}}'"),
    "containers": json.loads(run("docker ps --format '{{json .}}' | jq -s '.'")),
    "images": run("docker images --format 'table {{.Repository}}:{{.Tag}}\\t{{.Size}}'"),
    "compose_ps": run("cd /opt/nimbusscan && docker compose ps --format json 2>/dev/null | jq -s '.'"),
    "active_scans": run("docker ps --filter 'ancestor=prowlercloud/prowler' --format '{{.Names}}' | wc -l"),
    "s3_bucket": "${S3_BUCKET}",
    "aws_region": "${AWS_REGION}"
}

print(json.dumps(snapshot, indent=2, default=str))
PYEOF

    if aws s3 cp \
        "${tmp_snap}" \
        "s3://${S3_BUCKET}/${s3_key}" \
        --region "${AWS_REGION}" \
        --content-type "application/json" \
        --no-progress; then
        log_ok "Snapshot système → s3://${S3_BUCKET}/${s3_key}"
    fi
    rm -f "${tmp_snap}"
}

# ── Export logs de compose (docker compose logs) ──────────────────────────────

export_compose_logs() {
    local since="${1:-24h}"
    local tmp_all="/tmp/nimbusscan_compose_all_${DATE_LABEL}.log"
    local s3_key="logs/${TIMESTAMP}/_compose/all-services-${DATE_LABEL}.log.gz"

    log_info "Export logs globaux docker compose (depuis ${since})..."

    cd "${COMPOSE_DIR}" 2>/dev/null || {
        log_warn "Répertoire compose non trouvé : ${COMPOSE_DIR}"
        return 1
    }

    if docker compose logs \
        --since "${since}" \
        --timestamps \
        --no-color \
        > "${tmp_all}" 2>&1; then
        gzip -9 "${tmp_all}"
        aws s3 cp \
            "${tmp_all}.gz" \
            "s3://${S3_BUCKET}/${s3_key}" \
            --region "${AWS_REGION}" \
            --no-progress
        log_ok "Logs compose complets → s3://${S3_BUCKET}/${s3_key}"
        rm -f "${tmp_all}.gz"
    fi
}

# ── Boucle principale ─────────────────────────────────────────────────────────

main() {
    local since="${LOG_SINCE:-24h}"
    local success=0
    local failed=0

    log_info "======================================================"
    log_info "  NimbusScan — Export logs S3"
    log_info "  Bucket  : s3://${S3_BUCKET}"
    log_info "  Chemin  : logs/${TIMESTAMP}/"
    log_info "  Periode : dernières ${since}"
    log_info "======================================================"

    check_prerequisites

    # Snapshot système
    export_system_snapshot

    # Logs compose global
    export_compose_logs "${since}"

    # Logs par conteneur (tous les conteneurs, running ou stopped)
    while IFS='|' read -r container_id container_name; do
        [[ -z "${container_id}" ]] && continue
        if export_container_logs "${container_id}" "${container_name}" "${since}"; then
            ((success++))
        else
            ((failed++))
        fi
    done < <(docker ps -a --format "{{.ID}}|{{.Names}}" 2>/dev/null)

    # Résumé
    log_info "======================================================"
    log_ok   "  Export terminé : ${success} conteneur(s) exportés"
    [[ $failed -gt 0 ]] && log_warn "  Échecs : ${failed} conteneur(s)"
    log_info "  Hiérarchie S3 :"
    log_info "  s3://${S3_BUCKET}/logs/${TIMESTAMP}/"
    log_info "======================================================"

    # Index de la session
    aws s3 cp - \
        "s3://${S3_BUCKET}/logs/${TIMESTAMP}/_index.txt" \
        --region "${AWS_REGION}" \
        --content-type "text/plain" << INDEXEOF
NimbusScan Log Export
Timestamp : $(date -u)
Host      : ${HOSTNAME_LABEL}
Periode   : ${since}
Conteneurs: ${success} exportes, ${failed} echecs
Bucket    : s3://${S3_BUCKET}
Path      : logs/${TIMESTAMP}/
INDEXEOF

    [[ $failed -gt 0 ]] && exit 1
    exit 0
}

main "$@"
