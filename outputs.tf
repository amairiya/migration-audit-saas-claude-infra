###############################################################################
# outputs.tf — Valeurs exportées après terraform apply
###############################################################################

output "elastic_ip" {
  description = "IP publique statique (EIP) — Frontend NimbusScan"
  value       = aws_eip.nimbusscan.public_ip
}

output "instance_id" {
  description = "ID de l'instance EC2"
  value       = aws_instance.nimbusscan.id
}

output "instance_type" {
  description = "Type d'instance déployée"
  value       = aws_instance.nimbusscan.instance_type
}

output "availability_zone" {
  description = "Zone de disponibilité"
  value       = aws_instance.nimbusscan.availability_zone
}

output "frontend_url" {
  description = "URL d'accès au frontend NimbusScan"
  value       = var.app_domain != "" ? "http://${var.app_domain}" : "http://${aws_eip.nimbusscan.public_ip}:3000"
}

output "keycloak_url" {
  description = "URL Keycloak Admin Console"
  value       = "http://${aws_eip.nimbusscan.public_ip}:8080"
}

output "keycloak_admin_url" {
  description = "URL Keycloak Admin Console (chemin direct)"
  value       = "http://${aws_eip.nimbusscan.public_ip}:8080/admin"
}

output "ssh_command" {
  description = "Commande SSH pour se connecter à l'instance"
  value       = var.key_pair_name == "" ? "ssh -i nimbusscan-key.pem ubuntu@${aws_eip.nimbusscan.public_ip}" : "ssh -i <votre-cle>.pem ubuntu@${aws_eip.nimbusscan.public_ip}"
}

output "ssm_command" {
  description = "Commande AWS SSM Session Manager (sans SSH, sans port 22)"
  value       = "aws ssm start-session --target ${aws_instance.nimbusscan.id} --region ${var.aws_region}"
}

output "s3_logs_bucket" {
  description = "Nom du bucket S3 pour les logs des conteneurs"
  value       = aws_s3_bucket.logs.id
}

output "s3_logs_bucket_arn" {
  description = "ARN du bucket S3"
  value       = aws_s3_bucket.logs.arn
}

output "s3_logs_hierarchy" {
  description = "Structure hiérarchique des logs dans S3"
  value       = "s3://${aws_s3_bucket.logs.id}/logs/YYYY/MM/DD/HH/CONTAINER_NAME/container.log.gz"
}

output "s3_browse_command" {
  description = "Commande pour lister les logs S3 du jour"
  value       = "aws s3 ls s3://${aws_s3_bucket.logs.id}/logs/$(date +%Y/%m/%d)/ --recursive"
}

output "iam_role_arn" {
  description = "ARN du rôle IAM EC2"
  value       = aws_iam_role.ec2_nimbusscan.arn
}

output "security_group_id" {
  description = "ID du Security Group"
  value       = aws_security_group.nimbusscan.id
}

output "private_key_path" {
  description = "Chemin vers la clé privée SSH (si générée par Terraform)"
  value       = var.key_pair_name == "" ? "${path.module}/nimbusscan-key.pem" : "N/A — clé existante utilisée"
}

output "bootstrap_log_command" {
  description = "Commande pour vérifier le bootstrap cloud-init"
  value       = "ssh ubuntu@${aws_eip.nimbusscan.public_ip} 'tail -50 /var/log/nimbusscan-bootstrap.log'"
}

output "nimbusscan_start_command" {
  description = "Commande pour démarrer le stack après bootstrap"
  value       = "ssh ubuntu@${aws_eip.nimbusscan.public_ip} 'cd /opt/nimbusscan && nimbusscan start'"
}

output "cost_estimate_monthly" {
  description = "Estimation coût mensuel (USD)"
  value = {
    ec2_t3a_xlarge  = "~$134/mois (On-Demand ca-central-1)"
    ebs_gp3_80gb    = "~$7/mois"
    eip             = "~$3.5/mois (si instance arrêtée)"
    s3_logs         = "~$1-3/mois selon volume"
    data_transfer   = "~$5-15/mois"
    total_estimated = "~$150-165/mois"
    savings_tip     = "Reserved Instance 1 an → ~$85/mois (-37%)"
  }
}
