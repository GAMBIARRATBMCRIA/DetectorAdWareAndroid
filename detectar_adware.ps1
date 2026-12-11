# detectar_adware.ps1
# Detecta e remove adware Android via ADB
# Uso: .\detectar_adware.ps1 [-AdbPath "caminho\para\adb.exe"]

param(
    [string]$AdbPath = "$PSScriptRoot\platform-tools\adb.exe"
)

# --- Helpers ---

function Run-Adb {
    param([string[]]$Args)
    & $AdbPath @Args 2>$null
}

function Write-Header {
    param([string]$Text)
    Write-Host ""
    Write-Host "=== $Text ===" -ForegroundColor Cyan
}

# --- 1. Verificar ADB ---

Write-Header "Verificando ADB"
if (-not (Test-Path $AdbPath)) {
    Write-Host "ERRO: adb.exe nao encontrado em: $AdbPath" -ForegroundColor Red
    Write-Host "Baixe em: https://developer.android.com/tools/releases/platform-tools"
    exit 1
}
$ver = Run-Adb "version"
Write-Host $ver[0]

# --- 2. Verificar dispositivo ---

Write-Header "Verificando dispositivo conectado"
$devices = Run-Adb "devices"
$connected = $devices | Where-Object { $_ -match "device$" }
if (-not $connected) {
    $unauth = $devices | Where-Object { $_ -match "unauthorized" }
    if ($unauth) {
        Write-Host "Dispositivo encontrado mas nao autorizado." -ForegroundColor Yellow
        Write-Host "Aceite a solicitacao de depuracao USB no celular e pressione Enter."
        Read-Host
        $devices = Run-Adb "devices"
        $connected = $devices | Where-Object { $_ -match "device$" }
    }
    if (-not $connected) {
        Write-Host "ERRO: Nenhum dispositivo conectado." -ForegroundColor Red
        exit 1
    }
}
Write-Host "Dispositivo conectado." -ForegroundColor Green

# --- 3. Apps com permissao de overlay ---

Write-Header "Apps com permissao SYSTEM_ALERT_WINDOW (allow)"
$overlayApps = Run-Adb "shell","appops","query-op","SYSTEM_ALERT_WINDOW","allow"
$overlayApps | ForEach-Object { Write-Host "  $_" }

# --- 4. Apps de terceiros ---

Write-Header "Apps de terceiros instalados"
$thirdParty = Run-Adb "shell","pm","list","packages","-3"
$thirdParty = $thirdParty | ForEach-Object { $_ -replace "package:", "" }
$thirdParty | ForEach-Object { Write-Host "  $_" }

# --- 5. Cruzar: terceiros com tentativa de overlay recente ---

Write-Header "Cruzando: tentativas de overlay por app de terceiro"

$results = @()
foreach ($pkg in $thirdParty) {
    $pkg = $pkg.Trim()
    if (-not $pkg) { continue }
    $op = Run-Adb "shell","appops","get",$pkg,"SYSTEM_ALERT_WINDOW" | Out-String
    if ($op -match "rejectTime=\+(\d+)") {
        $results += [PSCustomObject]@{
            Package     = $pkg
            RejectInfo  = $op.Trim()
        }
    } elseif ($op -match ": allow") {
        $results += [PSCustomObject]@{
            Package     = $pkg
            RejectInfo  = "PERMITIDO (allow)"
        }
    }
}

if ($results.Count -eq 0) {
    Write-Host "Nenhum app de terceiro com historico de overlay." -ForegroundColor Yellow
} else {
    $results | ForEach-Object {
        Write-Host "  $($_.Package)" -ForegroundColor Yellow
        Write-Host "    $($_.RejectInfo)"
    }
}

# --- 6. Detalhes dos suspeitos ---

Write-Header "Detalhes dos suspeitos (permissoes criticas)"

$criticalPerms = @(
    "RECEIVE_BOOT_COMPLETED","FOREGROUND_SERVICE","WAKE_LOCK",
    "INTERNET","AD_ID","SYSTEM_ALERT_WINDOW","ADSERVICES"
)

foreach ($item in $results) {
    $pkg = $item.Package.Trim()
    Write-Host ""
    Write-Host "  >> $pkg" -ForegroundColor Magenta

    $installTime = Run-Adb "shell","dumpsys","package",$pkg |
        Select-String "firstInstallTime|lastUpdateTime" |
        Select-Object -First 2
    $installTime | ForEach-Object { Write-Host "     $_" }

    $perms = Run-Adb "shell","dumpsys","package",$pkg |
        Select-String ($criticalPerms -join "|")
    $perms | Select-Object -First 15 | ForEach-Object { Write-Host "     $_" }
}

# --- 7. Monitorar overlay em tempo real ---

Write-Header "Monitoramento em tempo real de overlay"
Write-Host "Ligue a internet do celular e aguarde o ad aparecer."
Write-Host "Pressione Ctrl+C para parar o monitoramento."
Write-Host ""

$lastWindows = ""
$caught = $null

try {
    while ($true) {
        $windows = Run-Adb "shell","dumpsys","window","windows" | Out-String

        # Detecta janelas novas que nao sao sistema
        $newPkgs = $windows |
            Select-String "package=(?!com\.android|com\.google\.android\.inputmethod|com\.oplus|com\.coloros|com\.heytap|android$)(\S+)" -AllMatches |
            ForEach-Object { $_.Matches } |
            ForEach-Object { $_.Groups[1].Value } |
            Sort-Object -Unique

        $focusLine = $windows | Select-String "mCurrentFocus" | Out-String

        if ($windows -ne $lastWindows -and $newPkgs) {
            $ts = Get-Date -Format "HH:mm:ss"
            Write-Host "[$ts] Janelas ativas de apps nao-sistema:" -ForegroundColor Green
            $newPkgs | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow }

            # Capturar detalhes completos das janelas suspeitas
            $detalhes = $windows | Select-String "loamhollow|ttmd|puzzle|xplay|xgame|imib|verifier|familhao|$($newPkgs -join '|')"
            if ($detalhes) {
                Write-Host "  Detalhes:" -ForegroundColor Cyan
                $detalhes | Select-Object -First 10 | ForEach-Object { Write-Host "    $_" }
                $caught = $newPkgs
            }
            $lastWindows = $windows
        }

        Start-Sleep -Milliseconds 500
    }
} catch {
    # Ctrl+C
}

# --- 8. Desinstalar ---

if ($caught) {
    Write-Header "Pacotes capturados em overlay"
    $caught | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }

    Write-Host ""
    $resp = Read-Host "Desinstalar todos os pacotes capturados? (s/n)"
    if ($resp -eq "s") {
        foreach ($pkg in $caught) {
            Write-Host "Desinstalando $pkg ..." -NoNewline
            $r = Run-Adb "shell","pm","uninstall","-k","--user","0",$pkg
            if ($r -match "Success") {
                Write-Host " OK" -ForegroundColor Green
            } else {
                Write-Host " FALHOU: $r" -ForegroundColor Red
            }
        }
    }
} else {
    Write-Header "Nenhum overlay capturado"
    Write-Host "Nenhum app suspeito foi detectado criando overlay durante o monitoramento."
    Write-Host "Tente rodar novamente com o celular em uso e internet ativa."
}

Write-Host ""
Write-Host "Concluido." -ForegroundColor Green
