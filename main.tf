terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.0" }
  }
}

provider "aws" { region = var.aws_region }

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"]
  filter { name = "name",                values = ["ubuntu/images/hvm-ssd/ubuntu-*-24.04-amd64-server-*"] }
  filter { name = "virtualization-type", values = ["hvm"] }
}

# ── S3 : logs containers + backups postgres ───────────────────────────────────
resource "aws_s3_bucket" "logs" {
  bucket        = "${var.project_name}-logs-${random_id.suffix.hex}"
  force_destroy = true
  tags          = local.tags
}
resource "aws_s3_bucket" "backups" {
  bucket        = "${var.project_name}-backups-${random_id.suffix.hex}"
  force_destroy = true
  tags          = local.tags
}
resource "random_id" "suffix" { byte_length = 4 }

resource "aws_s3_bucket_public_access_block" "logs"    { bucket = aws_s3_bucket.logs.id;    block_public_acls = true; block_public_policy = true; ignore_public_acls = true; restrict_public_buckets = true }
resource "aws_s3_bucket_public_access_block" "backups" { bucket = aws_s3_bucket.backups.id; block_public_acls = true; block_public_policy = true; ignore_public_acls = true; restrict_public_buckets = true }

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule { id = "expire"; status = "Enabled"; expiration { days = 30 }; filter { prefix = "" } }
}
resource "aws_s3_bucket_lifecycle_configuration" "backups" {
  bucket = aws_s3_bucket.backups.id
  rule { id = "expire"; status = "Enabled"; expiration { days = 90 }; filter { prefix = "" } }
}

# ── IAM : EC2 → S3 write only ─────────────────────────────────────────────────
resource "aws_iam_role" "ec2" {
  name = "${var.project_name}-ec2-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
  tags = local.tags
}
resource "aws_iam_role_policy" "s3" {
  name = "s3-write"
  role = aws_iam_role.ec2.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:PutObject","s3:GetObject","s3:ListBucket"]
      Resource = [aws_s3_bucket.logs.arn,"${aws_s3_bucket.logs.arn}/*",aws_s3_bucket.backups.arn,"${aws_s3_bucket.backups.arn}/*"]
    }]
  })
}
resource "aws_iam_instance_profile" "ec2" {
  name = "${var.project_name}-ec2-profile"
  role = aws_iam_role.ec2.name
}

# ── Security Group ─────────────────────────────────────────────────────────────
resource "aws_default_vpc" "default" {}

resource "aws_security_group" "nimbusscan" {
  name   = "${var.project_name}-sg"
  vpc_id = aws_default_vpc.default.id

  # HTTP public (app via IP directe)
  ingress { from_port = 80;   to_port = 80;   protocol = "tcp"; cidr_blocks = ["0.0.0.0/0"] }

  # SSH — votre IP seulement
  ingress { from_port = 22;   to_port = 22;   protocol = "tcp"; cidr_blocks = [var.my_ip] }

  # Keycloak admin — votre IP seulement
  ingress { from_port = 8080; to_port = 8080; protocol = "tcp"; cidr_blocks = [var.my_ip] }

  # Tout sortant (Prowler → AWS/Azure/GCP APIs)
  egress { from_port = 0; to_port = 0; protocol = "-1"; cidr_blocks = ["0.0.0.0/0"] }

  tags = local.tags
}

# ── Elastic IP statique ────────────────────────────────────────────────────────
resource "aws_eip" "nimbusscan" {
  domain = "vpc"
  tags   = merge(local.tags, { Name = "${var.project_name}-eip" })
}
resource "aws_eip_association" "nimbusscan" {
  instance_id   = aws_instance.nimbusscan.id
  allocation_id = aws_eip.nimbusscan.id
}

# ── SSH Key ────────────────────────────────────────────────────────────────────
resource "aws_key_pair" "nimbusscan" {
  key_name   = "${var.project_name}-key"
  public_key = var.ssh_public_key
}

# ── EBS data volume ────────────────────────────────────────────────────────────
resource "aws_ebs_volume" "data" {
  availability_zone = aws_instance.nimbusscan.availability_zone
  size              = 60
  type              = "gp3"
  encrypted         = true
  tags              = merge(local.tags, { Name = "${var.project_name}-data" })
}
resource "aws_volume_attachment" "data" {
  device_name  = "/dev/xvdf"
  volume_id    = aws_ebs_volume.data.id
  instance_id  = aws_instance.nimbusscan.id
}

# ── EC2 ────────────────────────────────────────────────────────────────────────
resource "aws_instance" "nimbusscan" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = "c6a.xlarge"
  key_name               = aws_key_pair.nimbusscan.key_name
  vpc_security_group_ids = [aws_security_group.nimbusscan.id]
  iam_instance_profile   = aws_iam_instance_profile.ec2.name

  root_block_device {
    volume_type = "gp3"
    volume_size = 20
    encrypted   = true
  }

  user_data = base64encode(templatefile("${path.module}/user_data.sh", {
    github_repo      = var.github_repo
    s3_logs          = aws_s3_bucket.logs.bucket
    s3_backups       = aws_s3_bucket.backups.bucket
    aws_region       = var.aws_region
  }))

  tags = merge(local.tags, { Name = var.project_name })
  lifecycle { ignore_changes = [ami, user_data] }
}

locals {
  tags = { Project = var.project_name, ManagedBy = "terraform" }
}
