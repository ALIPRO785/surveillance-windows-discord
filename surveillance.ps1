<#
.SYNOPSIS
  Surveille ce PC Windows et envoie des alertes sur Discord via un webhook.
  Aucune IA, aucun token : juste PowerShell.

.EXAMPLE
  .\surveillance.ps1 -Test     # envoie un message de test sur Discord
  .\surveillance.ps1           # lance une vérification complète
#>
[CmdletBinding()]
param(
    [string]$ConfigPath,
    [switch]$Test
)

$ErrorActionPreference = 'Stop'
# Dossier du script (certaines versions de Windows PowerShell laissent $PSScriptRoot vide)
$racine = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Definition }
if (-not $ConfigPath) { $ConfigPath = Join-Path $racine 'config.json' }
# Discord exige TLS 1.2 (pas activé par défaut sur Windows PowerShell 5.1)
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$machine  = $env:COMPUTERNAME
$etatPath = Join-Path $racine 'etat.json'
$logPath  = Join-Path $racine 'surveillance.log'

$ROUGE = 15548997
$VERT  = 5763719
$BLEU  = 5793266

# ---------------------------------------------------------------- Outils

function Write-Journal([string]$message) {
    if ((Test-Path $logPath) -and (Get-Item $logPath).Length -gt 1MB) {
        Move-Item -Path $logPath -Destination "$logPath.old" -Force
    }
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $message" | Add-Content -Path $logPath -Encoding UTF8
}

function New-Embed([string]$titre, [string]$detail, [int]$couleur) {
    @{
        title       = $titre
        description = $detail
        color       = $couleur
        footer      = @{ text = $machine }
        timestamp   = (Get-Date).ToUniversalTime().ToString('o')
    }
}

function Send-Discord([array]$embeds) {
    $corps  = @{ username = "Surveillance $machine"; embeds = $embeds } | ConvertTo-Json -Depth 6
    $octets = [Text.Encoding]::UTF8.GetBytes($corps)
    Invoke-RestMethod -Uri $config.webhookUrl -Method Post -ContentType 'application/json; charset=utf-8' -Body $octets | Out-Null
}

function Get-FinCertificat([string]$hote, [int]$port) {
    $tcp = New-Object System.Net.Sockets.TcpClient
    try {
        $connexion = $tcp.BeginConnect($hote, $port, $null, $null)
        if (-not $connexion.AsyncWaitHandle.WaitOne(5000)) { throw "délai de connexion dépassé" }
        $tcp.EndConnect($connexion)
        # On accepte tous les certificats : on veut seulement lire la date d'expiration
        $rappel = [System.Net.Security.RemoteCertificateValidationCallback] { $true }
        $ssl = New-Object System.Net.Security.SslStream($tcp.GetStream(), $false, $rappel)
        $ssl.AuthenticateAsClient($hote)
        $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($ssl.RemoteCertificate)
        return $cert.NotAfter
    }
    finally { $tcp.Close() }
}

# ---------------------------------------------------------------- Configuration

try {
    if (-not (Test-Path $ConfigPath)) { throw "Fichier de configuration introuvable : $ConfigPath" }
    $config = Get-Content -Path $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($config.webhookUrl -notmatch '^https://(discord|discordapp)\.com/api/webhooks/') {
        throw "webhookUrl manquante ou invalide dans config.json"
    }
}
catch {
    Write-Journal "Erreur de configuration : $_"
    throw
}

if ($Test) {
    Send-Discord @(New-Embed '✅ Test réussi' "Le webhook fonctionne. La surveillance de **$machine** est prête." $BLEU)
    Write-Host 'Message de test envoyé sur Discord.'
    return
}

$s = $config.seuils
$problemes = New-Object System.Collections.Generic.List[object]
function Add-Probleme($cle, $titre, $detail) {
    $problemes.Add([pscustomobject]@{ Cle = $cle; Titre = $titre; Detail = $detail })
}

# ---------------------------------------------------------------- Vérifications

# CPU : moyenne de 3 mesures espacées de 2 secondes
try {
    $mesures = 1..3 | ForEach-Object {
        (Get-CimInstance Win32_Processor | Measure-Object -Property LoadPercentage -Average).Average
        Start-Sleep -Seconds 2
    }
    $cpu = [math]::Round(($mesures | Measure-Object -Average).Average)
    if ($cpu -ge $s.cpuPourcent) {
        Add-Probleme 'cpu' 'CPU élevé' "Utilisation moyenne : **$cpu %** (seuil : $($s.cpuPourcent) %)"
    }
} catch { Write-Journal "Erreur CPU : $_" }

# Mémoire vive
try {
    $os  = Get-CimInstance Win32_OperatingSystem
    $ram = [math]::Round(100 * (1 - $os.FreePhysicalMemory / $os.TotalVisibleMemorySize))
    if ($ram -ge $s.ramPourcent) {
        Add-Probleme 'ram' 'Mémoire saturée' "RAM utilisée : **$ram %** (seuil : $($s.ramPourcent) %)"
    }
} catch { Write-Journal "Erreur RAM : $_" }

# Disques locaux
try {
    Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | Where-Object { $_.Size -gt 0 } | ForEach-Object {
        $libre = [math]::Round(100 * $_.FreeSpace / $_.Size)
        if ($libre -lt $s.disqueLibrePourcentMin) {
            $go = [math]::Round($_.FreeSpace / 1GB, 1)
            Add-Probleme "disque-$($_.DeviceID)" "Disque $($_.DeviceID) presque plein" "Espace libre : **$libre %** ($go Go)"
        }
    }
} catch { Write-Journal "Erreur disques : $_" }

# Services Windows qui doivent tourner
foreach ($nom in @($config.services)) {
    if (-not $nom) { continue }
    try {
        $svc = Get-Service -Name $nom -ErrorAction Stop
        if ($svc.Status -ne 'Running') {
            Add-Probleme "service-$nom" "Service arrêté : $($svc.DisplayName)" "État actuel : **$($svc.Status)**"
        }
    } catch {
        Add-Probleme "service-$nom" "Service introuvable : $nom" 'Vérifie le nom du service dans config.json.'
    }
}

# Machines à pinger (box, serveur, NAS, DNS...)
foreach ($hote in @($config.hotes)) {
    if (-not $hote) { continue }
    if (-not (Test-Connection -ComputerName $hote -Count 2 -Quiet -ErrorAction SilentlyContinue)) {
        Add-Probleme "hote-$hote" "Hôte injoignable : $hote" 'Aucune réponse au ping.'
    }
}

# Certificats HTTPS (format "site.fr" ou "site.fr:8443")
foreach ($site in @($config.sites)) {
    if (-not $site) { continue }
    $nomHote, $port = $site -split ':', 2
    if (-not $port) { $port = 443 }
    try {
        $fin   = Get-FinCertificat $nomHote ([int]$port)
        $jours = [math]::Floor(($fin - (Get-Date)).TotalDays)
        if ($jours -lt 0) {
            Add-Probleme "cert-$site" "Certificat expiré : $site" "Expiré depuis le **$($fin.ToString('dd/MM/yyyy'))**"
        }
        elseif ($jours -le $s.certJoursAvantExpiration) {
            Add-Probleme "cert-$site" "Certificat bientôt expiré : $site" "Expire dans **$jours jours** (le $($fin.ToString('dd/MM/yyyy')))"
        }
    } catch {
        Add-Probleme "cert-$site" "Site HTTPS injoignable : $site" "$($_.Exception.Message)"
    }
}

# Connexions Windows échouées (événement 4625) : détection de bruteforce
# Lire le journal Sécurité demande les droits admin (la tâche planifiée tourne en SYSTEM)
$ce = $config.connexionsEchouees
$seuilEchecs   = if ($ce -and $null -ne $ce.seuil) { [int]$ce.seuil } else { 5 }
$fenetreEchecs = if ($ce -and $ce.fenetreMinutes) { [int]$ce.fenetreMinutes } else { 15 }
if ($seuilEchecs -gt 0) {
    try {
        $evenements = @(Get-WinEvent -FilterHashtable @{
            LogName = 'Security'; Id = 4625; StartTime = (Get-Date).AddMinutes(-$fenetreEchecs)
        } -ErrorAction Stop)
    }
    catch {
        $evenements = @()
        if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') {
            Write-Journal "Erreur de lecture du journal Sécurité (lancer en admin) : $($_.Exception.Message)"
        }
    }
    if ($evenements.Count -ge $seuilEchecs) {
        $tentatives = foreach ($ev in $evenements) {
            $donnees = @{}
            ([xml]$ev.ToXml()).Event.EventData.Data | ForEach-Object { $donnees[$_.Name] = $_.'#text' }
            $ip = if ($donnees.IpAddress -and $donnees.IpAddress -ne '-') { $donnees.IpAddress } else { 'locale' }
            [pscustomobject]@{ Source = $ip; Compte = $donnees.TargetUserName }
        }
        $lignes = $tentatives | Group-Object Source | Sort-Object Count -Descending | Select-Object -First 5 | ForEach-Object {
            $comptes = ($_.Group.Compte | Sort-Object -Unique | Select-Object -First 3) -join ', '
            "• **$($_.Name)** : $($_.Count) essai(s) sur $comptes"
        }
        Add-Probleme 'bruteforce' 'Connexions échouées suspectes' (
            "**$($evenements.Count)** échecs de connexion en $fenetreEchecs min (seuil : $seuilEchecs)`n" + ($lignes -join "`n"))
    }
}

# ---------------------------------------------------------------- Anti-spam et envoi

# etat.json garde les problèmes déjà signalés pour ne pas renvoyer la même alerte toutes les 5 minutes
$etat = @{}
if (Test-Path $etatPath) {
    try {
        (Get-Content -Path $etatPath -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties |
            ForEach-Object { $etat[$_.Name] = $_.Value }
    } catch { Write-Journal 'etat.json illisible, réinitialisé.' }
}

$maintenant = Get-Date
$delaiRappel = [TimeSpan]::FromMinutes($config.rappelMinutes).Ticks
$alertes = @()
$actifs  = @{}

foreach ($p in $problemes) {
    $actifs[$p.Cle] = $true
    $precedent = $etat[$p.Cle]
    if ((-not $precedent) -or (($maintenant.Ticks - [long]$precedent.t) -ge $delaiRappel)) {
        $prefixe = if ($precedent) { '🔁 Toujours en cours : ' } else { '🔴 ' }
        $alertes += New-Embed "$prefixe$($p.Titre)" $p.Detail $ROUGE
        $etat[$p.Cle] = @{ t = $maintenant.Ticks; titre = $p.Titre }
    }
}

foreach ($cle in @($etat.Keys)) {
    if (-not $actifs.ContainsKey($cle)) {
        $alertes += New-Embed "🟢 Résolu : $($etat[$cle].titre)" 'Le problème a disparu.' $VERT
        $etat.Remove($cle)
    }
}

if ($alertes.Count -gt 0) {
    try {
        # Discord accepte 10 encadrés maximum par message
        for ($i = 0; $i -lt $alertes.Count; $i += 10) {
            $fin = [math]::Min($i + 9, $alertes.Count - 1)
            Send-Discord @($alertes[$i..$fin])
        }
    }
    catch {
        Write-Journal "Échec de l'envoi Discord : $_"
        exit 1   # état non sauvegardé : on retentera au prochain passage
    }
}

$etat | ConvertTo-Json -Depth 4 | Set-Content -Path $etatPath -Encoding UTF8
Write-Journal "Vérification terminée : $($problemes.Count) problème(s), $($alertes.Count) encadré(s) envoyé(s)."
