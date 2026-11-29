> **Contexte** : l'appli Flutter « Mosaïk » est déjà écrite contre `backend/API_CONTRACT.md`. L'API correspondante est
> maintenant développée et hébergée sur mon VPS. Ta mission : la connecter, sans réécrire l'appli. Le contrat détaillé de
> l'API (comportement réel, codes d'erreur, limites) est collé juste après ce message.
>
> **Informations de connexion**
> - URL de base : `https://api.mosaik.ahua.fr` (HTTPS valide Let's Encrypt). L'appli ajoute elle-même `/api/v1`.
> - Au build : `flutter build appbundle --dart-define=API_BASE_URL=https://api.mosaik.ahua.fr` (idem pour `flutter run`).
> - **Authentification v2.0** : plus de `X-User-Email` seul. Flux : consentement → `POST /api/v1/profile/code`
>   `{"email","consent":true}` → l'utilisateur saisit le code reçu → `POST /api/v1/profile/verify` `{"email","code"}` →
>   stocker le `token` renvoyé (stockage sécurisé de l'appareil) → l'envoyer en `Authorization: Bearer <token>` sur
>   `GET/POST/DELETE /profile*`. `DELETE /profile/session` = retirer l'e-mail de cet appareil. `PUT /profile` → 410 gone.
> - Gérer `401 unauthorized` (refaire le parcours code) et `401 invalid_code` / `503 email_unavailable` / `429`.
> - **Aucun secret dans l'appli** : la clé Anthropic et le secret HMAC n'existent que sur le serveur.
>
> **À vérifier (sans rien changer si c'est déjà conforme)**
> 1. `lib/config.dart` : `kApiBaseUrl` lit `API_BASE_URL` ; pas d'URL en dur, pas de `http://`.
> 2. Android : `INTERNET` dans `AndroidManifest.xml` (build release) ; pas de `usesCleartextTraffic`.
> 3. `lib/api.dart` : lit `error.code` et le statut ; gère `429` (trop de demandes), `503`/`404` sur
>    `/themes/generate` (IA indisponible) ; délai de 90 s pour `/themes/generate` (la génération dure jusqu'à ~80 s).
> 4. Le `201` de `POST /themes/generate` est bien traité comme un succès (tout `2xx` l'est) ; `POST /profile/results`
>    renvoie `201` la 1re fois et `200` si la partie est rejouée (idempotent sur `client_id`) : les deux = succès.
> 5. Les **303 thèmes** du serveur sont ceux de `assets/themes_seed.json` (mêmes `id`) : le secours hors ligne reste
>    cohérent. `GET /themes` et `GET /themes/{id}` renvoient `category` (10 catégories) ; vérifier que les puces de
>    filtre se construisent bien depuis ce champ quand les thèmes viennent de l'API (absent = « Autres »).
>
> 6. **Suppression d'une seule partie (v1.3)** : `DELETE /api/v1/profile/results/{client_id}` avec `X-User-Email`, sans corps,
>    `client_id` = celui envoyé à `POST /profile/results`. Réponse `204` dans tous les cas où l'email est valide (partie
>    supprimée, inexistante ou profil inexistant) : traiter tout `2xx` comme un succès. `400 invalid_client_id` si le
>    `client_id` fait moins de 8 ou plus de 64 caractères. Ne supprime jamais le profil. Rejouer le même `client_id` recrée la partie.
>
> **Test de bout en bout** (contre la vraie API) : lancer l'appli avec `--dart-define=API_BASE_URL=https://api.mosaik.ahua.fr`,
> puis : liste des thèmes → jouer « La fin du monde » → lier un email avec consentement → vérifier que la partie remonte
> dans l'historique (`GET /profile/results`) et que le score affiché est celui du serveur → rejouer l'envoi (pas de
> doublon) → générer un thème sur mesure → supprimer UNE partie depuis le Profil (elle disparaît aussi du serveur) → supprimer le profil depuis l'appli (tout disparaît).
> Utilise une adresse de test, pas une vraie adresse personnelle.
>
> **Règles**
> - Ne modifie pas le contrat. Si tu penses qu'il manque une route ou un champ, propose-le d'abord.
> - Le score est recalculé par le serveur : l'appli peut afficher le sien tout de suite, mais celui du serveur fait foi
>   après synchronisation.
> - Ne mets jamais d'email dans les logs ni dans l'URL.
> - Avant publication Google Play : politique de confidentialité en ligne (`https://api.mosaik.ahua.fr/confidentialite`).
> - Fiche Play « Sécurité des données » : déclarer **e-mail** + **activité dans l'appli** (résultats) collectés par *votre* service,
>   et **Publicité** + **Identifiant publicitaire** collectés par **AdMob / Google** (pas par l'API). Pas d'analytics maison.
