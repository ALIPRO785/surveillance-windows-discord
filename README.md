# Surveillance Windows → Discord

Petit outil PowerShell qui surveille un PC Windows et envoie des alertes dans un salon Discord.
Aucune IA, aucune dépendance : il utilise uniquement ce qui est déjà installé sur Windows.

## Ce qu'il surveille

| Vérification | Alerte quand… |
|---|---|
| CPU | l'utilisation moyenne dépasse le seuil (90 % par défaut) |
| RAM | la mémoire utilisée dépasse le seuil (90 % par défaut) |
| Disques | l'espace libre passe sous le seuil (10 % par défaut) |
| Services Windows | un service de la liste n'est pas démarré |
| Hôtes | une machine de la liste ne répond plus au ping |
| Certificats HTTPS | un certificat expire bientôt (15 jours par défaut) ou le site ne répond plus |
| Connexions échouées | au moins 5 échecs de connexion Windows (événement 4625) en 15 minutes, avec l'IP source et les comptes visés |

**Anti-spam** : une alerte n'est envoyée qu'une fois, puis rappelée toutes les 60 minutes si le
problème persiste. Un message vert « Résolu » arrive quand tout rentre dans l'ordre.

## Installation (5 minutes)

### 1. Créer le webhook Discord
1. Sur ton serveur Discord, crée un salon (par exemple `#alertes`).
2. **Modifier le salon** (roue dentée) → **Intégrations** → **Webhooks** → **Nouveau webhook**.
3. Clique sur **Copier l'URL du webhook**.

### 2. Configurer
1. Dézippe le dossier à un endroit fixe, par exemple `C:\Outils\SurveillanceDiscord`.
2. Copie `config.exemple.json` en `config.json`, ouvre-le et colle l'URL dans `webhookUrl`.
3. Adapte les listes :
   - `services` : noms courts des services (visibles avec `Get-Service`), par exemple `"Spooler"`, `"sshd"`, `"MSSQLSERVER"`.
   - `hotes` : IP ou noms à pinger (box, serveur, NAS, VM de ton homelab).
   - `sites` : sites HTTPS dont tu veux suivre le certificat (`"monsite.fr"` ou `"monsite.fr:8443"`).
   - Laisse une liste vide `[]` pour désactiver une vérification.

### 3. Tester
Ouvre PowerShell dans le dossier, puis :

```powershell
Get-ChildItem | Unblock-File          # retire le blocage Windows sur les fichiers téléchargés
powershell -ExecutionPolicy Bypass -File .\surveillance.ps1 -Test
```

Un message « ✅ Test réussi » doit apparaître dans ton salon Discord.
Lance ensuite une vraie vérification :

```powershell
powershell -ExecutionPolicy Bypass -File .\surveillance.ps1
```

### 4. Automatiser
Ouvre PowerShell **en administrateur** dans le dossier, puis :

```powershell
powershell -ExecutionPolicy Bypass -File .\installer-tache.ps1
```

La vérification tourne maintenant toute seule toutes les 5 minutes, même sans session ouverte.

- Changer la fréquence : `.\installer-tache.ps1 -IntervalleMinutes 10`
- Supprimer : `.\installer-tache.ps1 -Desinstaller`
- En cas de souci, regarde `surveillance.log` dans le dossier.

## Pour tester une alerte
Mets temporairement `"cpuPourcent": 1` dans `config.json` et relance `surveillance.ps1` :
tu recevras une alerte rouge. Remets la valeur normale, relance : tu recevras « Résolu ».

## Tester la détection de bruteforce
Dans un PowerShell **administrateur**, simule 5 connexions ratées avec un compte qui n'existe pas
(tape n'importe quoi comme mot de passe à chaque fois) :

```powershell
1..5 | ForEach-Object { runas /user:$env:COMPUTERNAME\comptetest cmd }
powershell -ExecutionPolicy Bypass -File .\surveillance.ps1
```

Si rien n'arrive, vérifie que Windows journalise bien les échecs de connexion :

```powershell
auditpol /get /subcategory:"{0CCE9215-69AE-11D9-BED3-505054503030}"
```

La ligne doit indiquer « Succès et échec ». Sinon, active l'audit :

```powershell
auditpol /set /subcategory:"{0CCE9215-69AE-11D9-BED3-505054503030}" /success:enable /failure:enable
```

Pour désactiver cette vérification, mets `"seuil": 0` dans `connexionsEchouees`.

## Sécurité
L'URL du webhook permet à n'importe qui de poster dans ton salon. Ne la partage pas.
Si tu publies ce projet sur GitHub, le `.gitignore` exclut déjà `config.json` : publie plutôt une
copie avec une URL vide. Si l'URL fuite, supprime le webhook sur Discord et crées-en un nouveau.

## Idées pour aller plus loin
- Surveiller plusieurs machines (le nom du PC apparaît dans chaque alerte).
- Envoyer un rapport quotidien « tout va bien » à heure fixe.
