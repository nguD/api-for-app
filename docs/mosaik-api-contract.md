# CONTRAT API Mosaïk (v2.0) : API pour l'application Flutter

Ce document décrit ce que l'API de production fait **réellement**. Il suit `API_CONTRACT.md` du projet appli (que
l'appli Flutter respecte déjà) et précise tous les points que ce contrat laissait ouverts. Rien ici ne contredit le
contrat d'origine : si l'appli lui est conforme, elle fonctionne sans modification.

- **URL de base** : `https://api.mosaik.ahua.fr/api/v1` (HTTPS obligatoire, JSON UTF-8).
- **Au build de l'appli** : `--dart-define=API_BASE_URL=https://api.mosaik.ahua.fr` (l'appli ajoute `/api/v1`).
- **Authentification (v2.0)** : code à 6 chiffres par e-mail, puis jeton d'appareil (`Authorization: Bearer <jeton>`). Les routes `/themes*` restent publiques. `X-User-Email` n'est plus utilisé (ignoré) quand `AUTH_REQUIRED=true` (défaut).
- **Code** : dépôt `projects/mosaik-api` (Fastify, Zod, Drizzle, PostgreSQL 17). Le serveur **recalcule le score** à partir
  des réponses ; la clé `ANTHROPIC_API_KEY` n'existe que sur le serveur.

## Conventions

| Sujet | Règle |
|---|---|
| Erreurs | statut HTTP + `{"error":{"code":"...","message":"..."}}`. L'appli lit `status` et `code`. Le `message` est en français, générique, sans donnée personnelle. Certains codes ajoutent des champs **dans** `error` (voir plus bas). |
| Dates | ISO 8601 UTC **sans millisecondes** dans les réponses : `2026-11-28T15:04:05Z`. En entrée (`played_at`) : tout ISO 8601 avec `Z` ou un décalage, avec ou sans fraction (Dart envoie des microsecondes : accepté). |
| Email | `X-User-Email` : espaces autour retirés, **minuscules**, `^[^\s@]+@[^\s@]+\.[^\s@]{2,}$`, 254 caractères max. Absent, répété ou invalide : `400 invalid_email`. Jamais dans l'URL, jamais dans les logs. |
| Corps | JSON, 100 Ko max (`413 payload_too_large` au-delà). Les champs inconnus sont ignorés. |
| Limites de débit | `429 rate_limited` + en-tête `Retry-After` (secondes) + `error.retry_after_seconds`. |

### Codes d'erreur

| Statut | `error.code` | Quand |
|---|---|---|
| 400 | `invalid_email` | adresse e-mail absente ou invalide (corps de `/profile/code` et `/profile/verify`, ou `X-User-Email` en mode dépannage) |
| 400 | `invalid_client_id` | `DELETE /profile/results/{client_id}` avec un `client_id` de moins de 8 ou de plus de 64 caractères (vérifié après l'email) |
| 400 | `validation_error` | corps invalide (+ `error.details[]` = `{path, message}`) : sujet de 3 à 60 caractères, `consent` ≠ `true`, `client_id` de 8 à 64 caractères, `played_at` invalide... |
| 400 | `invalid_answers` | `answers` n'a pas 8 éléments, ou un indice n'est pas un entier dans les bornes des options de la question |
| 400 | `bad_request` | JSON mal formé |
| 404 | `not_found` | route inconnue, thème inconnu **ou inactif** (`GET /themes/{id}`) |
| 404 | `theme_not_found` | `theme_id` inconnu dans `POST /profile/results` |
| 401 | `unauthorized` | jeton absent, invalide, expiré ou révoqué (routes `/profile*` protégées) |
| 401 | `invalid_code` | code incorrect, expiré, déjà utilisé, ou invalidé après 5 essais |
| 409 | `consent_required` | `POST /profile/results` sans profil (refaire `/profile/code` puis `/profile/verify`) |
| 410 | `gone` | `PUT /profile` obsolète (v2.0) |
| 503 | `email_unavailable` | envoi du code impossible (SMTP) |
| 413 | `payload_too_large` | corps de plus de 100 Ko |
| 429 | `rate_limited` | limite de débit (voir ci-dessous) |
| 502 | `ai_invalid_response` | l'IA n'a pas produit de thème valide, même après un nouvel essai |
| 503 | `ai_unavailable` | clé IA absente, service IA en panne ou trop lent |
| 500 | `internal_error` | erreur serveur (`error.request_id` pour retrouver la trace) |

L'appli traite : `429` (trop de demandes), `503` ou `404` sur `/themes/generate` (IA indisponible), tout autre
`4xx/5xx` = erreur générique.

### Limites de débit

| Portée | Limite |
|---|---|
| Toutes les routes | 120 requêtes / minute / IP |
| `/profile*` | 60 requêtes / minute / IP (anti-énumération d'emails) |
| `POST /themes/generate` | **5 générations / heure / IP** ; en plus : 300 / jour au total et 3 simultanées (garde-fous de coût, réglables côté serveur) |

## Thèmes (lecture publique)

### `GET /themes`
Thèmes publics et actifs, triés par `sort_order` puis `name`.
```json
{ "themes": [ { "id": "fin", "name": "La fin du monde", "description": "Survie, choix et dernier horizon",
  "category": "Imaginaire", "axis": "Espoir", "palette": ["#1a0b1e", "#d9531e", "#ffb347", "#4a1d3a", "#2b1220"], "question_count": 8 } ] }
```
**303 thèmes** en base, répartis en **10 catégories** (chacune a `category` dans la liste) : Travail, Amour et amitié, Voyage,
Imaginaire, Bien-être, Créativité, Argent et projets, Société, Famille, Défis. Les 3 premiers (`sort_order` 1 à 3) restent
`fin`, `taf`, `maigrir`. La liste fait ~25 Ko : la charger une fois, filtrer par `category` côté appli.

### `GET /themes/{id}`
Thème complet, y compris les thèmes IA (non listés : l'`id` sert de secret). `404 not_found` si inconnu ou inactif.
```json
{ "id": "fin", "name": "...", "description": "...", "category": "Imaginaire", "axis": "Espoir", "palette": ["#1a0b1e", "..."],
  "questions": [ { "q": "...", "options": [ { "t": "...", "s": 75 }, { "t": "...", "s": 65 } ] } ],
  "results": { "low": { "title": "...", "text": "..." }, "mid": { "title": "...", "text": "..." }, "high": { "title": "...", "text": "..." } } }
```
Garanties (l'appli rejette tout thème qui y déroge) : exactement **8 questions** dans l'ordre ; **2 à 6 options** par
question dans l'ordre (l'appli sauvegarde l'**indice** de la réponse) ; `s` entier de 0 à 100 ; `palette` de 5 couleurs
`#rrggbb` ; `results.low|mid|high` avec `title` et `text` non vides. `category` : texte de 1 à 30 caractères. Un thème généré par l'IA a `description` = `""` et `category` = `"Autres"` (il n'est pas listé).

### `POST /themes/generate`
Corps : `{"topic": "monter ma boîte"}` (3 à 60 caractères après suppression des espaces autour, sinon `400`).
Le serveur appelle Claude, **valide** la réponse avec les règles ci-dessus (un seul nouvel essai si invalide), enregistre
le thème (privé, `id` = uuid) et le renvoie comme `GET /themes/{id}`. Réponse **`201`**.
- `502 ai_invalid_response` : JSON ou thème invalide après le nouvel essai.
- `503 ai_unavailable` : clé absente, service IA en panne, refus ou délai dépassé.
- `429 rate_limited` : au-delà de la limite.
- Durée : jusqu'à ~80 s (l'appli attend 90 s ; ne pas descendre sous ce délai côté appli).

## Authentification (v2.0)

Flux : l'utilisateur coche le consentement → `POST /profile/code` → reçoit le code par e-mail → `POST /profile/verify` →
stocke le `token` sur l'appareil → l'envoie en `Authorization: Bearer <token>` sur toutes les routes `/profile*` protégées.
Pas de mot de passe. Plusieurs appareils = plusieurs jetons. « Retirer l'e-mail de cet appareil » = `DELETE /profile/session`.

### `POST /profile/code`
Corps : `{"email":"moi@example.com","consent":true}`. Génère un code à 6 chiffres (aléatoire cryptographique), l'envoie par e-mail.
Le code est stocké **haché** (HMAC + secret serveur), valable **10 minutes**, usage unique ; un nouveau code invalide le précédent.
Réponse **`202`** `{"expires_in":600,"resend_in":60}` — **toujours** si l'e-mail est valide, que le profil existe ou non (pas d'énumération).
`400 invalid_email` / `validation_error` (consent ≠ true) ; `429 rate_limited` (1/min et 5/h par e-mail, 20/h par IP, plafond journalier global) ;
`503 email_unavailable` si l'envoi échoue (indépendant de l'existence du profil).

### `POST /profile/verify`
Corps : `{"email":"moi@example.com","code":"123456"}`. Code bon → crée le profil s'il n'existe pas (`consented_at` = maintenant ;
un profil existant conserve son `consented_at`), crée un jeton d'appareil, répond **`200`**
`{"token":"<opaque>","email":"moi@example.com","created_at":"2026-11-29T10:00:00Z"}`.
Code faux / expiré / déjà utilisé / invalidé après 5 essais : **`401 invalid_code`** (comparaison à temps constant).
Le jeton (32 octets, base64url) est stocké **haché** (SHA-256) avec `created_at`, `last_used_at`, `expires_at` ;
durée **365 jours glissants** (renouvelée à chaque usage). Plusieurs jetons actifs par e-mail (un par appareil).

### `DELETE /profile/session`
En-tête `Authorization: Bearer <token>`. Révoque **ce** jeton uniquement. **`204`** (idempotent). Sert au bouton « Retirer l'e-mail de cet appareil ».

### Routes protégées
`GET /profile/results`, `POST /profile/results`, `DELETE /profile`, `DELETE /profile/results/{client_id}` exigent
`Authorization: Bearer <token>`. L'e-mail est déduit du jeton. Jeton absent / invalide / expiré / révoqué : **`401 unauthorized`**
(+ en-tête `WWW-Authenticate: Bearer`). Formats de corps et de réponse **inchangés** pour le reste.
`PUT /profile` : **`410 gone`** (obsolète). Variable `AUTH_REQUIRED` (défaut `true`) : si `false`, l'ancien mode `X-User-Email`
seul est accepté (dépannage uniquement, avertissement dans les logs).

## Profil et sauvegarde des thèmes faits

Toutes les routes `/profile*` exigent `X-User-Email`.

### `PUT /profile` (obsolète)
**`410 gone`** quand `AUTH_REQUIRED=true` (défaut). En mode dépannage (`AUTH_REQUIRED=false`) : ancien comportement
(corps `{"consent":true}`, crée le profil, `200`). Préférer `POST /profile/code` + `POST /profile/verify`.

### `POST /profile/results`
```json
{ "client_id": "9f2c4a7e1b3d4c5e8a6b7c8d9e0f1a2b", "theme_id": "fin", "answers": [0, 2, 1, 0, 3, 1, 0, 4], "played_at": "2026-11-28T15:04:05Z" }
```
`answers[i]` = indice de la réponse choisie à la question `i`. Ordre des vérifications : email (400) → corps (400) →
profil existant (`409 consent_required`) → thème existant (`404 theme_not_found`) → réponses (`400 invalid_answers`).
Le serveur **recalcule** `score_pct` = moyenne des `s` choisis, arrondie (`Math.round`) ; `result_key` d'après ce score
arrondi : `low` si < 40, `mid` si < 65, sinon `high`. Un `score_pct` ou `result_key` envoyé par le client est ignoré.
Un thème **désactivé depuis** reste accepté (partie jouée avant la désactivation).

**Idempotent sur `(email, client_id)`** : `201` la première fois, `200` ensuite avec l'enregistrement d'origine
(rejouer avec d'autres réponses ne le modifie pas). Réponse = objet résultat :
```json
{ "client_id": "9f2c4a7e1b3d4c5e8a6b7c8d9e0f1a2b", "theme_id": "fin", "theme_name": "La fin du monde", "axis": "Espoir",
  "palette": ["#1a0b1e", "#d9531e", "#ffb347", "#4a1d3a", "#2b1220"], "answers": [0, 2, 1, 0, 3, 1, 0, 4],
  "score_pct": 58, "result_key": "mid", "result_title": "L'aube incertaine", "played_at": "2026-11-28T15:04:05Z" }
```

### `GET /profile/results`
`{"results": [ <résultat>, ... ]}`, du plus récent (`played_at`) au plus ancien, **500 max**. Un email sans profil donne
`200 {"results": []}` (l'API ne révèle pas si un email a un profil).

### `DELETE /profile/results/{client_id}` (v1.3)
Supprime **une seule** partie du profil (clé `(email, client_id)`). Route **ajoutée** : aucune route ni format existant ne change.

| | |
|---|---|
| Requête | `DELETE /api/v1/profile/results/{client_id}`, en-tête `X-User-Email`, **pas de corps** |
| `client_id` | le même que celui envoyé dans `POST /profile/results` (8 à 64 caractères) |
| `204` | email valide, **dans tous les cas** : partie supprimée, partie inexistante, ou profil inexistant. Corps vide. |
| `400 invalid_email` | `X-User-Email` absent, répété ou invalide (vérifié en premier) |
| `400 invalid_client_id` | `client_id` de moins de 8 ou de plus de 64 caractères |
| `429 rate_limited` | mêmes limites que les autres routes `/profile*` (60/minute/IP) |

Idempotent et sans énumération : la réponse est la même que la partie existe ou non, que le profil existe ou non ; un autre
email ne peut pas supprimer la partie de quelqu'un d'autre (la clé est `(email, client_id)`). **Le profil n'est jamais
supprimé**, même si c'était la dernière partie. Rejouer ensuite `POST /profile/results` avec le même `client_id` recrée la
partie (`201`). Le `client_id` (aléatoire, sans lien avec l'email) est dans l'URL ; l'email, lui, n'y est jamais.
La suppression ne **recule pas** l'horloge de conservation de 24 mois (voir plus bas).

### `DELETE /profile`
Supprime le profil et **tous** ses résultats. `204`, idempotent (aussi `204` si le profil n'existe pas). Exigé par Google
Play et le RGPD.

## Sécurité et vie privée

- **Sans authentification, l'email est la seule clé** : quiconque connaît l'email de quelqu'un peut lire ou supprimer ses
  résultats. Compromis demandé pour la v1 ; évolution prévue : un code à 6 chiffres envoyé par email puis un en-tête
  `X-Profile-Token`, sans changer le reste du contrat.
- L'email n'est jamais écrit dans les logs de l'API ni dans ceux du proxy ; il n'est pas dans l'URL.
- Conservation limitée : un profil sans nouvelle partie enregistrée depuis 24 mois est supprimé automatiquement avec ses résultats (tâche interne, aucun effet sur le contrat). `DELETE /profile` et `DELETE /profile/results/{client_id}` restent disponibles à tout moment. L'horloge est la colonne `profiles.last_result_at` (date de la dernière **nouvelle** partie enregistrée) : supprimer une partie, même la dernière, ne la fait jamais reculer, et un renvoi idempotent ne la fait pas avancer.
- Sauvegarde quotidienne de la base du serveur (les résultats n'existent nulle part ailleurs une fois l'email lié).
- Politique de confidentialité publiée : `GET https://api.mosaik.ahua.fr/confidentialite` (page HTML publique, hors `/api/v1`, aucun JSON, aucune authentification). C'est l'URL à renseigner dans la fiche Google Play et à lier depuis l'écran de consentement de l'appli.
- **Publicité (appli)** : l'appli Android utilise Google AdMob (consentement UMP en EEE/UK/CH). La page `/confidentialite` décrit pubs + e-mail + jeton. **Aucun changement de contrat API** : pas de route analytics, pas de stockage d'AAID côté serveur.

## Historique

| Version | Date | Contenu |
|---|---|---|
| v1 | 28 novembre 2026 | 7 routes du contrat d'origine, exactement : 3 thèmes, 4 profil/résultats. Plus `GET /health` (supervision, hors `/api/v1`). |
| v1.1 | 28 novembre 2026 | **103 thèmes** et champ **`category`** ajouté à `GET /themes` (chaque entrée) et `GET /themes/{id}`. Rétrocompatible : aucune route ni format existant modifié, un champ en plus. Les thèmes IA ont `category` = `Autres`. |
| v1.2 | 28 novembre 2026 | Page publique `GET /confidentialite` (politique de confidentialité, HTML). Aucune route `/api/v1` ni format modifié. |
| v1.3 | 29 novembre 2026 | **Route ajoutée** : `DELETE /profile/results/{client_id}` (suppression d'une seule partie, `204` idempotent). Aucun format existant modifié. Colonne `profiles.last_result_at` (migration 0002, additive) : l'horloge de conservation de 24 mois ne dépend plus des résultats existants. La page `/confidentialite` ne mentionne plus Google Fonts. |
| v2.0 | 29 novembre 2026 | **Authentification par code e-mail + jeton d'appareil** : `POST /profile/code`, `POST /profile/verify`, `DELETE /profile/session`. Routes `/profile*` protégées par `Authorization: Bearer` (**rupture** pour les anciennes versions de l'appli). `PUT /profile` → 410. Tables `auth_codes` / `profile_tokens` (migration 0003). `/themes*` inchangé. |
| v2.1 | 29 novembre 2026 | Politique de confidentialité : publicité AdMob + consentement UMP ; polices embarquées (pas de Google Fonts) ; expéditeur des codes `no-reply@ahua.fr`. **Aucun format `/api/v1` modifié.** |
| v2.2 | 29 novembre 2026 | Seed éditorial porté à **303 thèmes** (toujours 10 catégories, mêmes routes et mêmes formats JSON). Aucune autre modification de contrat. |
