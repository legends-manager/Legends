<#
    limpar-claude-windows.ps1
    Limpa restos quebrados do Claude no Windows antes de reinstalar.
    Alvo: AddPackage falhando com 0x80073CF9 / 0x80073CF6.

    CAUSA RAIZ (AppXDeploymentServer/Operational, ago/2026):
      erro 0x80070020 -- "Falha ao criar o arquivo
      \\?\C:\Program Files\WindowsApps\Claude_...\app\resources\cowork-svc.exe"
      ou seja: SHARING VIOLATION. O servico CoworkVMService esta rodando a
      partir do proprio cowork-svc.exe que o instalador precisa regravar.
      Como e servico de pacote, nem o instalador elevado consegue para-lo
      ("could not open CoworkVMService: Acesso negado"), entao ele tenta
      remover o pacote antes, o Windows recusa (0x80073CFA), ele cai para
      "in-place update" sobre o arquivo travado -> AddPackage 0x80073CF9.

    SEGUNDA CAUSA, a que persiste com 0 pacotes instalados: o deposito de dados
    em %LOCALAPPDATA%\Packages\Claude_<hash> sobrevive a remocao do pacote. No
    registro seguinte o Windows tenta apaga-lo, nao consegue, e aborta:
      "0x80073CF6, Nao foi possivel registrar o pacote.
       Ocorreu um erro interno com o erro 0x80073D05."
    Por isso o passo 3 varre %LOCALAPPDATA%\Packages por nome (Claude*/Anthropic*)
    em vez de confiar so nas familias achadas no passo 1, e toma posse da pasta
    quando o Remove-Item comum e negado.

    QUEM SEGURA O DEPOSITO DE DADOS: chrome-native-host.exe, o native messaging
    host da extensao de navegador. Ele mora dentro da pasta de dados e o Chrome/
    Brave o mantem em execucao. Um .exe rodando nao pode ser apagado por ninguem,
    entao takeown/icacls NAO resolvem -- e preciso encerrar o processo (na pratica,
    fechar o navegador). Foi o elo que fez a limpeza falhar repetidas vezes.

    NAO REINICIE ENTRE A LIMPEZA E A INSTALACAO. Os arquivos continuam
    staged em C:\Program Files\WindowsApps e o Windows RE-REGISTRA o pacote
    no proximo login, desfazendo tudo. Limpe e instale na mesma sessao.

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
        # derrubar tudo que trava arquivos do pacote:
        #   cowork-svc        -> sharing violation 0x80070020
        #   chrome-native-host-> segura o deposito de dados; e o navegador que o
        #                        mantem vivo, e .exe em execucao nao se apaga
        $procs = @(Get-Process cowork-svc, claude, chrome-native-host -ErrorAction SilentlyContinue)
        if ($procs.Count) {
            Write-Host "  encerrando $($procs.Count) processo(s) que travam os arquivos..." -ForegroundColor Yellow
            $procs | Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 2
        }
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
        catch {
            Write-Host "  falhou: $($_.Exception.Message)" -ForegroundColor Red

            # Antes de mexer em permissao: um .exe EM EXECUCAO nao se apaga, por
            # mais dono que voce seja. takeown/icacls nao resolvem esse caso.
            $travando = @(Get-Process -ErrorAction SilentlyContinue |
                          Where-Object { $_.Path -and $_.Path.StartsWith($caminho, 'OrdinalIgnoreCase') })
            if ($travando.Count) {
                Write-Host "  processos segurando arquivos aqui dentro:" -ForegroundColor Yellow
                $travando | ForEach-Object { Write-Host "    $($_.ProcessName) (PID $($_.Id))" -ForegroundColor Yellow }
                Write-Host "  encerrando..." -ForegroundColor Yellow
                $travando | Stop-Process -Force -ErrorAction SilentlyContinue
                Start-Sleep -Seconds 3
                try {
                    Remove-Item -LiteralPath $caminho -Recurse -Force -ErrorAction Stop
                    Write-Host "  apagada apos encerrar os processos." -ForegroundColor Green
                    return
                } catch { Write-Host "  ainda presa: $($_.Exception.Message)" -ForegroundColor Red }
            }

            Write-Host "  tomando posse e tentando de novo..." -ForegroundColor Yellow
            & takeown.exe /F $caminho /R /D S 2>&1 | Out-Null
            & icacls.exe  $caminho /grant "$($env:USERNAME):(F)" /T /C 2>&1 | Out-Null
            try   { Remove-Item -LiteralPath $caminho -Recurse -Force -ErrorAction Stop; Write-Host "  apagada apos tomar posse." -ForegroundColor Green }
            catch { Write-Host "  AINDA falhou: $($_.Exception.Message)" -ForegroundColor Red }
        }
    }
}

# instalacao do app oficial (.exe)
Remover-Pasta "$env:LOCALAPPDATA\AnthropicClaude" "instalacao do app (sai na reinstalacao)"

# dados de usuario do app Electron: apaga configuracoes e login
Remover-Pasta "$env:APPDATA\Claude"          "sessao + claude_desktop_config.json (MCP) -- salve uma copia antes se usa MCP"
Remover-Pasta "$env:APPDATA\Anthropic"       "configuracoes e sessao do app -- vai precisar logar de novo"

# subpastas dos pacotes achados no passo 1 MAIS qualquer Claude*/Anthropic* orfao.
# Varrer por nome e essencial: o deposito de dados sobrevive a remocao do pacote,
# e com $familias vazia (0 pacotes instalados) ele nunca seria tocado.
$alvos = @($familias)
$alvos += @(Get-ChildItem "$env:LOCALAPPDATA\Packages" -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^(Claude|Anthropic)' } | Select-Object -ExpandProperty Name)
foreach ($f in ($alvos | Sort-Object -Unique)) {
    Remover-Pasta "$env:LOCALAPPDATA\Packages\$f" "deposito de dados do pacote $f"
}

# --------------------------------------------- 3.5 servico travado do Cowork
Titulo "4/7  Servico CoworkVMService"

# CoworkVMService e TIPO 210 (WIN32_PACKAGED_PROCESS): pertence ao pacote MSIX.
# O Windows nega controle direto dele ate para administradores -- o proprio
# instalador, rodando elevado, leva "could not open CoworkVMService: Acesso
# negado". Por isso NAO tentamos sc.exe delete nem mexer no registro aqui:
# o servico sai junto com o pacote, removido no passo 1. Este passo so confere.
$svc = Get-Service -Name 'CoworkVMService' -ErrorAction SilentlyContinue
if (-not $svc) {
    Write-Host "Servico nao existe -- saiu junto com o pacote, como esperado." -ForegroundColor Green
} else {
    Write-Host "  AINDA existe: CoworkVMService (status $($svc.Status))" -ForegroundColor Red
    Write-Host "  Isso significa que algum pacote Claude nao foi removido no passo 1." -ForegroundColor Yellow
    Write-Host "  Reinicie e rode este script de novo antes de tentar instalar." -ForegroundColor Yellow
    $script:precisaReboot = $true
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
Write-Host "1. NAO REINICIE AGORA. Instale JA, nesta mesma sessao." -ForegroundColor Yellow
Write-Host "   O pacote continua staged em C:\Program Files\WindowsApps e o" -ForegroundColor Gray
Write-Host "   Windows o re-registra no proximo login, desfazendo esta limpeza." -ForegroundColor Gray
if ($script:precisaReboot) {
    Write-Host "   >> O servico resistiu. Se a instalacao falhar de novo, reinicie em" -ForegroundColor Yellow
    Write-Host "      MODO DE SEGURANCA (o servico nao sobe, os arquivos ficam livres)," -ForegroundColor Yellow
    Write-Host "      rode este script la, volte ao modo normal e instale." -ForegroundColor Yellow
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
