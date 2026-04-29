###############################################################################
#  NimbusScan — Deploiement EC2 Phase 1 (MVP / Test)
#
#  Architecture:
#    1 x EC2 t3a.xlarge  (4 vCPU / 16 GB RAM)  — docker-compose complet
#    1 x EIP             (Elastic IP statique)   — frontend accessible
#    1 x EBS gp3 80 GB   (OS + Docker + donnees)
#    1 x S3 bucket       (logs quotidiens par conteneur, hierarchie date)
#    1 x IAM Role EC2    (acces S3 uniquement, least-privilege)
#    Security Group       (80/443/22/3000/8080 + outbound full)
#
#  Dimensionnement pour 2 scans Prowler concurrents:
#    Services base  : ~2.6 GB RAM  / 2   vCPU
#    Prowler x2     : ~3.0 GB RAM  / 2   vCPU
#    OS + Docker    : ~1.0 GB RAM  / 0.5 vCPU
#    Buffer         : ~0.9 GB RAM
#    ─────────────────────────────────
#    TOTAL          : ~7.5 GB RAM  / 4.5 vCPU  -> t3a.xlarge (16GB/4vCPU) OK
#
#  Log S3 (timer systemd quotidien 23h55 UTC):
#    s3://BUCKET/logs/YYYY/MM/DD/HH/CONTAINER_NAME/container.log.gz
#
###############################################################################

terraform {
  required_version = ">= 1.6.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.40"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

###############################################################################
# PROVIDER
###############################################################################

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "nimbusscan"
      Environment = var.environment
      ManagedBy   = "terraform"
      Owner       = var.owner_email
    }
  }
}

###############################################################################
# DATA SOURCES
###############################################################################

# Derniere AMI Ubuntu 24.04 LTS (x86_64)
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical officiel

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

# VPC cible (par defaut si vpc_id vide)
data "aws_vpc" "target" {
  default = var.vpc_id == "" ? true : false
  id      = var.vpc_id != "" ? var.vpc_id : null
}

# Premier subnet public disponible
data "aws_subnets" "public" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.target.id]
  }
}

data "aws_subnet" "first" {
  id = tolist(data.aws_subnets.public.ids)[0]
}

###############################################################################
# LOCALS
###############################################################################

locals {
  name_prefix = "nimbusscan-${var.environment}"
  bucket_name = "${local.name_prefix}-logs-${random_id.suffix.hex}"
  subnet_id   = data.aws_subnet.first.id
}

resource "random_id" "suffix" {
  byte_length = 4
}
