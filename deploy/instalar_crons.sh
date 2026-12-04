#!/usr/bin/env bash
# =============================================================================
# instalar_crons.sh — deja el crontab del host con las 8 corridas + el resumen.
#
#   bash deploy/instalar_crons.sh            # muestra qué haría (no toca nada)
#   bash deploy/instalar_crons.sh --apply    # escribe el crontab (con backup)
#
# Por qué existe: las líneas se fueron agregando de a una y quedaron distintas
# entre sí. Las de E/F/G/H, que son las últimas, no tienen el redirect al path
# del host y por eso el log queda sin líneas cuando fallan. Acá se reemplazan
# todas de una, con el mismo formato:
#
#   docker exec <cont> sh -c 'cd /app && python cron_worker_x.py' >> <host>/logs/... 2>&1
#
# El `>>` va AFUERA del sh -c: el redirect es del shell del host (el que cron
# ya abrió con su cwd) y así también captura el error de `docker exec`.
# =============================================================================
set -uo pipefail

DIR_HOST="${NOTIBOT_DIR:-/home/mlorenzo/docker/app2-notibot-V2}"
LOGS="${NOTIBOT_LOGS:-$DIR_HOST/logs}"
APLICAR=0
[ "${1:-}" = "--apply" ] && APLICAR=1
[ "${1:-}" = "--dry-run" ] && APLICAR=0

INICIO="# === notibot: crons del host (deploy/instalar_crons.sh) ==="
FIN="# === fin notibot ==="

# letra:hora — los horarios que ya están en producción. Las corridas van en
# cola de a una, así que un cron por hora evita que se pisen.
PLAN="E:7 A:8 B:9 H:10 C:11 D:12 F:13 G:14"

generar_lineas() {
    for par in $PLAN; do
        L="${par%%:*}"
        H="${par##*:}"
        lc="$(printf '%s' "$L" | tr 'A-Z' 'a-z')"
        printf "0 %s * * * docker exec notibot-cron-%s sh -c 'cd /app && python cron_worker_%s.py' >> %s/cron_%s.log 2>&1\n" \
            "$H" "$lc" "$lc" "$LOGS" "$lc"
    done
    printf "0 22 * * * docker exec notibot-cron-a python /app/resumen_del_dia.py >> %s/resumen.log 2>&1\n" "$LOGS"
}

echo "usuario : $(id -un)"
echo "DIR_HOST: $DIR_HOST"
echo "LOGS    : $LOGS"
echo

# ─── Aviso si falta algún contenedor (no frena: queda visible en el log) ──────
FALTAN=""
for par in $PLAN; do
    lc="$(printf '%s' "${par%%:*}" | tr 'A-Z' 'a-z')"
    if ! docker inspect -f '{{.State.Status}}' "notibot-cron-$lc" >/dev/null 2>&1; then
        FALTAN="$FALTAN notibot-cron-$lc"
    fi
done
if [ -n "$FALTAN" ]; then
    echo "⚠️  No existen estos contenedores:$FALTAN"
    echo "    La línea igual se instala; el error va a quedar en el log."
    echo
fi

# ─── Armar el crontab nuevo ───────────────────────────────────────────────────
ACTUAL="$(crontab -l 2>/dev/null || true)"

# Saca el bloque anterior y cualquier línea suelta del notibot, deje el formato
# que deje. Todo lo demás del crontab queda igual, en el mismo orden.
BASE="$(printf '%s\n' "$ACTUAL" | awk -v ini="$INICIO" -v fin="$FIN" '
    $0 == ini { saltar = 1; next }
    $0 == fin { saltar = 0; next }
    saltar    { next }
    { print }
' | grep -v -e 'cron_worker_[a-h]\.py' -e 'resumen_del_dia\.py' || true)"

# Colapsa líneas en blanco repetidas al final de lo que quedó.
BASE="$(printf '%s\n' "$BASE" | awk 'NF { for (i = 0; i < vacias; i++) print ""; vacias = 0; print; next } { vacias++ }')"

if [ -n "$(printf '%s' "$BASE" | tr -d '[:space:]')" ]; then
    NUEVO="$BASE

$INICIO
$(generar_lineas)
$FIN"
else
    NUEVO="$INICIO
$(generar_lineas)
$FIN"
fi

echo "== Crontab que quedaría =="
printf '%s\n' "$NUEVO" | nl -ba | sed 's/^/  /'
echo

if [ "$APLICAR" -ne 1 ]; then
    echo "No cambié nada. Para escribirlo:"
    echo "  bash deploy/instalar_crons.sh --apply"
    exit 0
fi

# ─── Escribir ─────────────────────────────────────────────────────────────────
mkdir -p "$LOGS" 2>/dev/null || {
    echo "✗ No pude crear $LOGS (¿permiso?). Corto acá."
    exit 1
}

BACKUP="$HOME/crontab.bak-$(date +%Y%m%d-%H%M%S)"
printf '%s\n' "$ACTUAL" > "$BACKUP"
echo "Backup del crontab en: $BACKUP"

printf '%s\n' "$NUEVO" | crontab -
if [ $? -ne 0 ]; then
    echo "✗ crontab - rechazó el contenido. El crontab quedó como estaba."
    echo "  Backup: $BACKUP"
    exit 1
fi

echo "✓ Crontab instalado. Líneas del notibot:"
crontab -l | grep -n -e "$INICIO" -e 'cron_worker_' -e 'resumen_del_dia' | sed 's/^/  /'
echo
echo "Prueba inmediata de un worker (publica una nota de verdad):"
echo "  docker exec notibot-cron-e sh -c 'cd /app && python cron_worker_e.py'"
echo "  tail -30 $LOGS/cron_e.log"
