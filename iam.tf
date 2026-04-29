###############################################################################
# iam.tf — IAM Role EC2 + S3 logs (least-privilege)
###############################################################################

# ── Instance Profile pour l'EC2 ───────────────────────────────────────────────

resource "aws_iam_role" "ec2_nimbusscan" {
  name        = "${local.name_prefix}-ec2-role"
  description = "Role IAM EC2 NimbusScan — acces S3 logs + SSM Session Manager"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# ── Policy S3 Logs (écriture uniquement sur le bucket dédié) ──────────────────

resource "aws_iam_role_policy" "s3_logs" {
  name = "nimbusscan-s3-logs-write"
  role = aws_iam_role.ec2_nimbusscan.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "S3LogsWrite"
        Effect = "Allow"
        Action = [
          "s3:PutObject",
          "s3:PutObjectAcl",
          "s3:GetObject",
          "s3:ListBucket",
          "s3:GetBucketLocation"
        ]
        Resource = [
          aws_s3_bucket.logs.arn,
          "${aws_s3_bucket.logs.arn}/*"
        ]
      },
      {
        Sid    = "S3ListAll"
        Effect = "Allow"
        Action = ["s3:ListAllMyBuckets"]
        Resource = "*"
      }
    ]
  })
}

# ── SSM Session Manager (accès shell sans SSH public) ─────────────────────────

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.ec2_nimbusscan.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# ── CloudWatch Agent (métriques EC2 détaillées) ───────────────────────────────

resource "aws_iam_role_policy_attachment" "cloudwatch" {
  role       = aws_iam_role.ec2_nimbusscan.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

# ── Instance Profile ──────────────────────────────────────────────────────────

resource "aws_iam_instance_profile" "ec2_nimbusscan" {
  name = "${local.name_prefix}-ec2-profile"
  role = aws_iam_role.ec2_nimbusscan.name
}
