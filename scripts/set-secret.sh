#!/usr/bin/env bash
#
# set-secret.sh <projet> <VARIABLE>
#
# Enregistre UNE variable secrète dans /srv/projects/<projet>/.env (ex : ANTHROPIC_API_KEY) sans qu'elle quitte le
# serveur : la valeur se tape (ou se colle) en silence, rien ne s'affiche, elle n'est jamais passée en argument de
# commande (invisible dans `ps`), ni écrite ailleurs que dans le .env (permissions 600, ancienne version sauvegardée).
# Remplace la ligne si la variable existe déjà. Un redémarrage du conteneur est nécessaire ensuite :
#   cd /srv/projects/<projet> && docker compose up -d --force-recreate
#
set -uo pipefail

NAME="${1:-}"; VAR="${2:-}"
[[ "$NAME" =~ ^[a-z][a-z0-9]{1,19}$ && "$VAR" =~ ^[A-Z][A-Z0-9_]{1,63}$ ]] || { echo "Usage : $0 <projet> <VARIABLE_EN_MAJUSCULES>" >&2; exit 1; }

PROJECTS_DIR="${PROJECTS_DIR:-/srv/projects}"
ENV_FILE="$PROJECTS_DIR/$NAME/.env"
[[ -f "$ENV_FILE" ]] || { echo "Fichier introuvable : $ENV_FILE (le projet existe-t-il ?)" >&2; exit 1; }
[[ -w "$ENV_FILE" ]] || { echo "Fichier non modifiable par '$(id -un)' : $ENV_FILE" >&2; exit 1; }

# Caractères refusés dans une valeur du .env (guillemets, espaces, $, #, antislash...) : docker compose les interpréterait.
SAFE_VALUE_RE='^[A-Za-z0-9._:/+=@-]+$'

read -r -s -p "Valeur de $VAR pour « $NAME » (saisie masquée, rien ne s'affiche) : " value; echo
[[ ${#value} -ge 8 && "$value" =~ $SAFE_VALUE_RE ]] || { echo "[ERREUR] Valeur invalide (8 caractères minimum, sans espace ni guillemet)." >&2; exit 1; }

umask 077
backup="$ENV_FILE.bak-$(date +%Y%m%d-%H%M%S)"
cp -p "$ENV_FILE" "$backup" && chmod 600 "$backup"
tmp="$(mktemp "$ENV_FILE.XXXXXX")"
{ grep -v "^${VAR}=" "$ENV_FILE" || true; } > "$tmp"
[[ -s "$tmp" && "$(tail -c1 "$tmp" | wc -l)" -eq 0 ]] && printf '\n' >> "$tmp"
printf '%s=%s\n' "$VAR" "$value" >> "$tmp"
unset value
chmod 600 "$tmp"
mv "$tmp" "$ENV_FILE"

echo "  $VAR enregistrée dans le .env de « $NAME » (permissions $(stat -c '%a' "$ENV_FILE" 2>/dev/null || stat -f '%Lp' "$ENV_FILE"))."
echo "  Ancienne version conservée : $(basename "$backup") (même dossier, permissions 600)."
echo "  Pour la prendre en compte : cd $PROJECTS_DIR/$NAME && docker compose up -d --force-recreate"
