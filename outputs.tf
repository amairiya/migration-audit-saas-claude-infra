output "public_ip"    { value = aws_eip.nimbusscan.public_ip }
output "app_url"      { value = "http://${aws_eip.nimbusscan.public_ip}" }
output "keycloak_url" { value = "http://${aws_eip.nimbusscan.public_ip}:8080/admin" }
output "ssh"          { value = "ssh -i ~\\.ssh\\nimbusscan_demo ubuntu@${aws_eip.nimbusscan.public_ip}" }
output "s3_logs"      { value = aws_s3_bucket.logs.bucket }
output "s3_backups"   { value = aws_s3_bucket.backups.bucket }
