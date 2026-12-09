# One-time n8n setup: imports the credentials (Postgres + Gemini) and all SmileCare workflows,
# then activates them. Run from the project folder after `docker compose up -d`:
#
#   powershell -ExecutionPolicy Bypass -File scripts\setup-n8n.ps1
#
# Safe to run again (workflows and credentials keep fixed ids, so they are updated, not duplicated).

$ErrorActionPreference = "Continue"
$root = Split-Path $PSScriptRoot -Parent
Set-Location $root

# --- read .env ---------------------------------------------------------------
$cfg = @{}
if (Test-Path "$root\.env") {
  foreach ($line in Get-Content "$root\.env") {
    if ($line -match '^\s*([A-Z0-9_]+)\s*=\s*(.*)\s*$') { $cfg[$matches[1]] = $matches[2].Trim('"', "'") }
  }
}
function Get-Cfg($name, $default) { if ($cfg[$name]) { $cfg[$name] } else { $default } }

# --- credentials ---------------------------------------------------------------
$creds = @(
  [ordered]@{
    id   = "smilecarePostgres"
    name = "SmileCare Postgres"
    type = "postgres"
    data = [ordered]@{
      host     = "postgres"
      port     = 5432
      database = (Get-Cfg "POSTGRES_DB" "smilecare")
      user     = (Get-Cfg "POSTGRES_USER" "smilecare")
      password = (Get-Cfg "POSTGRES_PASSWORD" "smilecare")
      ssl      = "disable"
    }
  }
)

Write-Host "Waiting for n8n..." -ForegroundColor Cyan
for ($i = 0; $i -lt 60; $i++) {
  try { if ((Invoke-WebRequest -UseBasicParsing "http://localhost:5678/healthz" -TimeoutSec 3).StatusCode -eq 200) { break } } catch {}
  Start-Sleep -Seconds 2
}

function Test-N8nCredential($id) {
  $out = docker compose exec -T n8n n8n export:credentials --id=$id --output=/tmp/chk.json 2>&1 | Out-String
  return -not ($out -match 'No credentials found')
}

# Gemini: imported from .env, or a placeholder you fill in later in the n8n UI.
$gemini = Get-Cfg "GEMINI_API_KEY" ""
if ($gemini -or -not (Test-N8nCredential "smilecareGemini")) {
  if (-not $gemini) { Write-Warning "GEMINI_API_KEY is empty: created a placeholder credential. Paste your key in n8n > Credentials > 'Google Gemini (SmileCare)'." }
  $creds += [ordered]@{
    id   = "smilecareGemini"
    name = "Google Gemini (SmileCare)"
    type = "googlePalmApi"
    data = [ordered]@{ host = "https://generativelanguage.googleapis.com"; apiKey = $(if ($gemini) { $gemini } else { "PASTE-YOUR-GEMINI-API-KEY" }) }
  }
}

# Google Sheets: OAuth must be connected in the UI, so only create an empty placeholder once
# (n8n refuses to activate a workflow whose credential does not exist).
if (-not (Test-N8nCredential "smilecareSheets")) {
  $creds += [ordered]@{
    id   = "smilecareSheets"
    name = "Google Sheets (SmileCare)"
    type = "googleSheetsOAuth2Api"
    data = [ordered]@{ clientId = ""; clientSecret = "" }
  }
}

$tmp = Join-Path $env:TEMP "smilecare-creds.json"
[IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject $creds -Depth 6))   # UTF-8 without BOM

Write-Host "Importing credentials..." -ForegroundColor Cyan
docker compose cp $tmp n8n:/tmp/smilecare-creds.json 2>&1 | Out-Null
docker compose exec -T n8n n8n import:credentials --input=/tmp/smilecare-creds.json 2>&1 | Where-Object { "$_" -notmatch 'license SDK' }
docker compose exec -T -u root n8n rm -f /tmp/smilecare-creds.json
Remove-Item $tmp -Force

Write-Host "Importing workflows..." -ForegroundColor Cyan
docker compose exec -T n8n n8n import:workflow --separate --input=/workflows 2>&1 | Where-Object { "$_" -notmatch 'license SDK' }

Write-Host "Activating workflows..." -ForegroundColor Cyan
$ids = "SmileCareWf01Lead", "SmileCareWf02Ctxt", "SmileCareWf03Vapi", "SmileCareWf04Wapp", "SmileCareWf05Shet", "SmileCareWf06Brd"
foreach ($id in $ids) {
  docker compose exec -T n8n n8n publish:workflow --id=$id 2>&1 | Where-Object { "$_" -notmatch 'license SDK' } | ForEach-Object { "  $_" }
}

Write-Host "Restarting n8n so the webhooks go live..." -ForegroundColor Cyan
docker compose restart n8n 2>&1 | Out-Null
Write-Host "Done. Open http://localhost:5678 (n8n), http://localhost:8080 (site), http://localhost:8080/crm.html (CRM)." -ForegroundColor Green
