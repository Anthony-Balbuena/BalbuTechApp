#!/usr/bin/env python3
"""Inyecta la guarda de permisos en los procedimientos de un esquema.

(03/11/2026) Cada SP sensible arranca con CALL SP_EXIGIR_PERMISO('<nombre>').
Con PERMISO_POR_RUTINA.EXIGIR = 0 la guarda solo registra; el bloqueo real se
prende por datos, sin reescribir rutinas.

Por que reescribe: MariaDB no permite envolver un procedimiento existente, asi
que se lee SHOW CREATE, se inserta la linea despues del primer BEGIN del cuerpo
y se recrea. Antes de tocar nada se guarda un dump de los originales.

Uso (dentro del contenedor app):
    python3 db/injectar-guardas.py BALBU_TECH_TEST [--aplicar]
    python3 db/injectar-guardas.py BALBU_TECH_TEST --solo-rutinas SP_A,SP_B [--aplicar]
    python3 db/injectar-guardas.py BALBU_TECH_TEST --solo-rutinas SP_A,SP_B --rutinas-futuras SP_C

Sin --solo-rutinas conserva el alcance global existente. `--rutinas-futuras` solo se permite
junto con `--solo-rutinas` en informe; esas rutinas pueden faltar antes de sus migraciones.
"""
import os
import re
import stat
import subprocess
import sys
import tempfile

DB = sys.argv[1] if len(sys.argv) > 1 else ""
ARGUMENTOS = sys.argv[2:]
APLICAR = "--aplicar" in ARGUMENTOS
RUTINAS_SOLO = None
RUTINAS_FUTURAS = None


def parsear_lista_rutinas(opcion):
    if ARGUMENTOS.count(opcion) != 1:
        print(f"ERROR: {opcion} solo se permite una vez")
        sys.exit(1)
    indice = ARGUMENTOS.index(opcion)
    if indice + 1 >= len(ARGUMENTOS) or ARGUMENTOS[indice + 1].startswith("--"):
        print(f"ERROR: {opcion} requiere una lista separada por comas")
        sys.exit(1)
    valores = ARGUMENTOS[indice + 1].split(",")
    if (not valores or any(not re.fullmatch(r"[A-Za-z0-9_]+", nombre) for nombre in valores)
            or len(set(valores)) != len(valores)):
        print(f"ERROR: {opcion} requiere nombres válidos, únicos y separados por comas")
        sys.exit(1)
    return valores


if not DB:
    print("Falta el esquema. Uso: python3 db/injectar-guardas.py BALBU_TECH_TEST [--solo-rutinas SP_A,SP_B] [--aplicar]")
    sys.exit(1)
if "--solo-rutinas" in ARGUMENTOS:
    RUTINAS_SOLO = parsear_lista_rutinas("--solo-rutinas")
if "--rutinas-futuras" in ARGUMENTOS:
    if APLICAR:
        print("ERROR: --rutinas-futuras solo se permite en informe, nunca con --aplicar")
        sys.exit(1)
    if RUTINAS_SOLO is None:
        print("ERROR: --rutinas-futuras requiere --solo-rutinas")
        sys.exit(1)
    RUTINAS_FUTURAS = parsear_lista_rutinas("--rutinas-futuras")
    fuera_del_scope = sorted(set(RUTINAS_FUTURAS) - set(RUTINAS_SOLO))
    if fuera_del_scope:
        print("ERROR: cada rutina futura debe pertenecer a --solo-rutinas: " + ", ".join(fuera_del_scope))
        sys.exit(1)

HOST = os.environ.get("DB_HOST", "db")
PORT = os.environ.get("DB_PORT", "3306")
USER = os.environ.get("DB_ADMIN_USER", "balbu_admin")
PASS = os.environ.get("DB_ADMIN_PASSWORD")
CLIENT_FILE = os.environ.get("DB_ADMIN_CLIENT_FILE")
if not CLIENT_FILE and not PASS:
    print("Falta DB_ADMIN_PASSWORD o DB_ADMIN_CLIENT_FILE")
    sys.exit(1)
if CLIENT_FILE:
    try:
        client_stat = os.stat(CLIENT_FILE, follow_symlinks=False)
    except OSError:
        print("ERROR: DB_ADMIN_CLIENT_FILE debe ser archivo regular privado (modo 0600)")
        sys.exit(1)
    if (not stat.S_ISREG(client_stat.st_mode) or client_stat.st_uid != os.geteuid()
            or stat.S_IMODE(client_stat.st_mode) != 0o600):
        print("ERROR: DB_ADMIN_CLIENT_FILE debe ser archivo regular del usuario actual (modo 0600)")
        sys.exit(1)


def escribir_opciones_temporales(password):
    if any(character in password for character in "\r\n\0"):
        raise ValueError("la contraseña no puede contener CR, LF ni NUL")
    escaped = password.replace("\\", "\\\\").replace('"', '\\"')
    fd, path = tempfile.mkstemp(prefix="balbutech-mariadb-", suffix=".cnf")
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as options:
            options.write('[client]\npassword="' + escaped + '"\n')
    except Exception:
        try:
            os.unlink(path)
        except FileNotFoundError:
            pass
        raise
    return path

# Rutinas que no llevan guarda: son las del propio control de acceso.
EXCLUIR = {
    "SP_EXIGIR_PERMISO",
    "SP_LOGIN_PARAMETROS",
    "SP_LOGIN_AUTENTICAR",
    "SP_CERRAR_SESION_SERVIDOR",
    "SP_REGISTRAR_ACCESO",
    "SP_ESTADO_BLOQUEO_LOGIN",
    # (15/11/2026) Helper interno del movimiento de stock: no decide QUIEN puede
    # mover stock, solo COMO se mueve. Las puertas con permiso que lo llaman son
    # 20_SP_REGISTRAR_AJUSTE_INVENTARIO (INVENTARIO_AJUSTAR) y
    # SP_REGISTRAR_AVANCE_REPARACION (GARANTIAS_AVANZAR). Con guarda propia
    # quedaria SIN_MAPEO en LOG_PERMISO_SP en cada movimiento.
    "SP_MOVER_STOCK",
}

GUARDA = "    CALL SP_EXIGIR_PERMISO('{nombre}');\n"


def maria(args, stdin=None):
    options_path = CLIENT_FILE
    owns_options_file = False
    if not options_path:
        try:
            options_path = escribir_opciones_temporales(PASS)
            owns_options_file = True
        except (OSError, ValueError) as error:
            print("ERROR preparando credenciales MariaDB: " + str(error))
            sys.exit(1)
    env = os.environ.copy()
    for variable in ("MYSQL_PWD", "DB_ADMIN_PASSWORD", "DB_ADMIN_CLIENT_FILE"):
        env.pop(variable, None)
    try:
        return subprocess.run(
            ["mariadb", "--defaults-extra-file=" + options_path,
             "-h", HOST, "-P", PORT, "-u", USER] + args,
            input=stdin, capture_output=True, text=True, encoding="utf-8", errors="replace",
            env=env,
        )
    finally:
        if owns_options_file:
            os.unlink(options_path)


def rutinas():
    out = maria(["-N", "-B", "-e",
                 "SELECT ROUTINE_NAME FROM information_schema.ROUTINES "
                 f"WHERE ROUTINE_SCHEMA = '{DB}' AND ROUTINE_TYPE = 'PROCEDURE' "
                 "ORDER BY ROUTINE_NAME"])
    if out.returncode != 0:
        print("ERROR consultando rutinas:\n" + out.stderr)
        sys.exit(1)
    disponibles = [l.strip() for l in out.stdout.splitlines() if l.strip()]
    if RUTINAS_SOLO is None:
        return disponibles
    prohibidas = sorted(set(RUTINAS_SOLO) & EXCLUIR)
    if prohibidas:
        print("ERROR: --solo-rutinas incluye rutinas excluidas: " + ", ".join(prohibidas))
        sys.exit(1)
    faltantes = sorted(set(RUTINAS_SOLO) - set(disponibles))
    no_declaradas_futuras = sorted(set(faltantes) - set(RUTINAS_FUTURAS or ()))
    if no_declaradas_futuras:
        print("ERROR: rutinas solicitadas no existen en el esquema " + DB + ": " + ", ".join(no_declaradas_futuras))
        sys.exit(1)
    if faltantes:
        print("AVISO: rutinas futuras ausentes en dry-run: " + ", ".join(faltantes))
    seleccionadas = set(RUTINAS_SOLO)
    return [nombre for nombre in disponibles if nombre in seleccionadas]


def crear(nombre):
    # Sin --raw: el modo batch escapa tabs y saltos de linea dentro de los
    # valores, asi los \t reales separan columnas y el cuerpo llega entero.
    out = maria(["-N", "-B", "-e",
                 f"SHOW CREATE PROCEDURE `{DB}`.`{nombre}`"])
    if out.returncode != 0:
        raise RuntimeError(out.stderr.strip())
    partes = out.stdout.rstrip("\n").split("\t")
    if len(partes) < 3:
        raise RuntimeError("formato inesperado de SHOW CREATE")
    cuerpo = (partes[2]
              .replace("\\\\", "\x00")
              .replace("\\n", "\n")
              .replace("\\t", "\t")
              .replace("\x00", "\\"))
    # (03/11/2026) En la base viva muchas rutinas quedaron con
    # DEFINER=root@localhost y balbu_admin no puede recrearlas con ese
    # definidor (haria falta SUPER). Se normaliza para que queden a nombre del
    # usuario de mantenimiento, que ya tiene ALL PRIVILEGES sobre el esquema.
    cuerpo = re.sub(r"DEFINER=`[^`]*`@`[^`]*`\s+", "", cuerpo, count=1)
    return cuerpo


def inyectar(create_sql, nombre):
    lineas = create_sql.split("\n")
    inicio = None
    for i, linea in enumerate(lineas):
        # Algunos SPs usan bloque etiquetado ("proc_label: BEGIN"): hay que
        # aceptar el prefijo o se quedan sin guarda.
        limpia = linea.strip()
        if limpia == "BEGIN" or limpia.endswith(": BEGIN"):
            inicio = i
            break
    if inicio is None:
        raise RuntimeError("no se encontro el BEGIN del cuerpo")

    # Los DECLARE tienen que ir antes de cualquier sentencia: la guarda se
    # inserta despues del ultimo DECLARE del bloque, no pegada al BEGIN.
    # (04/11/2026) DECLARE ... HANDLER FOR ... va seguido de un bloque
    # BEGIN...END (o de una sentencia simple). Si solo se mira la palabra
    # DECLARE, la guarda cae ENTRE el HANDLER y su BEGIN y parte el manejador:
    # el error original se pierde y el procedimiento deja de fallar como debe.
    # Hay que saltarse el bloque entero del handler antes de insertar.
    destino = inicio
    i = inicio + 1
    while i < len(lineas):
        limpia = lineas[i].strip()
        if limpia == "" or limpia.startswith("--"):
            i += 1
            continue
        if not limpia.startswith("DECLARE"):
            break
        destino = i
        if " HANDLER " in limpia.upper():
            j = i + 1
            while j < len(lineas) and lineas[j].strip() == "":
                j += 1
            if j < len(lineas) and lineas[j].strip() == "BEGIN":
                nivel = 1
                j += 1
                while j < len(lineas) and nivel > 0:
                    s = lineas[j].strip()
                    if s == "BEGIN" or s.endswith(": BEGIN") or s.startswith("BEGIN "):
                        nivel += 1
                    if s == "END;" or s == "END" or s.startswith("END;"):
                        nivel -= 1
                    j += 1
                destino = j - 1
                i = j
                continue
            else:
                # (05/11/2026) Handler de UNA sola sentencia, que puede ocupar
                # varias lineas:
                #     DECLARE EXIT HANDLER FOR 1020
                #         SIGNAL SQLSTATE '45000'
                #         SET MESSAGE_TEXT = '...';
                # Antes se insertaba la guarda despues de la primera linea y el
                # SIGNAL quedaba partido al medio (fallaba el CREATE con
                # "SET MESSAGE_TEXT ... at line N"). Hay que consumir la
                # sentencia entera hasta su punto y coma.
                while j < len(lineas) and not lineas[j].strip().endswith(";"):
                    j += 1
                if j >= len(lineas):
                    raise RuntimeError("handler sin ';' de cierre")
                destino = j
                i = j + 1
                continue
        i += 1

    lineas.insert(destino + 1, GUARDA.format(nombre=nombre).rstrip("\n"))
    return "\n".join(lineas)


def aplicar_bloque(sql):
    with tempfile.NamedTemporaryFile("w", suffix=".sql", delete=False,
                                     encoding="utf-8", newline="\n") as f:
        f.write("DELIMITER //\n")
        f.write(sql)
        f.write("\n//\nDELIMITER ;\n")
        ruta = f.name
    try:
        with open(ruta, "r", encoding="utf-8") as fh:
            return maria(["--database=" + DB], stdin=fh.read())
    finally:
        os.unlink(ruta)


nombres = rutinas()
if RUTINAS_SOLO is None:
    print(f"{DB}: {len(nombres)} procedimientos encontrados")
else:
    print(f"{DB}: {len(nombres)} procedimientos seleccionados por --solo-rutinas")

originales = []
parcheados = []
ya_tenian = []
fallidos = []

for n in nombres:
    if n in EXCLUIR:
        continue
    try:
        original = crear(n)
    except Exception as e:
        fallidos.append((n, f"SHOW CREATE: {e}"))
        continue
    originales.append((n, original))

    if "SP_EXIGIR_PERMISO(" in original:
        ya_tenian.append(n)
        continue

    try:
        nuevo = inyectar(original, n)
    except Exception as e:
        fallidos.append((n, str(e)))
        continue
    parcheados.append((n, original, nuevo))

print(f"  a parchear: {len(parcheados)}   ya tenian guarda: {len(ya_tenian)}   fallidos: {len(fallidos)}")

if not APLICAR:
    for n, _ in [(x[0], x[1]) for x in parcheados[:5]]:
        print(f"  (dry-run) {n}")
    if fallidos:
        print("  no se pudieron leer:")
        for n, e in fallidos:
            print(f"    {n}: {e.splitlines()[0] if e else 'sin detalle'}")
    print("Dry-run: usar --aplicar para escribir.")
    sys.exit(0)

# Dump de seguridad antes de tocar nada.
with open(f"/tmp/originales_{DB}.sql", "w", encoding="utf-8", newline="\n") as f:
    for n, sql in originales:
        f.write(f"DROP PROCEDURE IF EXISTS `{n}`;\nDELIMITER //\n{sql}\n//\nDELIMITER ;\n")
print(f"  originales guardados en /tmp/originales_{DB}.sql")

aplicados = 0
for n, original, nuevo in parcheados:
    r = aplicar_bloque(f"DROP PROCEDURE IF EXISTS `{n}`;\n{nuevo}")
    if r.returncode != 0:
        # Restaura el original en el acto para no dejar la rutina rota.
        aplicar_bloque(f"DROP PROCEDURE IF EXISTS `{n}`;\n{original}")
        fallidos.append((n, r.stderr.strip().splitlines()[-1] if r.stderr.strip() else "error"))
        continue
    aplicados += 1

print(f"  parcheados: {aplicados}")
if fallidos:
    print("  FALLIDOS (se restauro el original):")
    for n, e in fallidos:
        print(f"    {n}: {e}")
    sys.exit(1)
print("OK: guardas inyectadas.")
