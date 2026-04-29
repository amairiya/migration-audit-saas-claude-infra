###############################################################################
# s3.tf — Bucket S3 logs conteneurs (hiérarchie date quotidienne)
#
# Structure des objets :
#   logs/
#   └── YYYY/
#       └── MM/
#           └── DD/
#               └── HH/
#                   └── CONTAINER_NAME/
#                       └── container.log.gz
#
# Exemple :
#   logs/2025/04/29/23/nimbusscan-api/container.log.gz
#   logs/2025/04/29/23/nimbusscan-worker/container.log.gz
#   logs/2025/04/29/23/nimbusscan-keycloak/container.log.gz
###############################################################################

resource "aws_s3_bucket" "logs" {
  bucket        = local.bucket_name
  force_destroy = true # Permet destroy même si bucket non vide (test env)

  tags = { Name = "${local.name_prefix}-logs", Purpose = "container-logs" }
}

# ── Versioning ────────────────────────────────────────────────────────────────

resource "aws_s3_bucket_versioning" "logs" {
  bucket = aws_s3_bucket.logs.id
  versioning_configuration {
    status = "Enabled"
  }
}

# ── Encryption at rest (SSE-S3) ───────────────────────────────────────────────

resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

# ── Bloquer tout accès public ─────────────────────────────────────────────────

resource "aws_s3_bucket_public_access_block" "logs" {
  bucket                  = aws_s3_bucket.logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ── Lifecycle : rotation automatique des logs ─────────────────────────────────

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id

  # Logs récents (< 90 jours) — Standard
  rule {
    id     = "logs-standard-active"
    status = "Enabled"

    filter {
      prefix = "logs/"
    }

    # Transition vers IA après 30 jours (moins cher, accès rare)
    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }

    # Archivage Glacier après N jours (configurable)
    transition {
      days          = var.log_glacier_days
      storage_class = "GLACIER_IR" # Glacier Instant Retrieval
    }

    # Suppression définitive après 3 ans
    expiration {
      days = 1095
    }

    # Nettoyer les anciennes versions
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }

  # Nettoyage des uploads multipart incomplets
  rule {
    id     = "abort-incomplete-multipart"
    status = "Enabled"
    filter { prefix = "" }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# ── Bucket Policy : accès uniquement depuis l'instance EC2 ────────────────────

resource "aws_s3_bucket_policy" "logs" {
  bucket = aws_s3_bucket.logs.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AllowEC2RoleAccess"
        Effect = "Allow"
        Principal = {
          AWS = aws_iam_role.ec2_nimbusscan.arn
        }
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:PutObjectAcl",
          "s3:ListBucket",
          "s3:GetBucketLocation"
        ]
        Resource = [
          aws_s3_bucket.logs.arn,
          "${aws_s3_bucket.logs.arn}/*"
        ]
      },
      {
        Sid    = "DenyInsecureTransport"
        Effect = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          aws_s3_bucket.logs.arn,
          "${aws_s3_bucket.logs.arn}/*"
        ]
        Condition = {
          Bool = { "aws:SecureTransport" = "false" }
        }
      }
    ]
  })

  depends_on = [aws_s3_bucket_public_access_block.logs]
}
