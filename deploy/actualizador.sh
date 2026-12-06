#!/bin/sh
# Servicio "actualizador" de leygo (contenedor docker:cli con acceso a Docker).
#
# Es lo que ejecuta el botón "Actualizar" de la interfaz. El agente no tiene acceso a Docker: deja
# data/actualizacion/pedido.json con la versión y este servicio, cada pocos segundos:
#   1. valida la versión (solo números: 1.2.3),
#   2. si .env fija LEYGO_VERSION, la cambia a la nueva; si no, usa "latest" (que es la nueva: solo se
#      puede pedir la última publicada) y así un `docker compose up -d` posterior no vuelve atrás,
#   3. baja las imágenes de agent y gui y reinicia solo esos dos servicios.
# No ejecuta nada que venga del pedido además de ese número de versión.
#
# En un servidor que compila desde el código (hay Dockerfile; lo activa deploy.sh con el perfil
# actualizador-codigo) hace lo mismo que deploy.sh: git pull, build de agent y gui y los reinicia.
# Para el pull usa una copia de las llaves SSH del servidor (montadas de solo lectura).
#
# En la instalación descargada, antes de bajar las imágenes trae también los archivos de instalación
# de esa versión (docker-compose.yml, Caddyfile y los scripts de deploy/, como ./instalar.sh): así el
# botón recibe servicios nuevos, como el ejecutor aislado de apps y servidores MCP locales. Los baja del
# tag de la versión (v1.9.0) y solo los usa si coinciden con SHA256SUMS y ese archivo trae la firma de
# leygo (la llave pública va en este script). Si algo no coincide, la actualización se detiene.
# Al arrancar deja configurado ese ejecutor (deploy/apps.sh) y, si cambió el .env, reinicia el agente.
#
# Anota su latido (actualizador.json), el avance (estado.json) y el registro (ultima.log) en la misma
# carpeta. Esa carpeta la puede escribir el agente: de ahí solo se lee el pedido y se publican esos tres
# archivos (con nombre al azar y mv, sin seguir enlaces). Lo que se descarga, el registro mientras se
# escribe y los respaldos van a lugares que el agente no ve.
# Corre dentro de la carpeta de la instalación, montada en la misma ruta que en tu computador
# (LEYGO_DIR), para que docker compose encuentre ./data, ./config y el .env como siempre.
set -u

DIR="${LEYGO_DIR:-}"
[ -n "$DIR" ] && [ -f "$DIR/docker-compose.yml" ] || { echo "actualizador: LEYGO_DIR no apunta a la instalación ($DIR). Corre ./instalar.sh de nuevo."; sleep 3600; exit 1; }
cd "$DIR" || exit 1

A=data/actualizacion
[ -L "$A" ] && rm -f "$A"
mkdir -p "$A" && [ -d "$A" ] && [ ! -L "$A" ] && chmod 1777 "$A" 2>/dev/null
PRIV="$(mktemp -d)"   # dentro de este contenedor: el agente no lo ve
LOG="$PRIV/ultima.log"; : > "$LOG"
RESPALDO=.leygo-respaldo
modo=imagenes; [ -f Dockerfile ] && modo=codigo
INTERVALO="${ACTUALIZADOR_INTERVALO:-5}"

# JSON mínimo sin jq: los textos se limpian de comillas, barras y saltos de línea.
limpio() { printf '%s' "$1" | tr '\n\r\t' '   ' | sed -e 's/\\/\//g' -e 's/"/'"'"'/g' | cut -c1-600; }
publicar() { # nombre (en $A) · lee de la entrada. Archivo nuevo con nombre al azar y mv: no sigue enlaces.
  _t="$(mktemp "$A/.p.XXXXXX" 2>/dev/null)" || { cat >/dev/null; return 1; }
  cat > "$_t" && chmod 644 "$_t" && mv -f "$_t" "$A/$1" || rm -f "$_t"
}
escribir() { printf '%s\n' "$2" | publicar "$1"; }
publicar_log() { publicar ultima.log < "$LOG"; }
estado() { # id estado version [error]
  e=""; [ -n "${4:-}" ] && e=",\"error\":\"$(limpio "$4")\""
  hasta=""; case "$2" in listo|error) hasta=",\"hasta\":$(date +%s)000" ;; esac
  escribir estado.json "{\"id\":\"$1\",\"estado\":\"$2\",\"version\":\"$3\",\"desde\":${desde}000${hasta}${e}}"
  publicar_log
}
leer() { sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$2" | head -n1; }
fijada() { grep -qE '^LEYGO_VERSION=[^[:space:]#]' .env 2>/dev/null; }
fijar_version() {
  awk -v v="$1" 'BEGIN{FS=OFS="="} $1=="LEYGO_VERSION" && !h {print "LEYGO_VERSION=" v; h=1; next} {print}' .env > "$PRIV/.env.tmp" && cat "$PRIV/.env.tmp" > .env && rm -f "$PRIV/.env.tmp"
}

if [ "$modo" = codigo ]; then
  command -v git >/dev/null 2>&1 || apk add --no-cache git openssh-client >/dev/null 2>&1 || echo "actualizador: no se pudo instalar git"
  if [ -d /root/.ssh-host ]; then
    mkdir -p /root/.ssh && cp -R /root/.ssh-host/. /root/.ssh/ 2>/dev/null
    chmod 700 /root/.ssh; chmod 600 /root/.ssh/* 2>/dev/null; chmod 644 /root/.ssh/*.pub /root/.ssh/known_hosts 2>/dev/null
  fi
  git config --global --add safe.directory "$DIR" 2>/dev/null
fi

# Servidor con el código: igual que deploy.sh (git pull, build y reinicio de agent y gui).
# Si sobre el código se corrió el instalador de leygo.cl, docker-compose.yml, instalar.sh y otros
# quedaron con la versión descargada (sin build:) y git pull no puede avanzar: se vuelve a los del código.
restaurar_descargados() {
  [ -f Dockerfile ] || return 0
  git diff --quiet -- docker-compose.yml 2>/dev/null && return 0
  grep -qE '^[[:space:]]+build:' docker-compose.yml && return 0
  local f l=""
  for f in docker-compose.yml instalar.sh instalar.ps1 deploy/actualizador.sh deploy/Caddyfile .env.example README.md LICENCIA.txt; do
    git ls-files --error-unmatch "$f" >/dev/null 2>&1 && ! git diff --quiet -- "$f" && l="$l $f"
  done
  [ -n "$l" ] || return 0
  echo "Estos archivos eran los de la instalación descargada (leygo.cl/instalar.sh), no los del código:$l"
  echo "Vuelvo a los del código (tu .env, config/ y data/ no se tocan)."
  # shellcheck disable=SC2086
  git checkout -- $l
}
# La configuración de canales que guardas en la GUI vive en data/canales.json. Las versiones anteriores
# la escribían en config/channels.json (que viene con el código) y eso trababa git pull: se mueve a data/.
liberar_canales() {
  git ls-files --error-unmatch config/channels.json >/dev/null 2>&1 || return 0
  git diff --quiet -- config/channels.json 2>/dev/null && return 0
  mkdir -p data
  if [ ! -f data/canales.json ]; then
    cp config/channels.json data/canales.json
    echo "Tu configuración de canales pasa a data/canales.json; config/channels.json vuelve a la del código."
  else
    cp config/channels.json "data/channels.json.antes-$(date +%Y%m%d-%H%M%S)"
    echo "config/channels.json tenía cambios locales: quedaron respaldados en data/ y vuelve a la versión del código."
  fi
  git checkout -- config/channels.json
}
actualizar_codigo() { # id version
  estado "$1" descargando "$2"
  restaurar_descargados >> "$LOG" 2>&1
  liberar_canales >> "$LOG" 2>&1
  CADDY_ANTES="$(cksum < deploy/Caddyfile 2>/dev/null)"
  if ! git pull --ff-only > "$LOG" 2>&1; then estado "$1" error "$2" "git pull falló: $(tail -n 3 "$LOG")"; return; fi
  git fetch --tags -q >> "$LOG" 2>&1 || true
  VERSION_APP="$(git describe --tags --always 2>/dev/null || echo dev)"; export VERSION_APP
  if ! docker compose build agent >> "$LOG" 2>&1 || ! docker compose build gui >> "$LOG" 2>&1; then
    estado "$1" error "$2" "No se pudo compilar: $(tail -n 3 "$LOG")"; return
  fi
  estado "$1" reiniciando "$2"
  navegador
  if docker compose up -d --no-deps agent gui >> "$LOG" 2>&1; then
    navegador_arriba
    # El Caddyfile se monta como archivo: si el pull lo cambió, Caddy solo lo lee al reiniciarse.
    if [ "$(cksum < deploy/Caddyfile 2>/dev/null)" != "$CADDY_ANTES" ]; then docker compose restart caddy >> "$LOG" 2>&1 || echo "actualizador: no se pudo reiniciar caddy (ver $A/ultima.log)"; fi
    estado "$1" listo "$2"; echo "actualizador: listo, $VERSION_APP"
    # Si el pull trajo un actualizador nuevo, se reinicia para usarlo (Docker lo vuelve a levantar).
    if [ "$(cksum < deploy/actualizador.sh)" != "$ESTE" ]; then echo "actualizador: hay uno nuevo, me reinicio"; docker restart "$(hostname)" >/dev/null 2>&1; fi
  else estado "$1" error "$2" "No se pudo reiniciar: $(tail -n 3 "$LOG")"; fi
}

# Navegador del agente: deploy/navegador.sh deja el perfil y la URL en .env; después se levanta (y se
# baja su imagen si hace falta). Si falla, la actualización sigue: el navegador es opcional.
ESTE="$(cksum < deploy/actualizador.sh)"

# Archivos de instalación de la versión pedida (solo la instalación descargada; con el código los trae git pull).
# LEYGO_FUENTE: el repositorio público de distribución (sin rama ni tag).
FIRMA_LEYGO='leygo namespaces="leygo-distribucion" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGgEil6HnKylAkba4eih8l7Ou5P9+y5pbip7MiFo385I'
FUENTE="${LEYGO_FUENTE:-https://raw.githubusercontent.com/JesusMaster/leygo}"; FUENTE="${FUENTE%/}"; FUENTE="${FUENTE%/main}"   # sin rama: se le agrega el tag
bajar() { # url destino
  command -v curl >/dev/null 2>&1 || apk add --no-cache curl >/dev/null 2>&1 || true
  if command -v curl >/dev/null 2>&1; then curl -fsSL --max-time 60 "$1" -o "$2"; else wget -q -T 60 -O "$2" "$1"; fi
  [ -s "$2" ]
}
suma() { sha256sum "$1" | cut -d' ' -f1; }
firma_ok() { # carpeta con SHA256SUMS y SHA256SUMS.sig
  case "$FIRMA_LEYGO" in *ssh-ed25519*) ;; *) echo "actualizador: este actualizador no trae la llave de firma de leygo"; return 1 ;; esac
  command -v ssh-keygen >/dev/null 2>&1 || apk add --no-cache openssh-keygen >/dev/null 2>&1 || true
  command -v ssh-keygen >/dev/null 2>&1 || { echo "actualizador: no se pudo instalar ssh-keygen para verificar la firma"; return 1; }
  printf '%s\n' "$FIRMA_LEYGO" > "$1/.firmantes"
  ssh-keygen -Y verify -f "$1/.firmantes" -I leygo -n leygo-distribucion -s "$1/SHA256SUMS.sig" < "$1/SHA256SUMS" >/dev/null 2>&1
}
# Baja la versión $1 a la carpeta $2: 0 = verificada · 1 = no coincide (no se usa nada) · 2 = no se pudo bajar.
traer_version() {
  _b="$FUENTE/v$1"; _d="$2"
  bajar "$_b/SHA256SUMS" "$_d/SHA256SUMS" && bajar "$_b/SHA256SUMS.sig" "$_d/SHA256SUMS.sig" || return 2
  firma_ok "$_d" || { echo "actualizador: SHA256SUMS de la versión $1 no tiene la firma de leygo"; return 1; }
  grep -qE '^[0-9a-f]{64}  VERSION$' "$_d/SHA256SUMS" || { echo "actualizador: SHA256SUMS de la versión $1 no dice qué versión es"; return 1; }
  while read -r _h _f; do
    case "$_f" in /*|*..*|SHA256SUMS*) echo "actualizador: ruta no permitida en SHA256SUMS: $_f"; return 1 ;; esac
    printf '%s %s' "$_h" "$_f" | grep -qE '^[0-9a-f]{64} [A-Za-z0-9._/-]+$' || { echo "actualizador: línea no válida en SHA256SUMS"; return 1; }
    mkdir -p "$_d/$(dirname "$_f")"
    bajar "$_b/$_f" "$_d/$_f" || return 2
    [ "$(suma "$_d/$_f")" = "$_h" ] || { echo "actualizador: $_f de la versión $1 no coincide con SHA256SUMS"; return 1; }
  done < "$_d/SHA256SUMS"
  [ "$(tr -d ' \r\n' < "$_d/VERSION")" = "$1" ] || { echo "actualizador: lo publicado como $1 es otra versión"; return 1; }
}
sincronizar() { # version → 0 listo (o sin cambios posibles) · 1 los archivos no son los firmados: no actualizar
  [ "$modo" = imagenes ] || return 0
  N="$PRIV/nuevos"; rm -rf "$N"; mkdir -p "$N"
  r=0; traer_version "$1" "$N" || r=$?
  if [ "$r" = 1 ]; then rm -rf "$N"; return 1; fi
  if [ "$r" = 2 ]; then rm -rf "$N"; echo "actualizador: no se pudieron bajar los archivos de instalación de la versión $1 (sigo con los que hay)"; return 0; fi
  echo "actualizador: archivos de la versión $1 verificados con la firma de leygo"
  # Nada que no se pueda leer: un docker-compose.yml que docker no valida o un script con errores se descarta.
  if [ -f "$N/docker-compose.yml" ] && ! docker compose -f "$N/docker-compose.yml" --project-directory "$DIR" config -q >/dev/null 2>&1; then
    rm -f "$N/docker-compose.yml"; echo "actualizador: el docker-compose.yml nuevo no es válido aquí (sigo con el que hay)"
  fi
  for f in deploy/actualizador.sh deploy/navegador.sh deploy/apps.sh; do
    [ -f "$N/$f" ] && ! sh -n "$N/$f" 2>/dev/null && { rm -f "$N/$f"; echo "actualizador: $f nuevo con errores (sigo con el que hay)"; }
  done
  mkdir -p "$RESPALDO/deploy"
  for f in docker-compose.yml deploy/Caddyfile deploy/actualizador.sh deploy/navegador.sh deploy/apps.sh VERSION; do
    [ -f "$N/$f" ] || continue
    cmp -s "$N/$f" "$f" 2>/dev/null && continue
    [ -f "$f" ] && cp "$f" "$RESPALDO/$f"
    case "$f" in *.sh) chmod +x "$N/$f" ;; esac
    mv -f "$N/$f" "$f" && echo "actualizador: $f actualizado (el anterior queda en $RESPALDO)"
  done
  rm -rf "$N"
}

navegador() { [ -f deploy/navegador.sh ] && sh deploy/navegador.sh >> "$LOG" 2>&1; [ -f deploy/apps.sh ] && sh deploy/apps.sh >> "$LOG" 2>&1; return 0; }
navegador_arriba() {
  # El ejecutor de apps usa la imagen del agente: se recrea con la versión nueva.
  if grep -qE '^COMPOSE_PROFILES=.*apps' .env 2>/dev/null; then docker compose up -d --no-deps apps >> "$LOG" 2>&1 || echo "actualizador: el ejecutor de apps no arrancó (ver $A/ultima.log)"; fi
  if grep -qE '^COMPOSE_PROFILES=.*mcp' .env 2>/dev/null; then docker compose up -d --no-deps mcp >> "$LOG" 2>&1 || echo "actualizador: el contenedor de servidores MCP no arrancó (ver $A/ultima.log)"; fi
  grep -qE '^COMPOSE_PROFILES=.*navegador' .env 2>/dev/null || return 0
  docker compose up -d --no-deps navegador >> "$LOG" 2>&1 || echo "actualizador: el navegador no arrancó (ver $A/ultima.log)"
}

# Al arrancar: el ejecutor aislado configurado y corriendo. Si el .env cambió, el agente se reinicia para
# leer APPS_RUNNER_URL (una instalación anterior al ejecutor lo recibe así, sin pasos a mano).
ajustar_ejecutor() {
  [ -f deploy/apps.sh ] || return 0
  grep -qE '^[[:space:]]+apps:' docker-compose.yml || return 0
  antes="$(cksum < .env 2>/dev/null)"
  sh deploy/apps.sh >> "$LOG" 2>&1
  # Servidores MCP locales en su propio contenedor (aparte del de las apps).
  if grep -qE '^COMPOSE_PROFILES=.*mcp' .env 2>/dev/null && grep -qE '^[[:space:]]+mcp:' docker-compose.yml; then
    docker compose up -d --no-deps mcp >> "$LOG" 2>&1 || echo "actualizador: el contenedor de servidores MCP no arrancó (ver $A/ultima.log)"
  fi
  grep -qE '^COMPOSE_PROFILES=.*apps' .env 2>/dev/null || return 0
  docker compose up -d --no-deps apps >> "$LOG" 2>&1 || { echo "actualizador: el ejecutor de apps no arrancó (ver $A/ultima.log)"; return 0; }
  # También si el agente corre con una configuración anterior (sin la dirección de un ejecutor).
  ag="$(docker compose ps -q agent 2>/dev/null | head -n1)"
  sin_ej=0
  if [ -n "$ag" ]; then
    envag="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$ag" 2>/dev/null)"
    printf '%s\n' "$envag" | grep -q '^APPS_RUNNER_URL=' || sin_ej=1
    grep -qE '^MCP_RUNNER_URL=' .env && ! printf '%s\n' "$envag" | grep -q '^MCP_RUNNER_URL=' && sin_ej=1
  fi
  if [ "$(cksum < .env 2>/dev/null)" != "$antes" ] || [ "$sin_ej" = 1 ]; then
    echo "actualizador: ejecutor aislado activado; reinicio el agente para que lo use"
    docker compose up -d --no-deps agent >> "$LOG" 2>&1 || echo "actualizador: no se pudo reiniciar el agente (ver $A/ultima.log)"
  fi
}
ajustar_ejecutor
publicar_log

# Contraseña del Redis y el Qdrant de Docker: leygo la deja en data/servicios/<servicio>/clave cuando la persona
# la genera o la escribe en la interfaz. Cuando ese archivo aparece o cambia, el contenedor se vuelve a crear para
# que arranque leyéndolo (Qdrant no la toma de otra forma; a Redis leygo ya se la puso en caliente y esto solo deja
# su arranque al día). Quien no le puso contraseña a nada no tiene esos archivos y sus contenedores no se tocan.
# El archivo no se lee aquí (solo fecha y tamaño): lo lee el propio contenedor al arrancar.
claves_servicios() {
  for s in redis qdrant; do
    f="data/servicios/$s/clave"
    [ -f "$f" ] && [ ! -L "$f" ] && [ -s "$f" ] || continue
    grep -qE "data/servicios/$s:/clave" docker-compose.yml 2>/dev/null || continue
    grep -qE "^COMPOSE_PROFILES=(.*,)?($s|local)(,|\$)" .env 2>/dev/null || continue
    marca="$(stat -c '%Y-%s' "$f" 2>/dev/null || stat -f '%m-%z' "$f" 2>/dev/null)"
    [ -n "$marca" ] || continue
    [ "$marca" = "$(cat "$A/clave-$s.marca" 2>/dev/null)" ] && continue
    echo "actualizador: contraseña de $s nueva o cambiada; su contenedor arranca de nuevo para tomarla"
    if [ "$s" = qdrant ]; then docker compose up -d --no-deps --force-recreate qdrant >> "$LOG" 2>&1
    else docker compose up -d --no-deps redis >> "$LOG" 2>&1; fi
    if [ $? -eq 0 ]; then escribir "clave-$s.marca" "$marca"; else echo "actualizador: no se pudo recrear $s (ver $A/ultima.log)"; fi
  done
}
claves_servicios

echo "actualizador: vigilando $DIR/$A (modo $modo)"
while :; do
  escribir actualizador.json "{\"ts\":$(date +%s),\"modo\":\"$modo\",\"sincroniza\":true}"
  claves_servicios
  # Un enlace en lugar del pedido no se lee (llevaría a leer como root otro archivo).
  if [ -L "$A/pedido.json" ]; then rm -f "$A/pedido.json"; echo "actualizador: pedido.json era un enlace, se descarta"; fi
  if [ -f "$A/pedido.json" ]; then
    id="$(leer id "$A/pedido.json")"; v="$(leer version "$A/pedido.json")"
    rm -f "$A/pedido.json"
    desde=$(date +%s)
    id="$(printf '%s' "$id" | tr -cd 'a-f0-9' | cut -c1-24)"
    if ! printf '%s' "$v" | grep -qE '^[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,6}$'; then
      estado "$id" error "$(limpio "$v")" "Versión inválida"
    elif [ "$modo" = codigo ]; then
      echo "actualizador: actualizando desde el código (pedido $id)"
      actualizar_codigo "$id" "$v"
    else
      echo "actualizador: actualizando a $v (pedido $id)"
      estado "$id" descargando "$v"
      CADDY_ANTES="$(cksum < deploy/Caddyfile 2>/dev/null)"
      : > "$LOG"
      if ! sincronizar "$v" >> "$LOG" 2>&1; then
        estado "$id" error "$v" "Los archivos de instalación de la versión $v no son los que firmó leygo: no se actualizó nada. $(tail -n 2 "$LOG")"
      elif fijada && ! fijar_version "$v"; then
        estado "$id" error "$v" "No se pudo fijar LEYGO_VERSION en .env"
      elif ! docker compose pull --quiet agent gui >> "$LOG" 2>&1; then
        estado "$id" error "$v" "No se pudieron descargar las imágenes de la versión $v: $(tail -n 3 "$LOG")"
      else
        estado "$id" reiniciando "$v"
        navegador
        if docker compose up -d --no-deps agent gui >> "$LOG" 2>&1; then
          navegador_arriba
          if [ "$(cksum < deploy/Caddyfile 2>/dev/null)" != "$CADDY_ANTES" ]; then docker compose restart caddy >> "$LOG" 2>&1 || echo "actualizador: no se pudo reiniciar caddy (ver $A/ultima.log)"; fi
          estado "$id" listo "$v"
          echo "actualizador: listo, leygo $v"
          if [ "$(cksum < deploy/actualizador.sh)" != "$ESTE" ]; then echo "actualizador: hay uno nuevo, me reinicio"; docker restart "$(hostname)" >/dev/null 2>&1; fi
        else
          estado "$id" error "$v" "No se pudo reiniciar: $(tail -n 3 "$LOG")"
        fi
      fi
    fi
  fi
  sleep "$INTERVALO"
done
