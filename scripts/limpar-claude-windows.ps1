<#
    limpar-claude-windows.ps1
    Limpa restos quebrados do Claude no Windows antes de reinstalar.
    Alvo: AddPackage falhando com 0x80073CF9 / 0x80073CF6.

    CAUSA CONFIRMADA (log do instalador, ago/2026):
      1. sobra um pacote Claude registrado que o Windows recusa remover
         ("Windows rejected data-preserving removal ... 0x80073CFA"), e o
         instalador cai para "in-place update" -> AddPackage falha; e
      2. sobra o servico CoworkVMService, que o instalador nao consegue
         apagar nem elevado ("could not open CoworkVMService: Acesso negado").
    Os passos 1 e 2 deste script atacam exatamente esses dois restos.
    REINICIAR depois e obrigatorio: remocao de servico so vale apos reboot.

    COMO USAR
      1. Menu Iniciar -> digite "PowerShell" -> botao direito -> "Executar como administrador"
      2. Cole a linha abaixo (ajuste o caminho se salvou em outra pasta):

         Set-ExecutionPolicy -Scope Process Bypass -Force; & "$HOME\Downloads\limpar-claude-windows.ps1"

    O script PERGUNTA antes de cada passo destrutivo e grava um log na Area de Trabalho.
    Use -Auto para nao perguntar nada, e -PularReparo para pular DISM/SFC (demorados).
#>

[CmdletBinding()]
param(
    [switch]$Auto,
    [switch]$PularReparo
)

$ErrorActionPreference = 'Continue'

function Titulo($texto) {
    Write-Host ""
    Write-Host ("=" * 68) -ForegroundColor DarkCyan
    Write-Host "  $texto" -ForegroundColor Cyan
    Write-Host ("=" * 68) -ForegroundColor DarkCyan
}

function Confirmar($pergunta) {
    if ($Auto) { return $true }
    $r = Read-Host "$pergunta [S/n]"
    return ($r -eq '' -or $r -match '^[sSyY]')
}

# ---------------------------------------------------------------- admin check
$identidade = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal  = New-Object Security.Principal.WindowsPrincipal($identidade)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "ERRO: rode este script no PowerShell aberto COMO ADMINISTRADOR." -ForegroundColor Red
    Write-Host "Menu Iniciar -> PowerShell -> botao direito -> Executar como administrador." -ForegroundColor Yellow
    exit 1
}

$log = Join-Path ([Environment]::GetFolderPath('Desktop')) ("claude-limpeza-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
try { Start-Transcript -Path $log -Force | Out-Null } catch { }
Write-Host "Log desta execucao: $log" -ForegroundColor DarkGray

# ------------------------------------------------- 1. inventario dos pacotes
Titulo "1/7  Procurando pacotes do Claude/Anthropic registrados"

$pacotes = @(Get-AppxPackage -AllUsers | Where-Object {
    $_.Name -match 'Claude|Anthropic' -or $_.Publisher -match 'Anthropic'
})

$familias = @()
if ($pacotes.Count -eq 0) {
    Write-Host "Nenhum pacote registrado encontrado (normal: o Claude oficial e instalador .exe, nao pacote de Store)." -ForegroundColor Green
} else {
    $pacotes | Select-Object Name, PackageFullName, PackageFamilyName, Status | Format-Table -AutoSize
    $familias = $pacotes.PackageFamilyName | Sort-Object -Unique

    if (Confirmar "Remover esses pacotes?") {
        foreach ($p in $pacotes) {
            Write-Host "  removendo $($p.PackageFullName) ..." -ForegroundColor Yellow
            try   { Remove-AppxPackage -AllUsers -Package $p.PackageFullName -ErrorAction Stop }
            catch { Write-Host "  falhou: $($_.Exception.Message)" -ForegroundColor Red }
        }
    }
}

# ------------------------------------- 2. pacotes provisionados (imagem do SO)
Titulo "2/7  Pacotes provisionados na imagem do Windows"

$prov = @(Get-AppxProvisionedPackage -Online | Where-Object {
    $_.DisplayName -match 'Claude|Anthropic'
})

if ($prov.Count -eq 0) {
    Write-Host "Nenhum pacote provisionado do Claude." -ForegroundColor Green
} else {
    $prov | Select-Object DisplayName, PackageName | Format-Table -AutoSize
    if (Confirmar "Remover os provisionados? (e o que costuma causar o 0x80073CF6 repetido)") {
        foreach ($pp in $prov) {
            Write-Host "  removendo $($pp.PackageName) ..." -ForegroundColor Yellow
            try   { Remove-AppxProvisionedPackage -Online -PackageName $pp.PackageName -ErrorAction Stop | Out-Null }
            catch { Write-Host "  falhou: $($_.Exception.Message)" -ForegroundColor Red }
        }
    }
}

# ------------------------------------------------------- 3. pastas residuais
Titulo "3/7  Pastas residuais"
Write-Host "ATENCAO: NAO apagamos %LOCALAPPDATA%\Packages nem %LOCALAPPDATA%\Temp inteiras." -ForegroundColor DarkGray
Write-Host "Packages guarda os dados de TODOS os apps de Store. So a subpasta do Claude sai." -ForegroundColor DarkGray

function Remover-Pasta($caminho, $descricao, $perguntar = $true) {
    if (-not (Test-Path -LiteralPath $caminho)) {
        Write-Host "  (nao existe) $caminho" -ForegroundColor DarkGray
        return
    }
    Write-Host "  encontrada: $caminho  -- $descricao" -ForegroundColor Yellow
    if ((-not $perguntar) -or (Confirmar "  apagar essa pasta?")) {
        try   { Remove-Item -LiteralPath $caminho -Recurse -Force -ErrorAction Stop; Write-Host "  apagada." -ForegroundColor Green }
        catch { Write-Host "  falhou: $($_.Exception.Message)" -ForegroundColor Red }
    }
}

# instalacao do app oficial (.exe)
Remover-Pasta "$env:LOCALAPPDATA\AnthropicClaude" "instalacao do app (sai na reinstalacao)"

# dados de usuario do app Electron: apaga configuracoes e login
Remover-Pasta "$env:APPDATA\Claude"          "sessao + claude_desktop_config.json (MCP) -- salve uma copia antes se usa MCP"
Remover-Pasta "$env:APPDATA\Anthropic"       "configuracoes e sessao do app -- vai precisar logar de novo"

# so as subpastas dos pacotes que achamos no passo 1
foreach ($f in $familias) {
    Remover-Pasta "$env:LOCALAPPDATA\Packages\$f" "dados do pacote $f"
}

# --------------------------------------------- 3.5 servico travado do Cowork
Titulo "4/7  Servico CoworkVMService (resto de instalacao anterior)"

$svc = Get-Service -Name 'CoworkVMService' -ErrorAction SilentlyContinue
$regSvc = "HKLM:\SYSTEM\CurrentControlSet\Services\CoworkVMService"

if (-not $svc -and -not (Test-Path $regSvc)) {
    Write-Host "Servico nao existe -- nada a fazer." -ForegroundColor Green
} else {
    if ($svc) { Write-Host "  encontrado: CoworkVMService (status $($svc.Status))" -ForegroundColor Yellow }
    else      { Write-Host "  encontrado so no registro (servico orfao)" -ForegroundColor Yellow }

    if (Confirmar "Remover o CoworkVMService? (e o que trava o AddPackage)") {
        & sc.exe stop   CoworkVMService | Out-Null
        & sc.exe delete CoworkVMService | Out-Null

        if (Test-Path $regSvc) {
            Write-Host "  sc.exe nao deu conta; removendo pelo registro..." -ForegroundColor Yellow
            try   { Remove-Item $regSvc -Recurse -Force -ErrorAction Stop; Write-Host "  removido do registro." -ForegroundColor Green }
            catch { Write-Host "  falhou: $($_.Exception.Message)" -ForegroundColor Red }
        } else {
            Write-Host "  removido." -ForegroundColor Green
        }
        $script:precisaReboot = $true
    }
}

# ------------------------------------------- 3.6 MSIX baixados que sobraram
Titulo "5/7  MSIX orfaos no Temp"
$msix = @(Get-ChildItem "$env:TEMP\Claude-*.msix" -ErrorAction SilentlyContinue) +
        @(Get-ChildItem "$env:TEMP\claude-*-cwd"  -ErrorAction SilentlyContinue)
if ($msix.Count -eq 0) {
    Write-Host "Nada sobrando no Temp." -ForegroundColor Green
} else {
    $mb = [math]::Round(($msix | Measure-Object Length -Sum).Sum / 1MB)
    Write-Host "  $($msix.Count) arquivo(s), $mb MB -- cada tentativa falha deixa um MSIX de ~250 MB" -ForegroundColor Yellow
    if (Confirmar "Apagar esses restos?") {
        $msix | Remove-Item -Force -ErrorAction SilentlyContinue
        Write-Host "  apagados." -ForegroundColor Green
    }
}

# ----------------------------------------------------------- 6. cache da Store
Titulo "6/7  Resetando o cache da Microsoft Store (wsreset)"
if (Confirmar "Rodar wsreset agora? (abre uma janela que fecha sozinha)") {
    Start-Process -FilePath "wsreset.exe" -Wait
    Write-Host "wsreset concluido." -ForegroundColor Green
}

# --------------------------------------------------- 5. reparo da imagem do SO
Titulo "7/7  Reparo do Windows (DISM + SFC)"
if ($PularReparo) {
    Write-Host "Pulado (-PularReparo)." -ForegroundColor DarkGray
} elseif (Confirmar "Rodar DISM e SFC? Demora 15-40 min e precisa de internet") {
    Write-Host "-- DISM /Online /Cleanup-Image /RestoreHealth" -ForegroundColor Yellow
    & DISM.exe /Online /Cleanup-Image /RestoreHealth
    Write-Host "-- sfc /scannow" -ForegroundColor Yellow
    & sfc.exe /scannow
}

# --------------------------------------------------------- 6. proximos passos
Titulo "Proximos passos"
Write-Host "1. REINICIE o notebook antes de instalar de novo." -ForegroundColor White
if ($script:precisaReboot) {
    Write-Host "   >> OBRIGATORIO: um servico foi removido; so vale apos reiniciar." -ForegroundColor Yellow
}
Write-Host "2. Baixe pelo botao preto 'Baixar para Windows' em https://claude.ai/download" -ForegroundColor White
Write-Host "   (a versao arm64 so serve para notebook com chip Snapdragon)." -ForegroundColor White
Write-Host ""
Write-Host "Se falhar de novo, o log util fica em:" -ForegroundColor White
Write-Host "  Visualizador de Eventos -> Logs de Aplicativos e Servicos -> Microsoft -> Windows" -ForegroundColor Gray
Write-Host "  -> AppXDeploymentServer -> Operational" -ForegroundColor Gray
Write-Host "Copie as ultimas linhas de erro de la + o log em $log" -ForegroundColor White

if (Confirmar "Abrir a pagina de download agora?") {
    Start-Process "https://claude.ai/download"
}

try { Stop-Transcript | Out-Null } catch { }
Write-Host ""
Write-Host "Fim. Log salvo em: $log" -ForegroundColor Cyan
