#!/bin/sh
# Navegador del agente en una instalación con docker compose (servidor con el código, instalación
# descargada o el botón "Actualizar"). Deja en .env:
#   - COMPOSE_PROFILES con "navegador" (el servicio navegador de docker-compose.yml),
#   - NAVEGADOR_SECRETO: la ruta secreta del servidor de Chromium (playwright run-server),
#   - NAVEGADOR_URL: con la que el agente se conecta (ws://navegador:3000/<secreto>).
# LEYGO_NAVEGADOR=0 en .env lo apaga (saca el perfil y la URL).
# Uso: sh deploy/navegador.sh   (desde la carpeta de la instalación). Es idempotente.
[ -f .env ] || exit 0
leer() { grep -E "^$1=" .env | tail -n1 | cut -d= -f2- | sed -e "s/^['\"]//" -e "s/['\"]\$//"; }
# Copia temporal del .env (tiene todas las claves): mktemp la crea 0600; antes quedaba con los permisos por defecto.
tmpenv() { mktemp ".env.navegador.XXXXXX"; }
poner() { # clave valor (reemplaza la primera, borra repetidas)
  t="$(tmpenv)" || return 1
  if grep -qE "^$1=" .env; then awk -v k="$1" -v v="$2" 'BEGIN{FS=OFS="="} $1==k { if (!h) { print k "=" v; h=1 } next } {print}' .env > "$t"
  else cat .env > "$t"; printf '%s=%s\n' "$1" "$2" >> "$t"; fi
  cat "$t" > .env; rm -f "$t"
}
quitar() { t="$(tmpenv)" || return 1; awk -v k="$1" 'BEGIN{FS="="} $1!=k {print}' .env > "$t"; cat "$t" > .env; rm -f "$t"; }
perfiles="$(leer COMPOSE_PROFILES)"
sin_nav="$(printf '%s' "$perfiles" | awk 'BEGIN{RS=",";ORS=""} $0!="" && $0!="navegador" {printf "%s%s", s, $0; s=","}')"

if [ "$(leer LEYGO_NAVEGADOR)" = 0 ]; then
  [ "$perfiles" = "$sin_nav" ] || poner COMPOSE_PROFILES "$sin_nav"
  grep -qE '^NAVEGADOR_URL=' .env && quitar NAVEGADOR_URL
  echo "  • Navegador → apagado (LEYGO_NAVEGADOR=0 en .env)"
  exit 0
fi
s="$(leer NAVEGADOR_SECRETO)"
if ! printf '%s' "$s" | grep -qE '^[A-Za-z0-9]{24,64}$'; then
  s="$(head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | cut -c1-32)"
  poner NAVEGADOR_SECRETO "$s"
fi
[ "$(leer NAVEGADOR_URL)" = "ws://navegador:3000/$s" ] || poner NAVEGADOR_URL "ws://navegador:3000/$s"
case ",$perfiles," in *,navegador,*) ;; *) poner COMPOSE_PROFILES "${sin_nav:+$sin_nav,}navegador" ;; esac
echo "  • Navegador → activo (Chromium compartido; LEYGO_NAVEGADOR=0 en .env para no usarlo)"
