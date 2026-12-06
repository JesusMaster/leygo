#!/bin/sh
# Ejecutores aislados en una instalación con docker compose: el de las apps (Artifacts → Apps) y el de los
# servidores MCP locales, cada uno en su contenedor. Deja en .env:
#   - COMPOSE_PROFILES con "apps" y "mcp" (los servicios de docker-compose.yml: la imagen del agente con
#     otro comando, sin el .env de leygo y viendo solo data/apps o data/mcp),
#   - APPS_RUNNER_TOKEN / MCP_RUNNER_TOKEN: las claves con que el agente les habla (distintas),
#   - APPS_RUNNER_URL=http://apps:4100 y MCP_RUNNER_URL=http://mcp:4100.
#   - APPS_RUNNER_MODO=apps: el ejecutor de apps ya no corre servidores MCP.
# LEYGO_MCP=0 en .env apaga el de MCP (los servidores locales no corren en el servidor).
# LEYGO_APPS=0 en .env apaga el de las apps: en un servidor, entonces las apps no se compilan ni corren (dentro del agente su
# código podría leer las claves de leygo). LEYGO_APPS_LOCAL=1 las deja correr dentro del agente igual.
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
clave() { printf '%s' "$1" | grep -qE '^[A-Za-z0-9]{32,64}$'; }
nueva() { head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-40; }
# La carpeta la crea este script (con el mismo dueño que data/): si la creara Docker quedaría de root
# y ni el agente ni el ejecutor podrían escribir en ella.
carpeta() { mkdir -p "$1" 2>/dev/null && chown "$(stat -c '%u:%g' data 2>/dev/null || stat -f '%u:%g' data)" "$1" 2>/dev/null; }
sin_perfil() { printf '%s' "$(leer COMPOSE_PROFILES)" | awk -v p="$1" 'BEGIN{RS=",";ORS=""} $0!="" && $0!=p {printf "%s%s", s, $0; s=","}'; }
con_perfil() { case ",$(leer COMPOSE_PROFILES)," in *,$1,*) ;; *) r="$(sin_perfil "$1")"; poner COMPOSE_PROFILES "${r:+$r,}$1" ;; esac; }
quitar_perfil() { r="$(sin_perfil "$1")"; [ "$(leer COMPOSE_PROFILES)" = "$r" ] || poner COMPOSE_PROFILES "$r"; }

# Carpetas donde leygo deja la contraseña del Redis y el Qdrant de Docker (cada contenedor monta la suya en
# /clave). Solo las carpetas: la contraseña la pone la persona desde la interfaz (el asistente de configuración
# en una instalación nueva; Ajustes → Sistema en una que ya funciona). Sin el archivo, todo sigue igual.
carpeta data/servicios; carpeta data/servicios/redis; carpeta data/servicios/qdrant

# Servidores MCP locales: su propio contenedor (aparte de las apps, para que el código de una app no lea sus
# credenciales). El de las apps queda solo para apps, también con LEYGO_MCP=0.
[ "$(leer APPS_RUNNER_MODO)" = apps ] || poner APPS_RUNNER_MODO apps
if [ "$(leer LEYGO_MCP)" = 0 ]; then
  quitar_perfil mcp
  grep -qE '^MCP_RUNNER_URL=' .env && quitar MCP_RUNNER_URL
  echo "  • MCP → sin contenedor aparte (LEYGO_MCP=0 en .env): los servidores MCP locales no corren en este servidor"
else
  carpeta data/mcp
  m="$(leer MCP_RUNNER_TOKEN)"
  if ! clave "$m" || [ "$m" = "$(leer APPS_RUNNER_TOKEN)" ]; then poner MCP_RUNNER_TOKEN "$(nueva)"; fi
  [ "$(leer MCP_RUNNER_URL)" = "http://mcp:4100" ] || poner MCP_RUNNER_URL "http://mcp:4100"
  con_perfil mcp
  echo "  • MCP → servidores locales en su propio contenedor (LEYGO_MCP=0 en .env para no usarlo)"
fi

if [ "$(leer LEYGO_APPS)" = 0 ]; then
  quitar_perfil apps
  grep -qE '^APPS_RUNNER_URL=' .env && quitar APPS_RUNNER_URL
  echo "  • Apps → sin ejecutor aparte (LEYGO_APPS=0 en .env): las apps no se compilan en este servidor"
  exit 0
fi
carpeta data/apps
clave "$(leer APPS_RUNNER_TOKEN)" || poner APPS_RUNNER_TOKEN "$(nueva)"
[ "$(leer APPS_RUNNER_URL)" = "http://apps:4100" ] || poner APPS_RUNNER_URL "http://apps:4100"
con_perfil apps
echo "  • Apps → ejecutor aparte para compilar las apps (LEYGO_APPS=0 en .env para no usarlo)"
