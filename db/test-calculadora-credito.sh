#!/usr/bin/env bash
# Pruebas de la calculadora de credito (cuotas, calendario y tasa por plazo e
# inicial). No toca la base: compila pruebas/test_calculadora_credito.cpp junto
# con calculadora_credito.cpp y lo corre.
#
# Uso: bash db/test-calculadora-credito.sh
# Salida: 0 todo verde, 1 algun fallo o error de compilacion.
set -u

cd "$(dirname "$0")/.." || exit 1
mkdir -p output

BIN="output/test_calculadora_credito"
if ! g++ -std=c++17 -Wall -Wextra -Werror \
        pruebas/test_calculadora_credito.cpp calculadora_credito.cpp \
        -o "$BIN"; then
    echo "FALLO: no compila la calculadora de credito" >&2
    exit 1
fi

"$BIN"
