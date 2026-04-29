###############################################################################
# security_groups.tf — NimbusScan EC2
###############################################################################

resource "aws_security_group" "nimbusscan" {
  name        = "${local.name_prefix}-sg"
  description = "NimbusScan EC2 — controle acces entrant/sortant"
  vpc_id      = data.aws_vpc.target.id

  # ── Entrant ───────────────────────────────────────────────────────────────

  # SSH (22)
  ingress {
    description = "SSH admin"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = var.allowed_ssh_cidrs
  }

  # HTTP (80)
  ingress {
    description = "HTTP"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = var.allowed_app_cidrs
  }

  # HTTPS (443)
  ingress {
    description = "HTTPS"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = var.allowed_app_cidrs
  }

  # Frontend React (3000)
  ingress {
    description = "Frontend NimbusScan port 3000"
    from_port   = 3000
    to_port     = 3000
    protocol    = "tcp"
    cidr_blocks = var.allowed_app_cidrs
  }

  # Keycloak Admin (8080)
  ingress {
    description = "Keycloak admin console"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = var.allowed_keycloak_cidrs
  }

  # ── Sortant ────────────────────────────────────────────────────────────────
  egress {
    description = "Tout le trafic sortant — Docker pull, AWS API, Prowler"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${local.name_prefix}-sg" }
}
