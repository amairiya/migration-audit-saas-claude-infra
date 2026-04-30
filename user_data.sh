#!/bin/bash
set -euo pipefail
exec > >(tee /var/log/nimbusscan-init.log) 2>&1
echo "=== NimbusScan Bootstrap $(date) ==="

# 1. Monter le volume EBS data
while [ ! -b /dev/xvdf ]; do sleep 2; done
if ! blkid /dev/xvdf; then mkfs.ext4 /dev/xvdf; fi
mkdir -p /data
mount /dev/xvdf /data
echo "/dev/xvdf /data ext4 defaults,nofail 0 2" >> /etc/fstab
mkdir -p /data/postgres /data/keycloak-db /data/redis /data/minio

# 2. Paquets
apt-get update -y
apt-get install -y git curl docker.io docker-compose-v2 awscli nginx
systemctl enable --now docker
usermod -aG docker ubuntu

# 3. Deploy key GitHub depuis SSM (si disponible)
mkdir -p /home/ubuntu/.ssh
if aws ssm get-parameter --name "/nimbusscan/github-deploy-key" \
   --with-decryption --region ${aws_region} \
   --query Parameter.Value --output text \
   > /home/ubuntu/.ssh/github_deploy_key 2>/dev/null; then
  chmod 600 /home/ubuntu/.ssh/github_deploy_key
  cat >> /home/ubuntu/.ssh/config << 'SSHCONF'
Host github.com
  IdentityFile /home/ubuntu/.ssh/github_deploy_key
  StrictHostKeyChecking no
SSHCONF
  chown -R ubuntu:ubuntu /home/ubuntu/.ssh
  echo "Deploy key OK"
fi

# 4. Clone repo
sudo -u ubuntu git clone ${github_repo} /opt/nimbusscan 2>/dev/null \
  || echo "WARN: git clone failed — deploy manually"
chown -R ubuntu:ubuntu /opt/nimbusscan 2>/dev/null || true

# 5. Override : volumes sur /data + ports HTTP seulement (pas HTTPS)
cat > /opt/nimbusscan/docker-compose.override.yml << 'OVERRIDE'
services:
  postgres:
    volumes:
      - /data/postgres:/var/lib/postgresql/data
  keycloak-db:
    volumes:
      - /data/keycloak-db:/var/lib/postgresql/data
  redis:
    volumes:
      - /data/redis:/data
  minio:
    volumes:
      - /data/minio:/data
  frontend:
    ports:
      - "127.0.0.1:3000:80"
  keycloak:
    ports:
      - "0.0.0.0:8080:8080"
OVERRIDE

# 6. Fichier .env — secrets depuis SSM
SMTP_PASS=$(aws ssm get-parameter --name "/nimbusscan/smtp-password" --with-decryption \
  --region ${aws_region} --query Parameter.Value --output text 2>/dev/null || echo "")
SMTP_USER=$(aws ssm get-parameter --name "/nimbusscan/smtp-user" \
  --region ${aws_region} --query Parameter.Value --output text 2>/dev/null || echo "")
SMTP_FROM=$(aws ssm get-parameter --name "/nimbusscan/smtp-from" \
  --region ${aws_region} --query Parameter.Value --output text 2>/dev/null || echo "noreply@nimbusscan.io")

# Récupérer l'IP publique dynamiquement
PUBLIC_IP=$(curl -s http://169.254.169.254/latest/meta-data/public-ipv4 || echo "localhost")

cat > /opt/nimbusscan/.env << ENVFILE
KC_SMTP_HOST=smtp.gmail.com
KC_SMTP_PORT=587
KC_SMTP_FROM=$SMTP_FROM
KC_SMTP_USER=$SMTP_USER
KC_SMTP_PASSWORD=$SMTP_PASS
APP_PUBLIC_URL=http://$PUBLIC_IP
KC_HOSTNAME_URL=http://$PUBLIC_IP/auth
KC_HOSTNAME_ADMIN_URL=http://localhost:8080
ENVFILE
chmod 600 /opt/nimbusscan/.env
chown ubuntu:ubuntu /opt/nimbusscan/.env

# 7. nginx — reverse proxy HTTP simple (pas de TLS sans domaine)
cat > /etc/nginx/sites-available/nimbusscan << 'NGINXCONF'
server {
    listen 80 default_server;

    location / {
        proxy_pass         http://127.0.0.1:3000;
        proxy_set_header   Host $host;
        proxy_set_header   X-Real-IP $remote_addr;
        proxy_set_header   X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_read_timeout 120s;
    }

    location /auth/ {
        proxy_pass         http://127.0.0.1:8080/auth/;
        proxy_set_header   Host $host;
        proxy_set_header   X-Real-IP $remote_addr;
        proxy_set_header   X-Forwarded-Proto http;
        proxy_buffer_size  128k;
        proxy_buffers      4 256k;
    }
}
NGINXCONF
ln -sf /etc/nginx/sites-available/nimbusscan /etc/nginx/sites-enabled/nimbusscan
rm -f /etc/nginx/sites-enabled/default
nginx -t && systemctl reload nginx

# 8. Lancer le stack
cd /opt/nimbusscan
sudo -u ubuntu docker compose up -d --build \
  || echo "WARN: docker compose failed — check logs"

# 9. Cron : ship logs → S3 à 01h00 UTC
cat > /usr/local/bin/ship-logs.sh << 'LOGSHIP'
#!/bin/bash
DATE=$(date +%Y/%m/%d)
HOST=$(hostname -s)
TMP=$(mktemp -d)
for cname in $(docker ps --format "{{.Names}}"); do
  docker logs "$cname" --since "24h" > "$TMP/$cname.log" 2>&1 || true
  [ -s "$TMP/$cname.log" ] && gzip "$TMP/$cname.log" \
    && aws s3 cp "$TMP/$cname.log.gz" \
       "s3://${s3_logs}/containers/$DATE/$HOST/$cname.log.gz" \
       --region ${aws_region} --quiet
done
rm -rf "$TMP"
LOGSHIP
chmod +x /usr/local/bin/ship-logs.sh
echo "0 1 * * * root /usr/local/bin/ship-logs.sh >> /var/log/ship-logs.log 2>&1" >> /etc/crontab

# 10. Cron : backup postgres → S3 à 02h00 UTC
cat > /usr/local/bin/backup-postgres.sh << 'PGBACKUP'
#!/bin/bash
DATE=$(date +%Y%m%d-%H%M)
TMP=$(mktemp -d)
docker exec nimbusscan-postgres-1   pg_dump -U scanner scanner  | gzip > "$TMP/scanner-$DATE.sql.gz"  2>/dev/null || true
docker exec nimbusscan-keycloak-db-1 pg_dump -U keycloak keycloak | gzip > "$TMP/keycloak-$DATE.sql.gz" 2>/dev/null || true
for f in "$TMP"/*.sql.gz; do
  [ -f "$f" ] && aws s3 cp "$f" "s3://${s3_backups}/postgres/$(basename $f)" \
    --region ${aws_region} --quiet
done
rm -rf "$TMP"
PGBACKUP
chmod +x /usr/local/bin/backup-postgres.sh
echo "0 2 * * * root /usr/local/bin/backup-postgres.sh >> /var/log/backup-pg.log 2>&1" >> /etc/crontab
service cron reload || systemctl reload cron

echo "=== Bootstrap done $(date) ==="
