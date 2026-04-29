###############################################################################
# ec2.tf — Instance EC2 NimbusScan + EIP statique
###############################################################################

###############################################################################
# ELASTIC IP — IP publique statique (survit aux redémarrages)
###############################################################################

resource "aws_eip" "nimbusscan" {
  domain = "vpc"

  tags = { Name = "${local.name_prefix}-eip", Purpose = "frontend-static-ip" }
}

# Association EIP → Instance (faite APRÈS la création de l'instance)
resource "aws_eip_association" "nimbusscan" {
  instance_id   = aws_instance.nimbusscan.id
  allocation_id = aws_eip.nimbusscan.id
}

###############################################################################
# EC2 INSTANCE — t3a.xlarge (4 vCPU / 16 GB)
###############################################################################

resource "aws_instance" "nimbusscan" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.instance_type
  subnet_id              = local.subnet_id
  key_name               = local.key_pair_name_resolved
  iam_instance_profile   = aws_iam_instance_profile.ec2_nimbusscan.name
  vpc_security_group_ids = [aws_security_group.nimbusscan.id]

  # IP publique temporaire (avant association EIP)
  associate_public_ip_address = true

  # ── Volume EBS racine gp3 ──────────────────────────────────────────────────
  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size_gb
    iops                  = 3000  # gp3 baseline — suffisant pour docker + postgres
    throughput            = 125   # MB/s — baseline gp3
    encrypted             = true
    delete_on_termination = true

    tags = { Name = "${local.name_prefix}-root-vol" }
  }

  # ── User Data Bootstrap ────────────────────────────────────────────────────
  # templatefile() injecte les variables dans le script bash
  user_data = base64encode(templatefile("${path.module}/scripts/user-data.sh", {
    # Réseau
    public_ip   = aws_eip.nimbusscan.public_ip
    app_domain  = var.app_domain
    aws_region  = var.aws_region
    environment = var.environment

    # GitHub — repo source code
    github_repo_url = var.github_repo_url
    github_token    = var.github_token
    github_branch   = var.github_branch
    app_deploy_dir  = var.app_deploy_dir

    # Secrets applicatifs
    keycloak_admin_password = var.keycloak_admin_password
    postgres_password       = var.postgres_password
    minio_root_password     = var.minio_root_password
    stripe_secret_key       = var.stripe_secret_key

    # SMTP
    smtp_host     = var.smtp_host
    smtp_port     = tostring(var.smtp_port)
    smtp_from     = var.smtp_from
    smtp_user     = var.smtp_user
    smtp_password = var.smtp_password

    # S3 Logs
    s3_bucket_name = aws_s3_bucket.logs.id
  }))

  user_data_replace_on_change = true

  # ── Options de monitoring ──────────────────────────────────────────────────
  monitoring = true  # CloudWatch métriques détaillées (1 min au lieu de 5 min)

  # ── Métadonnées IMDSv2 (sécurité) ─────────────────────────────────────────
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"  # IMDSv2 obligatoire (empêche SSRF)
    http_put_response_hop_limit = 1           # Empêche les conteneurs d'accéder à IMDS
    instance_metadata_tags      = "enabled"
  }

  # ── Credit spec (t3a burstable) ───────────────────────────────────────────
  credit_specification {
    cpu_credits = "unlimited"  # Permet de dépasser le baseline pour les scans Prowler
  }

  tags = {
    Name        = "${local.name_prefix}-server"
    Role        = "application-server"
    InstanceType = var.instance_type
    Stack       = "docker-compose"
  }

  # Dépendances : S3 et IAM doivent exister avant l'instance
  depends_on = [
    aws_s3_bucket.logs,
    aws_s3_bucket_policy.logs,
    aws_iam_instance_profile.ec2_nimbusscan,
  ]

  lifecycle {
    # Ignorer les changements d'AMI (évite un replace sur mise à jour d'image)
    ignore_changes = [ami, user_data]
  }
}

###############################################################################
# CloudWatch Alarm — Monitoring CPU
###############################################################################

resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  alarm_name          = "${local.name_prefix}-cpu-high"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  metric_name         = "CPUUtilization"
  namespace           = "AWS/EC2"
  period              = 300
  statistic           = "Average"
  threshold           = 85
  alarm_description   = "CPU > 85% pendant 15 min — probable surcharge scans Prowler"
  alarm_actions       = []  # Ajouter un SNS topic ici pour alertes email

  dimensions = {
    InstanceId = aws_instance.nimbusscan.id
  }

  tags = { Name = "${local.name_prefix}-alarm-cpu" }
}

resource "aws_cloudwatch_metric_alarm" "mem_low" {
  alarm_name          = "${local.name_prefix}-status-check"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "StatusCheckFailed"
  namespace           = "AWS/EC2"
  period              = 60
  statistic           = "Maximum"
  threshold           = 0
  alarm_description   = "Status check EC2 échoué — instance peut-être down"
  alarm_actions       = []

  dimensions = {
    InstanceId = aws_instance.nimbusscan.id
  }

  tags = { Name = "${local.name_prefix}-alarm-status" }
}
