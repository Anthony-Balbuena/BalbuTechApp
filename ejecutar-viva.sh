#!/usr/bin/env bash
# Compila y ejecuta la app contra la base real BALBU_TECH, sin depurador.
#
# Uso:  bash ejecutar-viva.sh
#
# Carga solo las lineas CLAVE=valor del archivo de entorno del proyecto, con
# las mismas reglas de comillas y escapes de bash que usaba Run (Code Runner);
# ignora comentarios y cualquier otra linea (no ejecuta comandos sueltos).
# Luego fuerza host local, base BALBU_TECH y login de desarrollo apagado.
set -euo pipefail
cd "$(dirname "$0")"

ARCHIVO_ENTORNO="${ARCHIVO_ENTORNO:-.env}"
if [[ ! -f "$ARCHIVO_ENTORNO" ]]; then
    echo "ERROR: no existe $ARCHIVO_ENTORNO" >&2
    exit 1
fi

set -a
# shellcheck disable=SC1090
source <(tr -d '\r' < "$ARCHIVO_ENTORNO" | grep -E '^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*=')
set +a

export DB_HOST=127.0.0.1
export DB_NAME=BALBU_TECH
export BALBU_ALLOW_DEV_LOGIN=0

bash build.sh
exec ./output/app
