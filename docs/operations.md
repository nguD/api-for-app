# Exploitation : sauvegardes, restauration, déploiement, supervision

Tout se lance sur le VPS, en tant que `deploy`, depuis `/srv/platform` (clone de ce dépôt).
Aucun de ces scripts n'affiche de secret. La configuration d'exploitation (non versionnée) est dans
`infra/.env.ops` (modèle : `infra/.env.ops.example`).

## Vue d'ensemble

| Quoi | Script | Quand |
|---|---|---|
| Sauvegarde complète | `scripts/backup.sh` | chaque nuit à 03h30 (Paris), timer `platform-backup` |
| Test de restauration (base jetable) | `scripts/restore.sh --test` | chaque dimanche à 05h00, timer `platform-restoretest` |
| Restauration réelle | `scripts/restore.sh <projet> <dump> --apply` | à la main, en cas de besoin |
| Déploiement | `scripts/deploy.sh <projet> [--migrate]` | à la main |
| Retour arrière | `scripts/rollback.sh <projet>` | à la main (ou automatique si le déploiement échoue) |
| Supervision + alerte e-mail | `scripts/healthwatch.sh` | toutes les 2 minutes, timer `platform-healthwatch` |

Installation : `scripts/setup-alerts.sh` (une fois), puis `scripts/install-timers.sh`.

## Sauvegardes

Contenu d'une sauvegarde quotidienne (`/srv/backups`, dossiers 700, fichiers 600) :

- `daily/<base>/<base>_<UTC>.dump` : `pg_dump -Fc` de chaque base de projet (compressé), + `.sha256`.
- `daily/_globals/` : rôles Postgres (`pg_dumpall --globals-only`, contient des hachages de mots de passe).
- `daily/_config/` : `docker-compose.yml`, `.env` et `secrets/` de chaque projet, `infra/.env`, `infra/.env.ops`,
  blocs Caddy, règles `pg_hba`. **Contient des secrets** : à ne jamais copier hors du VPS en clair.
  Le secret du superutilisateur Postgres n'est pas inclus (il est recréé par `init-infra.sh` sur un nouveau serveur).
- `daily/_caddy/` : volume des certificats Caddy (évite de redemander des certificats Let's Encrypt, qui ont des quotas).

Rotation : 7 quotidiennes, 4 hebdomadaires (un lien dur du plus récent fichier si aucun hebdomadaire n'a moins de
6 jours : pas de place supplémentaire). Chaque dump est relu (`pg_restore --list`) avant d'être conservé.
Avant chaque déploiement ou restauration, une sauvegarde de sécurité de la base concernée est faite dans
`predeploy/<base>/` (5 conservées).

Une sauvegarde ratée envoie un e-mail. La supervision alerte aussi si la dernière sauvegarde réussie a plus de 26 h
(couvre le cas où le timer ne tourne plus).

### Copie hors VPS (non activée pour l'instant)

Les sauvegardes sont aujourd'hui **sur le même disque que les données** : elles protègent d'une erreur de
manipulation, pas de la perte du VPS. À activer dès que possible :

1. Installer rclone : `sudo apt-get install -y rclone`.
2. `rclone config` : créer d'abord le remote du stockage (ex : Backblaze B2, type `b2`), puis un second remote de
   type **`crypt`** qui l'enveloppe (ex : `b2crypt`, pointant sur `b2:<bucket>`). Les clés sont saisies sur le VPS.
3. Dans `infra/.env.ops` : `RCLONE_REMOTE=b2crypt:`.
4. `scripts/backup.sh` envoie alors tout `/srv/backups` après chaque sauvegarde. Il **refuse** un remote non chiffré.
5. **Sauvegarde les mots de passe rclone crypt dans ton gestionnaire de mots de passe** : sans eux, les copies
   sont illisibles.

## Restauration

### Tester (sans risque)

```bash
scripts/restore.sh --test            # toutes les bases ; ou --db tenue
```

Pour chaque base : vérifie la somme de contrôle, crée `restore_test_<base>` (même propriétaire et mêmes droits
que la vraie), restaure la dernière sauvegarde quotidienne avec les mêmes options que la restauration réelle,
affiche le nombre de lignes de chaque table (restauré / production), puis supprime la base jetable.
Les bases réelles ne sont jamais modifiées. Le timer hebdomadaire fait la même chose et envoie un e-mail en cas d'échec.

### Restaurer pour de vrai (un projet)

```bash
ls -1 /srv/backups/daily/tenue/                       # choisir un fichier
scripts/restore.sh tenue /srv/backups/daily/tenue/tenue_20261107T023000Z.dump --apply
```

Le script : demande de retaper le nom de la base, fait une sauvegarde de sécurité (`predeploy`), arrête `tenue-api`,
supprime et recrée la base `tenue` (même création que `create-project.sh`), restaure, redémarre l'API et attend
qu'elle soit saine. En cas d'échec, il indique le fichier `predeploy` pour revenir à l'état d'avant.

### Perte totale du VPS

1. Nouveau VPS : `server/harden.sh`, puis Docker, puis `scripts/init-infra.sh` et `docker compose up -d` dans `infra/`.
2. Récupérer l'archive `_config` la plus récente (copie hors VPS) : elle contient les `.env`, `secrets/`, blocs Caddy.
   La restaurer avec `tar -C / -xzf config_<date>.tar.gz`.
3. Recréer chaque projet : `scripts/create-project.sh <nom>` puis remplacer son `.env` par celui sauvegardé
   (ou mettre à jour le mot de passe du rôle), puis `restore.sh <nom> <dump> --apply`.
4. Mettre à jour les enregistrements DNS vers la nouvelle IP.
5. (Optionnel) restaurer `_caddy` pour réutiliser les certificats ; sinon Caddy en redemande.

## Déploiement

```bash
scripts/deploy.sh tenue --migrate     # git pull + sauvegarde + build + migrations + bascule
scripts/deploy.sh tenue --no-pull     # code déjà copié dans app/ (rsync)
scripts/rollback.sh tenue             # revenir à la version précédente
scripts/rollback.sh tenue --list      # versions disponibles
```

- L'image est étiquetée par le commit git (`tenue-api:<sha>`), ou `manual-<horodatage>` hors git.
  Les 4 dernières sont gardées.
- Les migrations tournent **avant** la bascule, avec la nouvelle image : si elles échouent, l'ancienne version
  reste en ligne. Elles ne s'exécutent jamais au démarrage de l'API.
- Si la nouvelle version n'est pas « healthy » après 90 s, retour automatique à la précédente et e-mail.
- **Un retour arrière ne défait pas les migrations.** Règle : migrations rétro-compatibles (ajouter une colonne
  ou une table avant de supprimer l'ancienne, supprimer seulement dans un déploiement ultérieur). Pour un
  retour de données : `restore.sh --apply` avec le fichier `predeploy` juste avant le déploiement.

### Passer au déploiement par `git pull` (plus tard)

Aujourd'hui `app/` est copié par `rsync`. Pour utiliser `git pull` : créer un dépôt privé pour `tenue-api`,
générer **sur le VPS** une clé de déploiement en lecture seule (`ssh-keygen -t ed25519 -f ~/.ssh/tenue_deploy`),
ajouter la clé **publique** dans les « Deploy keys » du dépôt, puis cloner dans `/srv/projects/tenue/app`.
`deploy.sh` détecte alors `.git` et fait `git pull --ff-only` (il refuse un arbre modifié).

## Supervision et alertes

`healthwatch.sh` contrôle toutes les 2 minutes : démon Docker, conteneurs `caddy`, `postgres`, `<projet>-api`
(en marche et « healthy »), réponse HTTPS de `/health` de chaque API via Caddy, certificat valide plus de 14 jours,
disque sous 85 %, sauvegarde de moins de 26 h.

- Alerte après 2 échecs consécutifs (~4 min), un seul e-mail par incident, rappel toutes les 12 h, e-mail « rétabli ».
- `scripts/healthwatch.sh --check` affiche l'état de chaque contrôle à la demande.
- **Limite** : un VPS éteint ne peut pas envoyer d'e-mail. Ajoute un moniteur **externe** gratuit
  (UptimeRobot ou Healthchecks.io) sur `https://api.tenue.ahua.fr/health`, qui t'écrit s'il ne répond plus.
  Il n'a besoin d'aucun secret.
- L'envoi d'e-mails passe par `msmtp` et un relais SMTP que tu choisis (`scripts/setup-alerts.sh`). Le mot de
  passe SMTP n'est que dans `~/.msmtprc` (600) sur le VPS.

## Photos privées (Bunny.net) et déploiement de l'API v2

**Dans Bunny (une fois)** : créer une *Storage Zone* (région proche), une *Pull Zone* dont l'origine est cette zone,
puis activer **Token Authentication** sur la Pull Zone (sinon les images seraient publiques ; le script de
vérification le détecte). Aucun secret n'est à donner à qui que ce soit : les clés se saisissent sur le VPS.

```bash
cd /srv/platform && git pull
scripts/bunny-setup.sh tenue            # saisie (clés masquées) -> .env en 600, puis vérification de bout en bout
scripts/bunny-setup.sh tenue --check    # revérifier plus tard (écriture, lecture avec/sans jeton, nettoyage)
```

Le `.env` précédent est conservé en `.env.bak-<date>` (600). Les 5 variables `BUNNY_*` fonctionnent en **tout ou rien** :
si certaines manquent, l'API refuse de démarrer (le message ne nomme que les variables manquantes).

**Déploiement de la v2** (seulement sur feu vert explicite) :

```bash
scripts/deploy.sh tenue --migrate       # sauvegarde predeploy, migrations 0001-0005, bascule, healthcheck, rollback auto
```

Après déploiement, `projects/tenue-api/tools/smoke-test.sh` (sur ton Mac) vérifie la v2 de bout en bout.

**Retour arrière** : `scripts/rollback.sh tenue` remet l'image précédente (compatible : les migrations sont additives,
l'ancienne API ignore les nouvelles colonnes). Revenir au schéma v1 est un acte séparé et destructif pour les nouvelles
données : restaurer la sauvegarde `predeploy` (`scripts/restore.sh`) ou jouer à la main les scripts
`projects/tenue-api/drizzle/down/000N_*.down.sql` en ordre inverse (5 → 1), après avoir fait `rollback.sh`.

## Dépannage rapide

```bash
systemctl list-timers 'platform-*' --no-pager       # prochaines exécutions
journalctl -u platform-backup --since yesterday     # journal de la sauvegarde
journalctl -u platform-healthwatch -n 50            # journal de la supervision
scripts/healthwatch.sh --check                      # état immédiat
tail -20 ~/.msmtp.log                               # erreurs d'envoi d'e-mail
```

## Projet Mosaïk (`api.mosaik.ahua.fr`)

API de l'appli Mosaïk (quiz en 8 couches d'image, profil par email, thèmes générés par Claude). Code dans
`projects/mosaik-api` (dépôt séparé), contrat dans `docs/mosaik-api-contract.md`.

**Première mise en service** (une fois) :

1. **DNS (Gandi)** : enregistrement `A` `api.mosaik` → `31.70.169.172`. Attendre qu'il réponde : `dig +short api.mosaik.ahua.fr`.
2. **Sur le VPS** : récupérer les scripts à jour, puis créer le projet. `--response-timeout 100s` : Caddy doit attendre la
   génération IA (jusqu'à ~80 s) au lieu des 30 s par défaut.
   ```bash
   cd /srv/platform && git pull
   scripts/create-project.sh mosaik --response-timeout 100s
   ```
3. **Depuis le Mac** : envoyer le code.
   ```bash
   cd "/Users/nguyend/Documents/Project Cursor/api-for-app-flutter/projects/mosaik-api" && rsync -av --delete --exclude node_modules --exclude dist --exclude .git --exclude '.env*' ./ ahua:/srv/projects/mosaik/app/
   ```
4. **Sur le VPS** : la clé Anthropic se saisit en silence, elle ne quitte jamais le serveur.
   ```bash
   cd /srv/platform && scripts/set-secret.sh mosaik ANTHROPIC_API_KEY
   ```
5. **Déployer** (sauvegarde, build, migrations, **seed** des 3 thèmes, bascule, healthcheck, retour auto si échec) :
   ```bash
   cd /srv/platform && scripts/deploy.sh mosaik --migrate --seed --no-pull
   ```
6. **Vérifier** depuis le Mac : `./tools/smoke-test.sh` (dans `projects/mosaik-api`) ; `SMOKE_GENERATE=1 ./tools/smoke-test.sh`
   pour tester aussi la vraie génération IA (coûte quelques centimes, 1 des 5 générations horaires de l'IP).

**Mises à jour** : `rsync` puis `scripts/deploy.sh mosaik --migrate --no-pull`. **Retour arrière** : `scripts/rollback.sh mosaik`.
Les migrations sont additives (la v1.1 ajoute la colonne `category` : l'ancienne image continue de fonctionner). Une
sauvegarde `predeploy` de la base est faite automatiquement avant chaque déploiement.

**Seed des 103 thèmes** (`--seed`, ou `docker compose run --rm --no-deps api node dist/db/seed.js`) : lit `seed/themes.json`,
**valide chaque thème** (règles de `validate_themes.py` : en cas d'erreur, rien n'est écrit), puis écrit tout en **une
transaction**. Relançable sans doublon : `ON CONFLICT DO UPDATE` des textes, scores, palettes, catégories et rangs ; aucune
option n'est jamais supprimée ni réordonnée (les résultats des utilisateurs pointent sur ces positions) ; `is_active`,
`is_public` et `source` ne sont jamais réécrits ; `profiles`, `results` et les thèmes IA ne sont pas touchés. Pour mettre à
jour les thèmes : régénérer `seed/themes.json` dans le projet appli (`tools/merge_themes.py`, `tools/validate_themes.py`), le
copier dans `projects/mosaik-api/seed/`, `rsync`, `deploy.sh mosaik --no-pull --seed`.

**Thèmes** : corriger un texte = `UPDATE` en base (jamais réordonner ni supprimer des options d'un thème déjà joué : les
résultats stockent des indices). Changer un thème en profondeur = en créer un nouveau et passer l'ancien à `is_active = false`.
Les thèmes IA sont privés (`is_public = false`, `source = 'ai'`) ; les lister : `docker exec postgres psql -U dbadmin -d mosaik -c "select id, name, created_at from themes where source = 'ai' order by created_at desc limit 20"`.

**Coût IA** : trois protections côté serveur, réglables dans le `.env` : 5 générations/heure/IP, 300/jour au total
(`GENERATE_PER_DAY_GLOBAL`), 3 simultanées. Pour couper la génération sans toucher au reste : retirer `ANTHROPIC_API_KEY`
du `.env` et `docker compose up -d --force-recreate` (la route répond alors 503, le reste fonctionne).
Penser aussi à une **limite de dépense mensuelle** dans la console Anthropic.

**Confidentialité** : l'email n'est jamais dans l'URL ni dans les logs de l'API ; Caddy n'a pas de journal d'accès activé
(ne pas en ajouter pour ce site : il enregistrerait l'en-tête `X-User-Email`).

**Conservation des profils** : l'API supprime seule les profils sans nouvelle partie depuis `PROFILE_RETENTION_MONTHS` mois
(24 par défaut ; `0` = jamais), 1 minute après chaque démarrage puis toutes les 24 h. Le journal (`docker compose logs api | grep purge`)
indique seulement un nombre. Pour changer la durée : `.env` puis `docker compose up -d --force-recreate` (la page de confidentialité suit).
Une suppression est définitive côté base ; elle sort des sauvegardes au fil de leur rotation.

**Page de confidentialité** (`https://api.mosaik.ahua.fr/confidentialite`, HTML statique servi par l'API, sans cookie) :
exigée par Google Play (email collecté), à donner dans la fiche Play et dans l'écran de consentement de l'appli.
Elle n'est publiée (sinon 404) que si `PRIVACY_CONTACT_EMAIL` est dans `/srv/projects/mosaik/.env` (adresse publique, pas un secret),
puis `docker compose up -d --force-recreate`. Le texte vient de `src/privacy.ts` : identité du responsable (registre public SIREN
514993732), données réellement collectées, durées (sauvegardes 7 quotidiennes + 4 hebdomadaires + 5 avant déploiement, logs 30 Mo),
droits. Le paragraphe sur l'IA suit la présence de `ANTHROPIC_API_KEY` ; la page ne mentionne plus Google Fonts (polices embarquées). Elle décrit aussi **Google AdMob** (pubs, UMP, AAID) :
ces données ne transitent pas par l'API. Fiche Play : déclarer Publicité + Identifiant publicitaire (AdMob), en plus de l'e-mail et des résultats. **À mettre à jour (texte + date `PRIVACY_UPDATED`) dès
qu'une nouvelle donnée est collectée, qu'un service tiers est ajouté ou qu'une durée de conservation change.**

### Authentification e-mail (v2.0) — variables et DNS

**État DNS actuel de `ahua.fr` (vérifié)** : messagerie chez **Gandi**, pas IONOS.
- MX : `spool.mail.gandi.net` (10), `fb.mail.gandi.net` (50)
- SPF : `v=spf1 include:_mailcust.gandi.net ?all` (un seul TXT SPF — à ne pas dupliquer)
- DMARC : `v=DMARC1; p=none; pct=100;`
- DKIM : aucun sélecteur courant trouvé (à activer dans Gandi)

Donc : créer / utiliser la boîte **`no-reply@ahua.fr` chez Gandi**, et envoyer via SMTP Gandi.
Ne passez PAS par `smtp.ionos.fr` tant que les MX restent chez Gandi (sinon SPF/DKIM incohérents, spam).

Sur le VPS, dans `/srv/projects/mosaik/.env` (jamais coller de mots de passe dans un chat) :

1. `AUTH_SECRET` : `openssl rand -hex 32` puis `scripts/set-secret.sh mosaik AUTH_SECRET`
2. SMTP Gandi :
   - `MAIL_DRIVER=smtp`
   - `SMTP_HOST=mail.gandi.net` / `SMTP_PORT=587`
   - `SMTP_USER=no-reply@ahua.fr`
   - `SMTP_PASSWORD=` via `scripts/set-secret.sh mosaik SMTP_PASSWORD`
   - `MAIL_FROM=Mosaïk <no-reply@ahua.fr>`
   - `MAIL_REPLY_TO=contact@ahua.fr` (optionnel ; absent = pas d'en-tête Reply-To)
   - `MAIL_PROVIDER_NAME=Gandi`
3. `AUTH_REQUIRED=true` (défaut).
4. Puis : `cd /srv/projects/mosaik && docker compose up -d --force-recreate`

**Créer la boîte** (si elle n'existe pas) : Gandi → domaine `ahua.fr` → E-mails → créer `no-reply@ahua.fr` (boîte ou alias vers une boîte existante ; pour SMTP authentifié une **boîte avec mot de passe** est plus simple qu'un alias).

**DNS à ajouter / modifier (ne rien casser)** :

| Action | Type | Nom | Valeur | Notes |
|---|---|---|---|---|
| **Garder** (déjà là) | MX | `@` | Gandi (`spool` / `fb`) | Ne pas remplacer par IONOS |
| **Modifier** (fusion, un seul SPF) | TXT | `@` | `v=spf1 include:_mailcust.gandi.net ~all` | Remplace l'existant. `~all` (softfail) plutôt que `?all` (neutre) : un peu mieux contre l'usurpation. **Ne créez pas un 2e TXT SPF.** |
| **Ajouter** | TXT | sélecteur DKIM Gandi (ex. `gm1._domainkey` — prendre le nom exact dans Gandi → DKIM) | clé publique affichée par Gandi | Activez DKIM dans le panneau, puis copiez le TXT |
| **Modifier** (optionnel) | TXT | `_dmarc` | `v=DMARC1; p=none; pct=100; rua=mailto:contact@ahua.fr; adkim=s; aspf=s` | Remplace l'actuel. Gardez `p=none` tant que DKIM/SPF sont validés, puis `quarantine` |

Après DNS + boîte : attendre la propagation, puis tester un envoi réel.
