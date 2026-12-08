# Lote semanal de posts da Delivery Pet (pedido do Lucas 08/12). Abre o Chrome e uma
# janela do Claude com o pedido pronto, em modo normal de permissoes: cria as artes e
# deixa esperando o ok, nunca aprova nem publica.
# Sem acentos de proposito: o PowerShell 5.1 le .ps1 sem BOM como ANSI.
#   -Instalar  cria/recria a tarefa do Windows (domingo 19h; PC desligado = roda ao ligar)
#   -Remover   apaga a tarefa
#   -Teste     so confere os caminhos, nao abre nada
param([switch]$Instalar, [switch]$Remover, [switch]$Teste)
$nome = 'Delivery Pet - lote semanal de posts'
$projeto = Split-Path -Parent $PSScriptRoot
$claude = Join-Path $env:USERPROFILE '.local\bin\claude.exe'
$chrome = 'C:\Program Files\Google\Chrome\Application\chrome.exe'
$roteiro = Join-Path $env:USERPROFILE 'Cerebro\10 Projetos\Delivery Pet - Lote semanal de posts.md'
$pedido = 'Faz o lote da semana das redes sociais da Delivery Pet, seguindo o roteiro do Cerebro em 10 Projetos/Delivery Pet - Lote semanal de posts.md. Deixe tudo esperando a minha aprovacao e me mostre as artes juntas no fim. Nao aprove nem publique nada.'

if ($Instalar -or $Remover) {
  if (Get-ScheduledTask -TaskName $nome -ErrorAction SilentlyContinue) { Unregister-ScheduledTask -TaskName $nome -Confirm:$false }
  if ($Remover) { Write-Output "removida: $nome"; return }
  $acao = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoExit -ExecutionPolicy Bypass -File `"$PSCommandPath`"" -WorkingDirectory $projeto
  $quando = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At '19:00'
  $cfg = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 12) -MultipleInstances IgnoreNew
  Register-ScheduledTask -TaskName $nome -Action $acao -Trigger $quando -Settings $cfg -Description 'Abre o Claude com o lote semanal de posts (gestor/scripts/lote_semana.ps1)' | Out-Null
  Write-Output "criada: $nome"
  return
}

foreach ($p in $claude, $chrome, $roteiro) { if (-not (Test-Path -LiteralPath $p)) { Write-Output "NAO ENCONTRADO: $p"; return } }
if ($Teste) { Write-Output "ok: $projeto"; Write-Output $pedido; return }
Set-Location $projeto
if (-not (Get-Process chrome -ErrorAction SilentlyContinue)) { Start-Process $chrome; Start-Sleep -Seconds 15 }
& $claude --chrome $pedido
