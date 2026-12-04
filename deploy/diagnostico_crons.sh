#!/usr/bin/env bash
# =============================================================================
# diagnostico_crons.sh — dice por qué un cron no publicó. SOLO LEE.
#
#   bash deploy/diagnostico_crons.sh              # los 8 (A..H)
#   bash deploy/diagnostico_crons.sh E F G H      # sólo esos
#
# No toca el crontab, ni los contenedores, ni los logs. Se corre en el server
# con el mismo usuario dueño del crontab que hace los `docker exec`.
# =============================================================================
set -uo pipefail

DIR_HOST="${NOTIBOT_DIR:-/home/mlorenzo/docker/app2-notibot-V2}"
LOGS="${NOTIBOT_LOGS:-$DIR_HOST/logs}"
HOY="$(date +%F)"
AYER="$(date -d yesterday +%F 2>/dev/null || echo "")"

LETRAS=("$@")
if [ ${#LETRAS[@]} -eq 0 ]; then
    LETRAS=(A B C D E F G H)
fi

echo "=========================================================================="
echo " Diagnóstico de crons — $(date '+%F %T %Z')"
echo "=========================================================================="
echo "usuario : $(id -un)  (uid $(id -u))   host: $(hostname)"
echo "DIR_HOST: $DIR_HOST   $([ -d "$DIR_HOST" ] && echo OK || echo 'NO EXISTE')"
echo "LOGS    : $LOGS   $([ -d "$LOGS" ] && echo OK || echo 'NO EXISTE')"
echo

# ─── 1. ¿Corre el demonio de cron? ────────────────────────────────────────────
echo "== Servicio cron =="
if systemctl is-active --quiet cron 2>/dev/null; then
    echo "  cron: activo (systemd)"
elif systemctl is-active --quiet crond 2>/dev/null; then
    echo "  crond: activo (systemd)"
elif pgrep -x cron >/dev/null 2>&1 || pgrep -x crond >/dev/null 2>&1; then
    echo "  cron: corriendo (proceso)"
else
    echo "  ✗ cron NO está corriendo: ninguna línea se va a ejecutar"
fi
echo

# ─── 2. Crontab tal cual está ─────────────────────────────────────────────────
echo "== Crontab de $(id -un) =="
CRON_LINES="$(crontab -l 2>/dev/null || true)"
if [ -z "$CRON_LINES" ]; then
    echo "  (vacío o sin crontab para este usuario)"
    echo "  Si los crons están en root y entraste como otro usuario: sudo crontab -l"
else
    printf '%s\n' "$CRON_LINES" | nl -ba | sed 's/^/  /'
fi
echo

# ─── 3. Contenedores del notibot ──────────────────────────────────────────────
echo "== Contenedores del notibot =="
docker ps -a --format '{{.Names}}\t{{.Status}}' 2>/dev/null \
    | grep -i notibot | sed 's/^/  /' \
    || echo "  (no pude listar contenedores: ¿permiso de docker?)"
echo

# ─── 4. Estado por cron ───────────────────────────────────────────────────────
echo "== Estado por cron =="
SIN_LINEA=()
CONT_CAIDO=()
SIN_HOY=()
OK=()
IMPORT_MALO=()

for L in "${LETRAS[@]}"; do
    lc="$(printf '%s' "$L" | tr 'A-Z' 'a-z')"
    cont="notibot-cron-$lc"
    log="$LOGS/cron_${lc}.log"

    estado="$(docker inspect -f '{{.State.Status}}' "$cont" 2>/dev/null)"
    [ -z "$estado" ] && estado="NO EXISTE"

    if [ -f "$log" ]; then
        hoy="$(grep -c "^$HOY" "$log" 2>/dev/null)"
        ayer="-"
        if [ -n "$AYER" ]; then
            ayer="$(grep -c "^$AYER" "$log" 2>/dev/null)"
        fi
        mtime="$(date -r "$log" '+%F %H:%M' 2>/dev/null || echo '?')"
    else
        hoy="0"; ayer="-"; mtime="(sin archivo)"
    fi

    echo
    echo "── Cron $L ─────────────────────────────────────────────────────────"
    echo "  contenedor: $cont ($estado)"
    echo "  log       : $log"
    echo "  líneas de hoy ($HOY): $hoy   | ayer: $ayer   | última escritura: $mtime"

    linea="$(printf '%s\n' "$CRON_LINES" | grep "cron_worker_${lc}\.py" | head -1 || true)"
    if [ -z "$linea" ]; then
        echo "  ✗ NO hay línea de cron_worker_${lc}.py en el crontab de $(id -un)"
        echo "    → eso solo ya explica que el log no tenga líneas de hoy"
        SIN_LINEA+=("$L")
    else
        echo "  línea: $linea"
        case "$linea" in
            *"/app/logs/"*)
                echo "  ✗ OJO: redirige DENTRO del contenedor (>> /app/logs/...)."
                echo "    Tiene que apuntar al path del host: $log"
                ;;
        esac
        case "$linea" in
            *"$LOGS/cron_${lc}.log"*) : ;;
            *)
                echo "  ✗ OJO: no escribe en $LOGS/cron_${lc}.log"
                ;;
        esac
        case "$linea" in
            *2\>\&1*) : ;;
            *)
                echo "  ✗ OJO: no tiene 2>&1 → si docker exec falla, el error no queda en ningún log"
                ;;
        esac
    fi

    if [ "$estado" != "running" ]; then
        CONT_CAIDO+=("$L")
        echo "  ✗ el contenedor no está corriendo: docker exec falla al instante"
    else
        if docker exec "$cont" sh -c "test -f /app/cron_worker_${lc}.py && test -d /app/logs" 2>/dev/null; then
            echo "  ✓ /app/cron_worker_${lc}.py y /app/logs existen en el contenedor"
        else
            echo "  ✗ falta /app/cron_worker_${lc}.py o /app/logs dentro del contenedor"
        fi
        # La versión de Python delata una imagen vieja: los crons E–H salen
        # de otro compose y se quedaron en 3.9 sin scrapling mientras A–D
        # corrían 3.12.
        pyv="$(docker exec "$cont" python -V 2>&1 | tail -1)"
        echo "  ${pyv:-python: no pude leer la versión}"
        # Importar el worker no ejecuta main() (está bajo __main__), pero carga
        # cron_base → scraping.enrich → scraping.dom → scrapling. Si el
        # contenedor no tiene las dependencias, el worker muere acá y el log
        # queda con un traceback en vez de con líneas de la corrida.
        if err_imp="$(docker exec -w /app "$cont" python -c "import cron_worker_${lc}" 2>&1)"; then
            echo "  ✓ import cron_worker_${lc}: OK"
        else
            IMPORT_MALO+=("$L")
            echo "  ✗ import cron_worker_${lc} falla: el worker muere antes de arrancar"
            printf '%s\n' "$err_imp" | tail -6 | sed 's/^/    | /'
        fi
    fi

    if [ -f "$log" ]; then
        echo "  últimas 3 líneas:"
        tail -n 3 "$log" | sed 's/^/    | /'
    fi

    if [ -n "$linea" ] && [ "$estado" = "running" ] && [ "${hoy:-0}" != "0" ]; then
        OK+=("$L")
    elif [ -n "$linea" ] && [ "$estado" = "running" ]; then
        SIN_HOY+=("$L")
    fi
done

# ─── 5. Veredicto ─────────────────────────────────────────────────────────────
echo
echo "=========================================================================="
echo " Veredicto"
echo "=========================================================================="
echo "  con línea y corrida hoy : ${OK[*]:-ninguno}"
echo "  sin línea en crontab    : ${SIN_LINEA[*]:-ninguno}"
echo "  contenedor no corriendo : ${CONT_CAIDO[*]:-ninguno}"
echo "  import roto (falta una dependencia en ese contenedor) : ${IMPORT_MALO[*]:-ninguno}"
echo "  línea y contenedor OK, pero log sin líneas de hoy : ${SIN_HOY[*]:-ninguno}"
echo
echo "  Arreglo de las líneas (idempotente, pide --apply para escribir):"
echo "    bash deploy/instalar_crons.sh"
echo
echo "  Si todo figura OK y aun así no corrió, mirá el demonio:"
echo "    journalctl -u cron --since today | grep -Ei 'notibot|cron_worker|error' | tail -30"
echo "    # o, en sistemas viejos:  grep CRON /var/log/syslog | tail -30"
echo
