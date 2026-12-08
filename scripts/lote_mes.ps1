# Dia dos posts da Delivery Pet (pedido do Lucas 08/12): na ultima terca do mes, abre o
# Chrome e uma janela do Claude com o pedido pronto, em modo normal de permissoes: cria o
# mes seguinte inteiro e deixa esperando o ok, nunca aprova nem publica.
# Sem acentos de proposito: o PowerShell 5.1 le .ps1 sem BOM como ANSI.
#   -Instalar  cria/recria a tarefa do Windows (ultima terca 9h; PC desligado = roda ao ligar)
#   -Remover   apaga a tarefa
#   -Teste     so confere os caminhos, nao abre nada
param([switch]$Instalar, [switch]$Remover, [switch]$Teste)
$nome = 'Delivery Pet - dia dos posts do mes'
$projeto = Split-Path -Parent $PSScriptRoot
$claude = Join-Path $env:USERPROFILE '.local\bin\claude.exe'
$chrome = 'C:\Program Files\Google\Chrome\Application\chrome.exe'
$roteiro = Join-Path $env:USERPROFILE 'Cerebro\10 Projetos\Delivery Pet - Lote mensal de posts.md'
$pedido = 'Hoje e o dia dos posts da Delivery Pet. Faz o lote do mes (feed, reels, story e status), seguindo o roteiro do Cerebro em 10 Projetos/Delivery Pet - Lote mensal de posts.md. Comece me mostrando o calendario. Deixe tudo esperando a minha aprovacao. Nao aprove nem publique nada sem o meu ok.'

if ($Instalar -or $Remover) {
  if (Get-ScheduledTask -TaskName $nome -ErrorAction SilentlyContinue) { Unregister-ScheduledTask -TaskName $nome -Confirm:$false }
  if ($Remover) { Write-Output "removida: $nome"; return }
  # XML porque o New-ScheduledTaskTrigger nao tem "ultima terca do mes".
  # O gatilho unico de 22/12/2026 cobre 25 a 31/12, que ficariam sem post antes da 1a ultima terca (29/12).
  $usuario = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  $meses = ('January','February','March','April','May','June','July','August','September','October','November','December' | ForEach-Object { "<$_ />" }) -join ''
  $arg = [Security.SecurityElement]::Escape("-NoExit -ExecutionPolicy Bypass -File `"$PSCommandPath`"")
  $xml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>Abre o Claude com o lote mensal de posts (gestor/scripts/lote_mes.ps1)</Description></RegistrationInfo>
  <Triggers>
    <TimeTrigger><StartBoundary>2026-12-22T09:00:00</StartBoundary><Enabled>true</Enabled></TimeTrigger>
    <CalendarTrigger><StartBoundary>2026-12-09T09:00:00</StartBoundary><Enabled>true</Enabled>
      <ScheduleByMonthDayOfWeek><Weeks><Week>Last</Week></Weeks><DaysOfWeek><Tuesday /></DaysOfWeek><Months>$meses</Months></ScheduleByMonthDayOfWeek>
    </CalendarTrigger>
  </Triggers>
  <Principals><Principal id="Author"><UserId>$usuario</UserId><LogonType>InteractiveToken</LogonType><RunLevel>LeastPrivilege</RunLevel></Principal></Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <StartWhenAvailable>true</StartWhenAvailable>
    <ExecutionTimeLimit>PT12H</ExecutionTimeLimit>
  </Settings>
  <Actions Context="Author"><Exec><Command>powershell.exe</Command><Arguments>$arg</Arguments><WorkingDirectory>$projeto</WorkingDirectory></Exec></Actions>
</Task>
"@
  Register-ScheduledTask -TaskName $nome -Xml $xml -ErrorAction Stop | Out-Null
  Write-Output "criada: $nome"
  return
}

foreach ($p in $claude, $chrome, $roteiro) { if (-not (Test-Path -LiteralPath $p)) { Write-Output "NAO ENCONTRADO: $p"; return } }
if ($Teste) { Write-Output "ok: $projeto"; Write-Output $pedido; return }
Set-Location $projeto
if (-not (Get-Process chrome -ErrorAction SilentlyContinue)) { Start-Process $chrome; Start-Sleep -Seconds 15 }
& $claude --chrome $pedido
