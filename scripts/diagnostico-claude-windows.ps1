<#
    diagnostico-claude-windows.ps1
    Coleta o estado da instalacao do Claude no Windows e imprime um resumo
    curto, que cabe num print de tela.

    ESTE SCRIPT NAO ALTERA NADA. So le e mostra.

    COMO USAR
      1. Menu Iniciar -> "PowerShell" -> botao direito -> Executar como administrador
      2. Cole:
         Set-ExecutionPolicy -Scope Process Bypass -Force; & "$HOME\Downloads\diagnostico-claude-windows.ps1"
#>

$ErrorActionPreference = 'SilentlyContinue'

function Linha($rotulo, $valor, $cor = 'White') {
    Write-Host ("  {0,-24}" -f $rotulo) -NoNewline -ForegroundColor DarkGray
    Write-Host $valor -ForegroundColor $cor
}

Write-Host ""
Write-Host "===== DIAGNOSTICO CLAUDE / WINDOWS =====" -ForegroundColor Cyan
Write-Host ""

# ---------------------------------------------------------------- sistema
$os = Get-CimInstance Win32_OperatingSystem
Linha "Windows" "$($os.Caption) build $($os.BuildNumber)"

$elev = ([Security.Principal.WindowsPrincipal] `
         [Security.Principal.WindowsIdentity]::GetCurrent()
        ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($elev) { Linha "Administrador" "SIM" 'Green' }
else       { Linha "Administrador" "NAO -- reabra como admin, senao o resto vem errado" 'Red' }

$vmp = (Get-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform).State
if (-not $vmp) { $vmp = "(nao consegui ler)" }
Linha "VirtualMachinePlatform" $vmp $(if ($vmp -eq 'Enabled') { 'Green' } else { 'Yellow' })

$unlock = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock"
Linha "Sideloading" $(if ($unlock.AllowAllTrustedApps -eq 1) { "liberado" } else { "padrao" })

Write-Host ""

# -------------------------------------------------------- pacotes e servico
$pk = @(Get-AppxPackage -AllUsers *Claude*)
if ($pk.Count) {
    Linha "Pacotes Claude" "$($pk.Count) PRESENTE(S) -- e isto que trava o AddPackage" 'Red'
    $pk | ForEach-Object { Write-Host "      - $($_.PackageFullName)  [$($_.Status)]" -ForegroundColor Yellow }
} else {
    Linha "Pacotes Claude" "nenhum (ok)" 'Green'
}

$pv = @(Get-AppxProvisionedPackage -Online | Where-Object { $_.DisplayName -like '*Claude*' })
Linha "Provisionados" $(if ($pv.Count) { "$($pv.Count) presente(s)" } else { "nenhum (ok)" }) `
                      $(if ($pv.Count) { 'Red' } else { 'Green' })

$svc = Get-Service CoworkVMService
Linha "CoworkVMService" $(if ($svc) { "EXISTE ($($svc.Status))" } else { "nao existe (ok)" }) `
                        $(if ($svc) { 'Red' } else { 'Green' })

Write-Host ""

# ---------------------------------------------------------- restos em disco
$msix = @(Get-ChildItem "$env:TEMP\Claude-*.msix")
$mb   = if ($msix.Count) { [math]::Round(($msix | Measure-Object Length -Sum).Sum / 1MB) } else { 0 }
Linha "MSIX orfaos no Temp" "$($msix.Count) arquivo(s), $mb MB"
Linha "LOCALAPPDATA\AnthropicClaude" $(if (Test-Path "$env:LOCALAPPDATA\AnthropicClaude") { "existe" } else { "nao existe" })
Linha "APPDATA\Claude"               $(if (Test-Path "$env:APPDATA\Claude")               { "existe" } else { "nao existe" })

Write-Host ""

# ------------------------------------------------- ultimo erro do instalador
Write-Host "  -- ultimas falhas no ClaudeSetup.log --" -ForegroundColor Cyan
$logPath = "$env:LOCALAPPDATA\Temp\ClaudeSetup.log"
if (Test-Path $logPath) {
    $errs = Get-Content $logPath | Select-String -Pattern 'failed|rejected|Acesso negado|0x8' | Select-Object -Last 6
    if ($errs) { $errs | ForEach-Object { Write-Host "     $($_.Line.Trim())" -ForegroundColor Yellow } }
    else       { Write-Host "     nenhuma linha de erro (bom sinal)" -ForegroundColor Green }
} else {
    Write-Host "     log nao encontrado -- talvez ainda nao tenha tentado instalar" -ForegroundColor DarkGray
}

Write-Host ""

# --------------------------------------- event log do Appx (a causa profunda)
Write-Host "  -- erros recentes do AppXDeploymentServer --" -ForegroundColor Cyan
$ev = Get-WinEvent -LogName 'Microsoft-Windows-AppXDeploymentServer/Operational' -MaxEvents 80 |
      Where-Object { $_.Level -eq 1 -or $_.Level -eq 2 } | Select-Object -First 4
if ($ev) {
    $ev | ForEach-Object {
        $msg = ($_.Message -split "`r?`n")[0]
        if ($msg.Length -gt 140) { $msg = $msg.Substring(0, 140) + "..." }
        Write-Host "     [$($_.TimeCreated.ToString('dd/MM HH:mm'))] $msg" -ForegroundColor Yellow
    }
} else {
    Write-Host "     nenhum erro recente (bom sinal)" -ForegroundColor Green
}

Write-Host ""
Write-Host "  Tire um print desta tela e mande." -ForegroundColor Cyan
Write-Host ""
