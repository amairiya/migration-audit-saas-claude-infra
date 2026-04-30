# NimbusScan — deploy.ps1 (Windows PowerShell, sans domaine)
# Usage : .\deploy.ps1          → deployer
#         .\deploy.ps1 -Destroy → detruire
param([switch]$Destroy, [switch]$PlanOnly)
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Step  { param($m) Write-Host "`n==> $m" -ForegroundColor Cyan }
function Ok    { param($m) Write-Host "  OK  $m" -ForegroundColor Green }
function Warn  { param($m) Write-Host "  WARN $m" -ForegroundColor Yellow }
function Fail  { param($m) Write-Host "  FAIL $m" -ForegroundColor Red; exit 1 }

# ── Prerequis ──────────────────────────────────────────────────────────────────
Step "Checking prerequisites"
if (-not (Get-Command terraform -EA SilentlyContinue)) { Fail "Terraform not found. Run: winget install HashiCorp.Terraform" }
if (-not (Get-Command aws       -EA SilentlyContinue)) { Fail "AWS CLI not found.   Run: winget install Amazon.AWSCLI" }
try { $id = aws sts get-caller-identity | ConvertFrom-Json; Ok "AWS: $($id.Arn)" }
catch { Fail "AWS not configured. Run: aws configure" }

# ── Verifier tfvars ────────────────────────────────────────────────────────────
$tv = Get-Content terraform.tfvars -Raw
if ($tv -match "X\.X\.X\.X")        { Fail "Remplir my_ip dans terraform.tfvars" }
if ($tv -match "AAAA_COLLER_ICI")   { Fail "Remplir ssh_public_key dans terraform.tfvars" }
Ok "terraform.tfvars OK"

# ── Afficher votre IP actuelle ─────────────────────────────────────────────────
Step "Your current public IP"
try { $ip = Invoke-RestMethod https://ifconfig.me -TimeoutSec 5; Ok "Current IP: $ip/32" }
catch { Warn "Could not detect IP" }

# ── SSM check (optionnel) ──────────────────────────────────────────────────────
Step "SSM Parameters (optional — needed for SMTP + GitHub deploy)"
$region = "ca-central-1"
foreach ($p in @("/nimbusscan/github-deploy-key","/nimbusscan/smtp-user","/nimbusscan/smtp-password")) {
    try { aws ssm get-parameter --name $p --region $region | Out-Null; Ok "$p exists" }
    catch { Warn "$p missing (optional — configure manually on EC2 if needed)" }
}

# ── Terraform ─────────────────────────────────────────────────────────────────
Step "terraform init"
terraform init -upgrade
if ($LASTEXITCODE -ne 0) { Fail "init failed" }

Step "terraform plan"
terraform plan -out tfplan
if ($LASTEXITCODE -ne 0) { Fail "plan failed" }
if ($PlanOnly) { Ok "Plan only — done."; exit 0 }

if ($Destroy) {
    $c = Read-Host "Type 'destroy' to confirm deletion of ALL resources"
    if ($c -ne "destroy") { Ok "Cancelled."; exit 0 }
    terraform destroy -auto-approve
    exit 0
}

Step "terraform apply"
terraform apply tfplan
if ($LASTEXITCODE -ne 0) { Fail "apply failed" }

# ── Outputs ───────────────────────────────────────────────────────────────────
Step "Done"
$o = terraform output -json | ConvertFrom-Json
$eip = $o.public_ip.value

Write-Host ""
Write-Host "  ┌──────────────────────────────────────────────────────────┐" -ForegroundColor Green
Write-Host "  │  NimbusScan deployed!                                    │" -ForegroundColor Green
Write-Host "  │  App       : http://$eip                      " -ForegroundColor Green
Write-Host "  │  Keycloak  : http://$($eip):8080/admin  (your IP only)" -ForegroundColor Green
Write-Host "  │  SSH       : ssh -i ~\.ssh\nimbusscan_demo ubuntu@$eip" -ForegroundColor Green
Write-Host "  │  S3 logs   : $($o.s3_logs.value)              " -ForegroundColor Green
Write-Host "  └──────────────────────────────────────────────────────────┘" -ForegroundColor Green
Write-Host ""
Write-Host "  Wait ~10 min for bootstrap, then check:"
Write-Host "  ssh -i `$env:USERPROFILE\.ssh\nimbusscan_demo ubuntu@$eip"
Write-Host "  sudo tail -f /var/log/nimbusscan-init.log"
