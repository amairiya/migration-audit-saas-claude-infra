###############################################################################
# keypair.tf — Génération automatique de la clé SSH si non fournie
###############################################################################

# Génère une clé RSA 4096 bits si aucune key pair n'est fournie
resource "tls_private_key" "nimbusscan" {
  count     = var.key_pair_name == "" ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "aws_key_pair" "nimbusscan" {
  count      = var.key_pair_name == "" ? 1 : 0
  key_name   = "${local.name_prefix}-key"
  public_key = tls_private_key.nimbusscan[0].public_key_openssh
}

# Sauvegarde la clé privée localement
resource "local_file" "private_key" {
  count           = var.key_pair_name == "" ? 1 : 0
  content         = tls_private_key.nimbusscan[0].private_key_pem
  filename        = "${path.module}/nimbusscan-key.pem"
  file_permission = "0600"
}

locals {
  key_pair_name_resolved = var.key_pair_name != "" ? var.key_pair_name : aws_key_pair.nimbusscan[0].key_name
}
