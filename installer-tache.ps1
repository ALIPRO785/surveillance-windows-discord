<#
.SYNOPSIS
  Installe (ou supprime) la tâche planifiée qui lance surveillance.ps1 à intervalle régulier.
  À exécuter dans un PowerShell ouvert en administrateur.

.EXAMPLE
  .\installer-tache.ps1                         # toutes les 5 minutes
  .\installer-tache.ps1 -IntervalleMinutes 10   # toutes les 10 minutes
  .\installer-tache.ps1 -Desinstaller           # supprime la tâche
#>
#Requires -RunAsAdministrator
param(
    [int]$IntervalleMinutes = 5,
    [switch]$Desinstaller
)

$nomTache = 'SurveillanceDiscord'

if ($Desinstaller) {
    Unregister-ScheduledTask -TaskName $nomTache -Confirm:$false
    Write-Host "Tâche '$nomTache' supprimée."
    return
}

$script = Join-Path $PSScriptRoot 'surveillance.ps1'
if (-not (Test-Path $script)) { throw "surveillance.ps1 introuvable dans $PSScriptRoot" }

$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`"" `
    -WorkingDirectory $PSScriptRoot

$declencheur = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) `
    -RepetitionInterval (New-TimeSpan -Minutes $IntervalleMinutes)

# Compte SYSTEM : la tâche tourne même quand personne n'est connecté
$compte = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest

$reglages = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 4)

Register-ScheduledTask -TaskName $nomTache -Action $action -Trigger $declencheur `
    -Principal $compte -Settings $reglages -Force `
    -Description 'Surveillance du PC avec alertes Discord' | Out-Null

Write-Host "Tâche '$nomTache' installée : vérification toutes les $IntervalleMinutes minutes."
Write-Host "Journal : $(Join-Path $PSScriptRoot 'surveillance.log')"
