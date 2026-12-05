#!/bin/sh
# Ejecutor de las apps (Artifacts → Apps) en una instalación con docker compose. Deja en .env:
#   - COMPOSE_PROFILES con "apps" (el servicio apps de docker-compose.yml: la imagen del agente con
#     otro comando, sin el .env de leygo y viendo solo data/apps),
#   - APPS_RUNNER_TOKEN: la clave con que el agente le habla,
#   - APPS_RUNNER_URL: http://apps:4100.
# LEYGO_APPS=0 en .env lo apaga: las apps se compilan dentro del agente, como procesos sin sus claves.
# Uso: sh deploy/apps.sh   (desde la carpeta de la instalación). Es idempotente.
[ -f .env ] || exit 0
leer() { grep -E "^$1=" .env | tail -n1 | cut -d= -f2- | sed -e "s/^['\"]//" -e "s/['\"]\$//"; }
# Copia temporal del .env (tiene todas las claves): mktemp la crea 0600; antes quedaba con los permisos por defecto.
tmpenv() { mktemp ".env.apps.XXXXXX"; }
poner() { # clave valor (reemplaza la primera, borra repetidas)
  t="$(tmpenv)" || return 1
  if grep -qE "^$1=" .env; then awk -v k="$1" -v v="$2" 'BEGIN{FS=OFS="="} $1==k { if (!h) { print k "=" v; h=1 } next } {print}' .env > "$t"
  else cat .env > "$t"; printf '%s=%s\n' "$1" "$2" >> "$t"; fi
  cat "$t" > .env; rm -f "$t"
}
quitar() { t="$(tmpenv)" || return 1; awk -v k="$1" 'BEGIN{FS="="} $1!=k {print}' .env > "$t"; cat "$t" > .env; rm -f "$t"; }
perfiles="$(leer COMPOSE_PROFILES)"
sin_apps="$(printf '%s' "$perfiles" | awk 'BEGIN{RS=",";ORS=""} $0!="" && $0!="apps" {printf "%s%s", s, $0; s=","}')"

if [ "$(leer LEYGO_APPS)" = 0 ]; then
  [ "$perfiles" = "$sin_apps" ] || poner COMPOSE_PROFILES "$sin_apps"
  grep -qE '^APPS_RUNNER_URL=' .env && quitar APPS_RUNNER_URL
  echo "  • Apps → se compilan dentro del agente (LEYGO_APPS=0 en .env)"
  exit 0
fi
# La carpeta la crea este script (con el mismo dueño que data/): si la creara Docker quedaría de root
# y ni el agente ni el ejecutor podrían escribir en ella.
mkdir -p data/apps 2>/dev/null && chown "$(stat -c '%u:%g' data 2>/dev/null || stat -f '%u:%g' data)" data/apps 2>/dev/null
s="$(leer APPS_RUNNER_TOKEN)"
if ! printf '%s' "$s" | grep -qE '^[A-Za-z0-9]{32,64}$'; then
  s="$(head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-40)"
  poner APPS_RUNNER_TOKEN "$s"
fi
[ "$(leer APPS_RUNNER_URL)" = "http://apps:4100" ] || poner APPS_RUNNER_URL "http://apps:4100"
case ",$perfiles," in *,apps,*) ;; *) poner COMPOSE_PROFILES "${sin_apps:+$sin_apps,}apps" ;; esac
echo "  • Apps → ejecutor aparte para compilar las apps (LEYGO_APPS=0 en .env para no usarlo)"
