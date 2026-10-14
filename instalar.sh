#!/usr/bin/env bash
# Instala o actualiza leygo con Docker en tu computador.
#
#   ./instalar.sh                      solo leygo (usa tu Redis, Qdrant y Ollama)
#   ./instalar.sh --redis --qdrant     además levanta Redis y Qdrant dentro de Docker
#   ./instalar.sh --todo               Redis + Qdrant + Ollama en Docker
#
# Opciones:
#   --redis        Redis en Docker (sesiones y conversaciones)
#   --qdrant       Qdrant en Docker (memoria vectorial)
#   --ollama       Ollama en Docker (modelos y embeddings locales)
#   --todo         los tres
#   --ninguno      ninguno en Docker (usa los tuyos o servicios en la nube)
#   --dominio X    dominio para Caddy (por defecto :80, http://localhost sin TLS)
#   --puerto N     puerto de la interfaz en tu computador (por defecto 80: http://localhost:N)
#   --version X    versión de leygo a instalar (por defecto la última; queda en .env)
#   --sin-build    no reconstruye ni descarga las imágenes
#   --sin-actualizador  sin el botón "Actualizar" de la interfaz (el servicio que tiene acceso a Docker)
#
# Con el código fuente (hay Dockerfile) arma las imágenes; en la instalación descargada de
# leygo.cl baja las ya compiladas (docker compose pull). Correrlo de nuevo actualiza.
#
# La selección queda en .env (COMPOSE_PROFILES): `./instalar.sh` sin opciones (o `docker compose up -d`)
# vuelve a levantar lo mismo. Para cambiarla, córrelo con otras opciones.
#
# Varios leygo en el mismo computador: cada uno en su carpeta y con su puerto
# (./instalar.sh --puerto 8080). Cada carpeta es un proyecto de Docker aparte, con sus datos.
set -euo pipefail
cd "$(dirname "$0")"

# Instalación descargada (sin Dockerfile): antes de nada trae la última versión de los archivos de
# instalación (docker-compose.yml, Caddyfile, actualizador y este mismo script). Así `./instalar.sh`
# también recibe servicios nuevos, como el actualizador del botón "Actualizar". Tus datos, tu .env y
# tu config/ no se tocan. LEYGO_SIN_DESCARGA=1 lo salta (lo usa el instalador de leygo.cl, que ya bajó todo).
FUENTE="${LEYGO_FUENTE:-https://raw.githubusercontent.com/JesusMaster/leygo/main}"
if [ ! -f Dockerfile ] && [ -z "${LEYGO_SIN_DESCARGA:-}" ] && command -v curl >/dev/null 2>&1; then
  echo "Revisando los archivos de instalación…"
  mkdir -p deploy
  faltaron=""
  for f in docker-compose.yml deploy/Caddyfile deploy/actualizador.sh deploy/navegador.sh deploy/apps.sh .env.example LICENCIA.txt README.md; do
    if curl -fsSL "$FUENTE/$f" -o "$f.tmp" 2>/dev/null; then mv "$f.tmp" "$f"; else rm -f "$f.tmp"; faltaron="$faltaron $f"; fi
  done
  chmod +x deploy/actualizador.sh 2>/dev/null || true
  [ -z "$faltaron" ] || echo "  ! No se pudieron bajar:$faltaron (sigo con los que tienes)."
  if curl -fsSL "$FUENTE/instalar.sh" -o instalar.sh.nuevo 2>/dev/null && [ -s instalar.sh.nuevo ]; then
    if ! cmp -s instalar.sh.nuevo instalar.sh; then
      mv instalar.sh.nuevo instalar.sh; chmod +x instalar.sh
      echo "  • instalar.sh actualizado: sigo con la versión nueva."
      LEYGO_SIN_DESCARGA=1 exec ./instalar.sh "$@"
    fi
  fi
  rm -f instalar.sh.nuevo
fi

redis=0; qdrant=0; ollama=0; dominio=""; build=1; eligio=0; version=""; puerto=""; actualizador=""
while [ $# -gt 0 ]; do
  case "$1" in
    --redis) redis=1; eligio=1 ;;
    --qdrant) qdrant=1; eligio=1 ;;
    --ollama) ollama=1; eligio=1 ;;
    --todo|--local) redis=1; qdrant=1; ollama=1; eligio=1 ;;
    --ninguno) eligio=1 ;;
    --dominio) shift; dominio="${1:-}" ;;
    --dominio=*) dominio="${1#*=}" ;;
    --sin-build) build=0 ;;
    --sin-actualizador) actualizador=0 ;;
    --con-actualizador) actualizador=1 ;;
    --puerto) shift; puerto="${1:-}" ;;
    --puerto=*) puerto="${1#*=}" ;;
    --version) shift; version="${1:-}" ;;
    --version=*) version="${1#*=}" ;;
    -h|--help) sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Opción desconocida: $1 (usa --help)"; exit 1 ;;
  esac
  shift
done

# ¿Se corrió el instalador de leygo.cl dentro de una instalación que ya existe? Crea una carpeta leygo
# dentro de la otra y, en vez de actualizar, armaría un leygo nuevo. Se para antes de tocar nada.
padre="$(cd .. && pwd)"
if [ ! -f .env ] && [ -f ../docker-compose.yml ] && [ -f ../.env ] && { [ -f ../instalar.sh ] || [ -f ../instalar.ps1 ]; }; then
  echo
  echo "✗ Esto se descargó dentro de otra instalación de leygo ($padre): seguir crearía un leygo nuevo"
  echo "  en $(pwd) en vez de actualizar el que tienes. No cambié nada."
  echo "  Para actualizar el que tienes:"
  echo "    cd \"$padre\" && ./instalar.sh"
  echo "  y borra la carpeta que se creó de más:"
  echo "    rm -rf \"$(pwd)\""
  echo "  Si de verdad quieres otro leygo aparte, instálalo desde otra carpeta (con --puerto 8080)."
  exit 1
fi

command -v docker >/dev/null || { echo "Falta Docker: instala Docker Desktop (https://docs.docker.com/get-docker/)"; exit 1; }
docker compose version >/dev/null 2>&1 || { echo "Falta 'docker compose' (viene con Docker Desktop o el plugin compose)"; exit 1; }

case "$puerto" in ""|*[!0-9]*) [ -z "$puerto" ] || { echo "El puerto debe ser un número (por ejemplo --puerto 8080)."; exit 1; } ;; esac

[ -f .env ] || { cp .env.example .env; chmod 600 .env; echo "✓ .env creado desde .env.example"; }
mkdir -p data config

# Lee y escribe variables de .env sin depender de sed -i (distinto en macOS y Linux).
leer() { grep -E "^$1=" .env | tail -n1 | cut -d= -f2- | sed -e 's/[[:space:]]*#.*$//' -e "s/^['\"]//" -e "s/['\"]$//" || true; }
poner() {
  local k="$1" v="$2" tmp
  tmp="$(mktemp)"
  if grep -qE "^$k=" .env; then
    awk -v k="$k" -v v="$v" 'BEGIN{FS=OFS="="} $1==k && !hecho {print k "=" v; hecho=1; next} {print}' .env > "$tmp"
  else
    cat .env > "$tmp"; printf '%s=%s\n' "$k" "$v" >> "$tmp"
  fi
  cat "$tmp" > .env; rm -f "$tmp"
}
# Dentro de Docker "localhost" es el propio contenedor: tu computador es host.docker.internal.
local_a_host() { printf '%s' "$1" | sed -E 's#(localhost|127\.0\.0\.1)#host.docker.internal#'; }
es_local() { printf '%s' "$1" | grep -qE '(^|//)(localhost|127\.0\.0\.1)(:|/|$)'; }
# Apunta al servicio de Docker de leygo (que se apaga si no se elige).
es_docker() { printf '%s' "$1" | grep -qE "^(https?://)?$2(:|/|$)"; }

# Sin opciones de servicios: se repite la selección anterior.
if [ $eligio = 0 ] && grep -qE '^COMPOSE_PROFILES=' .env; then
  prev=",$(leer COMPOSE_PROFILES),"
  case "$prev" in *,redis,*|*,local,*) redis=1 ;; esac
  case "$prev" in *,qdrant,*|*,local,*) qdrant=1 ;; esac
  case "$prev" in *,ollama,*|*,local,*) ollama=1 ;; esac
  echo "Misma selección que la vez anterior ($(leer COMPOSE_PROFILES | sed 's/^$/ninguno en Docker/')). Cámbiala con --redis, --qdrant, --ollama, --todo o --ninguno."
fi

perfiles=""
agregar() { perfiles="${perfiles:+$perfiles,}$1"; }
echo
echo "Servicios:"

if [ $redis = 1 ]; then
  agregar redis
  h="$(leer REDIS_HOST)"
  if [ -z "$h" ] || es_local "$h"; then poner REDIS_HOST redis; poner REDIS_PORT 6379; fi
  echo "  • Redis   → en Docker (redis:6379)"
else
  h="$(leer REDIS_HOST)"
  if es_docker "$h" redis; then echo "  ! Redis de Docker queda apagado (sus datos siguen en el volumen). Apunto a tu computador."; fi
  if [ -z "$h" ] || es_local "$h" || es_docker "$h" redis; then poner REDIS_HOST host.docker.internal; h=host.docker.internal; fi
  echo "  • Redis   → el tuyo ($h:$(leer REDIS_PORT))"
fi

if [ $qdrant = 1 ]; then
  agregar qdrant
  u="$(leer QDRANT_URL)"
  if [ -z "$u" ] || es_local "$u"; then poner QDRANT_URL http://qdrant:6333; fi
  echo "  • Qdrant  → en Docker (http://qdrant:6333)"
else
  u="$(leer QDRANT_URL)"; [ -n "$u" ] || u="http://localhost:6333"
  if es_docker "$u" qdrant; then echo "  ! Qdrant de Docker queda apagado (sus datos siguen en el volumen). Apunto a tu computador."; u="http://host.docker.internal:6333"; poner QDRANT_URL "$u"; fi
  if es_local "$u"; then u="$(local_a_host "$u")"; poner QDRANT_URL "$u"; fi
  echo "  • Qdrant  → el tuyo ($u)"
fi

if [ $ollama = 1 ]; then
  agregar ollama
  u="$(leer OLLAMA_BASE_URL)"
  if [ -z "$u" ] || es_local "$u"; then poner OLLAMA_BASE_URL http://ollama:11434; fi
  echo "  • Ollama  → en Docker (http://ollama:11434)"
else
  u="$(leer OLLAMA_BASE_URL)"; [ -n "$u" ] || u="http://localhost:11434"
  if es_docker "$u" ollama; then u="http://host.docker.internal:11434"; poner OLLAMA_BASE_URL "$u"; fi
  if es_local "$u"; then u="$(local_a_host "$u")"; poner OLLAMA_BASE_URL "$u"; fi
  echo "  • Ollama  → el tuyo o un proveedor de pago para embeddings ($u)"
fi

# Botón "Actualizar" de la interfaz: el servicio actualizador, solo en la instalación descargada (con el
# código fuente se actualiza con deploy.sh). La elección queda en .env (LEYGO_ACTUALIZADOR).
[ -n "$actualizador" ] && poner LEYGO_ACTUALIZADOR "$actualizador"
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) windows=1 ;; *) windows=0 ;; esac
if [ -f Dockerfile ]; then
  :
elif [ "$(leer LEYGO_ACTUALIZADOR)" = 0 ]; then
  echo "  • Actualizador → apagado (actualiza con ./instalar.sh; para el botón: ./instalar.sh --con-actualizador)"
elif [ $windows = 1 ]; then
  echo "  • Actualizador → no disponible en Windows fuera de WSL (actualiza con ./instalar.sh)"
elif [ -f deploy/actualizador.sh ]; then
  agregar actualizador
  poner LEYGO_DIR "$PWD"
  echo "  • Actualizador → botón \"Actualizar\" en la interfaz (--sin-actualizador para no usarlo)"
fi

poner COMPOSE_PROFILES "$perfiles"
# Navegador del agente: agrega su perfil, la ruta secreta y la URL (LEYGO_NAVEGADOR=0 en .env lo apaga).
[ -f deploy/navegador.sh ] && sh deploy/navegador.sh
# Ejecutor de las apps (Artifacts → Apps): servicio aparte que compila sin ver las claves del agente.
[ -f deploy/apps.sh ] && sh deploy/apps.sh

# Lo que guardó el asistente (data/env.gui) tiene prioridad sobre .env.
if grep -qE '^(REDIS_HOST|QDRANT_URL|OLLAMA_BASE_URL)=' data/env.gui 2>/dev/null; then
  echo "  ! El asistente ya guardó conexiones en data/env.gui y esas mandan. Si cambiaste de servicios, ajústalas en Ajustes → Asistente de configuración."
fi

if [ -n "$dominio" ]; then poner DOMAIN "$dominio"
elif [ -z "$(leer DOMAIN)" ]; then poner DOMAIN ":80"
fi
# Dentro del contenedor Caddy siempre escucha en 80/443; el puerto elegido es el de tu computador.
case "$(leer DOMAIN)" in :*) poner DOMAIN ":80"; local_=1 ;; *) local_=0 ;; esac

# Nombre del proyecto de Docker: el de la carpeta. Si ya hay otro leygo con ese nombre en otra
# carpeta, se le agrega un sufijo para que no compartan contenedores ni volúmenes.
if [ -z "$(leer COMPOSE_PROJECT_NAME)" ]; then
  base="$(basename "$PWD" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9_-')"; [ -n "$base" ] || base=leygo
  nombre="$base"
  if docker compose ls -a --filter "name=^${base}$" --format json 2>/dev/null | grep -q '"Name"' \
     && ! docker compose ls -a --filter "name=^${base}$" --format json 2>/dev/null | grep -qF "$PWD/"; then
    nombre="${base}-$(printf '%s' "$PWD" | cksum | cut -c1-4)"
  fi
  poner COMPOSE_PROJECT_NAME "$nombre"
fi

# Puerto de la interfaz. En una instalación local el 443 se publica en un puerto al azar para
# que varios leygo convivan; con dominio propio se usan 80 y 443 (los necesita el certificado).
p="${puerto:-$(leer LEYGO_PUERTO)}"; [ -n "$p" ] || p=80
if [ $local_ = 1 ]; then
  poner LEYGO_HTTPS 443
  if [ "$p" = 80 ]; then url="http://localhost"; else url="http://localhost:$p"; fi
else
  poner LEYGO_HTTPS 443:443
  [ "$p" = 80 ] || echo "  ! Con dominio propio conviene el puerto 80: Caddy lo usa para sacar el certificado."
  url="https://$(leer DOMAIN)"
fi

# ¿El puerto está ocupado por otra cosa (otro leygo, otro servidor)?
if [ -z "$(docker compose ps -q caddy 2>/dev/null)" ] && (exec 3<>"/dev/tcp/127.0.0.1/$p") 2>/dev/null; then
  echo
  echo "✗ El puerto $p ya está en uso en este computador (¿otro leygo u otro servidor?)."
  echo "  Si es este mismo leygo en otra carpeta, actualízalo desde esa carpeta. Si no, elige otro: ./instalar.sh --puerto 8080"
  exit 1
fi
poner LEYGO_PUERTO "$p"
poner LEYGO_URL_LOCAL "$url"

echo "  • Dominio → $(leer DOMAIN)$([ $local_ = 1 ] && echo " (local)")"
echo "  • Puerto  → $p"
echo "  • Proyecto de Docker → $(leer COMPOSE_PROJECT_NAME)"

if [ -n "$version" ]; then poner LEYGO_VERSION "${version#v}"; fi
v="$(leer LEYGO_VERSION)"; echo "  • Versión → ${v:-la última}"
echo

if [ $build = 0 ]; then docker compose up -d --remove-orphans
elif [ -f Dockerfile ]; then docker compose up -d --build --remove-orphans
else
  echo "Descargando leygo…"
  if ! docker compose pull --quiet; then
    echo
    echo "✗ No se pudieron descargar las imágenes de leygo."
    echo "  Si el error dice \"unauthorized\" o \"denied\", la versión pedida (${v:-latest}) todavía no está"
    echo "  publicada o no es pública en ghcr.io. Revisa https://leygo.cl o prueba más tarde."
    echo "  Si dice \"toomanyrequests\", espera unos minutos y vuelve a correr ./instalar.sh."
    exit 1
  fi
  docker compose up -d --remove-orphans
fi
# El Caddyfile va montado como archivo: "up -d" no reinicia Caddy si solo cambió él, y como git
# lo reemplaza por un archivo nuevo, un "caddy reload" seguiría leyendo el viejo. Reiniciar lo vuelve a montar.
docker compose restart caddy >/dev/null || true

aqui="$(pwd)"
echo
echo "Listo. Abre $url"

# Instalación sin configurar: se espera a que leygo arranque y se muestra el código del asistente.
codigo=""
if ! grep -qsE "^(ADMIN_API_KEY|GUI_PASSWORD_HASH)=['\"]?[^'\"[:space:]]" .env data/env.gui; then
  printf "Esperando que leygo arranque"
  for _ in $(seq 1 45); do
    # "|| true": mientras el código no aparece, grep no encuentra nada y con pipefail cortaría el script.
    codigo="$(docker compose logs agent 2>/dev/null | grep -o 'Código de configuración: *[A-Za-z0-9-]*' | tail -n1 | sed 's/.*: *//' || true)"
    [ -n "$codigo" ] && break
    printf "."; sleep 2
  done
  echo
fi
if [ -n "$codigo" ]; then
  echo "Código de configuración: $codigo"
else
  echo "La primera vez te pide un código de un solo uso. Lo ves con:"
  echo "  cd \"$aqui\" && docker compose logs agent | grep -A4 'configuración'"
fi
echo
echo "Los comandos de docker compose se corren dentro de $aqui"
echo "Para actualizar: cd \"$aqui\" && ./instalar.sh"
