#!/bin/bash
# Batería de pruebas de ci-provision.sh en un servidor de la asignatura.
# Ejecuta el script de verdad contra libvirt y comprueba el resultado, también
# por dentro de las máquinas (por SSH, con una clave de usar y tirar).
#
# Uso, desde cualquier directorio:
#   bash tools/pruebas-servidor.sh a        Fase A: validaciones. NO crea nada.
#   bash tools/pruebas-servidor.sh b        Fase B: máquinas sueltas (pruebas1, pruebasgluster, pruebasub)
#   bash tools/pruebas-servidor.sh c        Fase C: clúster GlusterFS (gluster-base, server1..4)
#   bash tools/pruebas-servidor.sh d        Fase D: --examen-glusterfs (gluster-base, server1..4)
#   bash tools/pruebas-servidor.sh todas
#
# Variables opcionales:
#   LIMPIAR=1        En la fase C, pasa --limpiar al script si ya existen
#                    server1..4 o gluster-base (el propio script enumera qué borra).
#                    En la fase D, deja que --examen-glusterfs elimine lo que ya
#                    exista (sin ella, la batería se detiene antes de crear nada).
#                    Si no se llega a sustituir, la fase se detiene y no lo toca.
#   CONSERVAR=1      No eliminar las máquinas de prueba ni el clúster al terminar,
#                    tampoco si se interrumpe: da la orden para eliminarlos (como
#                    la clave de pruebas se borra, solo se podrá entrar en ellas
#                    por consola). Sin ella, cada fase elimina lo que ha
#                    creado, también si se interrumpe con Ctrl+C o se corta la
#                    conexión. No puede hacerlo si la batería muere de golpe
#                    (kill -9) o el servidor se apaga: DESARROLLO.md dice qué
#                    eliminar entonces.
#   SIN_MYSQL=1      En la fase C, omitir la prueba de MySQL en Podman (unos 3 min).
#   PREFIJO=xxx      En las fases C y D, crear el clúster como xxx-server1..4 (con
#                    --prefijo), para no chocar con tus máquinas server1..4.
#   IP_INICIAL=N     En las fases C y D (y en los dos --dry-run del clúster de la
#                    fase A), pasa --ip-inicial N: los nodos usan de la .N a la
#                    .N+3. Hace falta con PREFIJO si tus server1..4 ya tienen las
#                    .10 a .13.
#
# Para entrar en las máquinas de prueba la batería usa una clave de usar y
# tirar: la genera al empezar (sin frase de paso, en un directorio propio de
# tu home), se la pone a las máquinas con CI_PROVISION_PUBKEY y la borra al
# terminar. Tus claves no intervienen y no hace falta ningún agente SSH. Si se
# filtrara, solo abriría las máquinas de prueba, que también se eliminan.

set -uo pipefail
export LC_ALL=C
# Por SSH sin terminal (ssh servidor 'bash tools/...') virsh no lee la
# configuración de la sesión y se conectaría a qemu:///session
export LIBVIRT_DEFAULT_URI="${LIBVIRT_DEFAULT_URI:-qemu:///system}"
NOBLE="noble-server-cloudimg-amd64.img"

AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$AQUI/../ci-provision.sh"
SILO="$HOME/imagenesMV"
USUARIO="$(id -un)"
FASE="${1:-a}"

OK=0
KO=0
LOG="$SILO/pruebas-servidor-$(date +%Y%m%d-%H%M%S).log"

########################################
# Utilidades
########################################
# Colores solo si la salida es un terminal: así se puede filtrar con
#   ... | grep -E '^(═|  [✔✘·])'
if [[ -t 1 ]]; then V=$'\033[32m'; R=$'\033[31m'; N=$'\033[0m'; else V=""; R=""; N=""; fi

titulo() { echo; echo "═══ $* ═══"; }
ok()     { OK=$(( OK + 1 )); printf '  %s✔%s %s\n' "$V" "$N" "$*"; }
ko()     { KO=$(( KO + 1 )); printf '  %s✘%s %s\n' "$R" "$N" "$*"; }
info()   { printf '  · %s\n' "$*"; }

# comprueba DESCRIPCION COMANDO...   (éxito = ok)
# ¿Da la tabla ARP del servidor, para la IP, la MAC de la máquina?
arp_da_mac() {   # DOMINIO IP
    local mac
    mac="$(virsh domiflist "$1" | awk 'NR > 2 && $NF ~ /:/ { print tolower($NF); exit }')"
    [[ -n "$mac" ]] && ip neigh show "$2" | grep -qi "lladdr $mac"
}

comprueba() {
    local desc="$1"; shift
    if "$@" >>"$LOG" 2>&1; then ok "$desc"; else ko "$desc"; fi
}

# Ejecuta el script sin teclado, para que ninguna orden pueda quedarse
# esperando, y con --si: las confirmaciones de --limpiar, --eliminar y
# --examen-glusterfs las da la batería (sin terminal y sin --si, el script se
# negaría con el error 23)
ejecutar_script() {
    bash "$SCRIPT" --si "$@" </dev/null
}

# espera_codigo CODIGO DESCRIPCION ARGS...   ejecuta el script y compara el código
espera_codigo() {
    local esperado="$1" desc="$2"; shift 2
    local salida rc
    salida="$(ejecutar_script "$@" 2>&1)"; rc=$?
    printf '\n$ ci-provision.sh %s\n%s\n' "$*" "$salida" >> "$LOG"
    if [[ "$rc" == "$esperado" ]]; then
        ok "[$rc] $desc"
    else
        ko "$desc → esperaba $esperado, obtuve $rc"
        echo "$salida" | head -5 | sed 's/^/       | /'
    fi
}

# ssh a una máquina de prueba con un known_hosts desechable (la IP puede
# haberla tenido otra máquina, y no queremos tocar el known_hosts real)
# -n: la orden remota no recibe el teclado. Si algo pidiera confirmación,
# fallaría en vez de quedarse esperando sin que se vea la pregunta.
en_vm() {
    local ip="$1"; shift
    ssh -n -i "$CLAVE_DIR/clave" -o IdentitiesOnly=yes -o IdentityAgent=none \
        -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o LogLevel=ERROR -o ConnectTimeout=10 "administrador@$ip" "$@"
}

# en_vm_es IP DESCRIPCION VALOR_ESPERADO COMANDO
en_vm_es() {
    local ip="$1" desc="$2" esperado="$3"; shift 3
    local obtenido
    # Se recorta el espacio final: 'ip route', por ejemplo, termina sus líneas con uno
    obtenido="$(en_vm "$ip" "$@" 2>>"$LOG" | tr -d '\r' | head -1 | sed 's/[[:space:]]*$//')"
    if [[ "$obtenido" == "$esperado" ]]; then
        ok "$desc"
    else
        ko "$desc → esperaba '$esperado', obtuve '$obtenido'"
    fi
}

# Errores y avisos de la ejecución de cloud-init que configuró la máquina.
# Tras el reinicio en frío del script, 'cloud-init status' dice "disabled" (ya no
# está su CD-ROM), pero el resultado de aquella ejecución queda en result.json.
CI_SIN_ERRORES='sudo python3 -c "import json; r = json.load(open(\"/var/lib/cloud/data/result.json\"))[\"v1\"]; print(len(r.get(\"errors\") or []) + len(r.get(\"recoverable_errors\") or {}))"'

# La máquina no se actualiza sola (fichero de apt y temporizadores),
# unattended-upgrade no ha llegado a ejecutarse y está el drop-in que quita el
# límite de reinicios de glusterd; con 'gluster', además, la unidad cargada de
# glusterd lo tiene en cuenta. Recién creada la máquina, el temporizador de
# unattended-upgrade aún no habría saltado: lo que prueba el cambio son los
# temporizadores desactivados.
sin_actualizaciones() {   # IP PREFIJO_DESCRIPCION [gluster]
    local ip="$1" p="$2"
    en_vm_es "$ip" "${p}apt: Unattended-Upgrade a 0" 'APT::Periodic::Unattended-Upgrade "0";' \
        "apt-config dump | grep '^APT::Periodic::Unattended-Upgrade '"
    en_vm_es "$ip" "${p}temporizadores de apt desactivados y parados" "disabled/inactive disabled/inactive" \
        "for t in apt-daily.timer apt-daily-upgrade.timer; do echo \"\$(systemctl is-enabled \$t)/\$(systemctl is-active \$t)\"; done | tr '\n' ' ' | sed 's/ \$//'"
    # Sin sudo no se puede leer el registro: se dice, en vez de contar 0
    en_vm_es "$ip" "${p}unattended-upgrade no se ha ejecutado" "0" \
        "if sudo -n true 2>/dev/null; then sudo -n cat /var/log/unattended-upgrades/unattended-upgrades.log 2>/dev/null | grep -c 'Starting unattended upgrades script'; else echo sin-sudo; fi"
    en_vm_es "$ip" "${p}drop-in de glusterd sin límite de reinicios" "[Unit] StartLimitIntervalSec=0" \
        "cat /etc/systemd/system/glusterd.service.d/ci-provision-sin-limite.conf | tr '\n' ' ' | sed 's/ \$//'"
    if [[ "${3:-}" == gluster ]]; then
        en_vm_es "$ip" "${p}glusterd sin límite de reinicios" "0" "systemctl show glusterd -p StartLimitIntervalUSec --value"
    fi
}

# Comprueba que la contraseña de root es s1st3mas (sin mostrar nada de shadow)
ROOT_ES_S1ST3MAS="perl -e '\$h=(getpwnam(q(root)))[1]; print crypt(q(s1st3mas),\$h) eq \$h ? qq(si) : qq(no)'"

# on_reboot de la definición con la que se ejecuta la máquina: tiene que ser
# 'restart' (si fuera 'destroy', el primer reboot desde dentro la apagaría)
reinicia_bien() {   # DOMINIO
    # Sin tubería hacia 'grep -q': con pipefail, su SIGPIPE haría fallar la prueba
    local xml
    xml="$(virsh dumpxml "$1" 2>/dev/null)"
    grep -q '<on_reboot>restart</on_reboot>' <<< "$xml"
}

# Todos los discos qcow2 de la definición llevan discard='unmap' y
# detect_zeroes='unmap', y hay tantos como se esperan
discos_sin_ceros() {   # DOMINIO NUMERO_DE_DISCOS
    local xml drivers
    xml="$(virsh dumpxml "$1" 2>/dev/null)"
    drivers="$(grep "<driver name='qemu' type='qcow2'" <<< "$xml" || true)"
    [[ "$(grep -c . <<< "$drivers")" == "$2" ]] \
        && [[ "$(grep -c "discard='unmap'" <<< "$drivers")" == "$2" ]] \
        && [[ "$(grep -c "detect_zeroes='unmap'" <<< "$drivers")" == "$2" ]]
}

# 'sudo systemctl reboot' dentro de la máquina; éxito si vuelve a estar en
# marcha y a responder en su IP (y no se queda apagada)
reinicia_desde_dentro() {   # IP DOMINIO
    local ip="$1" d="$2" i
    en_vm "$ip" "sudo systemctl reboot" >/dev/null 2>&1
    sleep 10
    for i in $(seq 60); do
        if [[ "$(virsh domstate "$d" 2>/dev/null)" == "shut off" ]]; then
            return 1
        fi
        if virsh domifaddr "$d" --source agent 2>/dev/null | grep -q " $ip/"; then
            return 0
        fi
        sleep 3
    done
    return 1
}

# Extrae "IP           : X" del resumen del script
ip_del_resumen() {
    sed -n 's/^IP           : \([0-9.]*\).*/\1/p' <<< "$1" | head -1
}

########################################
# Eliminar lo que crea la batería
########################################
# Cada fase anota aquí lo que va a crear, antes de crearlo. Al salir, termine
# como termine, limpieza_pendiente elimina lo que quede con --eliminar, que
# decide qué se puede borrar. Lo que ya existía y sigue siendo lo mismo no se toca.
PENDIENTE=()          # nombres cortos (pruebas1, server1, gluster-base...)
PENDIENTE_PREFIJO=""  # el de --prefijo, si la fase lo usa
PENDIENTE_ANTES=()    # para cada nombre, su huella antes de crear nada

pd_pendiente() { echo "${PENDIENTE_PREFIJO:-$USUARIO}-$1"; }
disco_pendiente() { echo "$SILO/${PENDIENTE_PREFIJO:+$PENDIENTE_PREFIJO-}$1.qcow2"; }

# Lo que distingue a una máquina de otra posterior con el mismo nombre: su UUID.
# Sin máquina (una imagen base, discos sueltos), los ficheros: el inodo solo no
# basta, porque el sistema lo puede volver a usar. Devuelve 1 si libvirt no
# responde: entonces no se sabe qué hay
huella() {   # NOMBRE
    local dominio maquinas uuid
    dominio="$(pd_pendiente "$1")"
    maquinas="$(virsh list --all --name 2>/dev/null)" || return 1
    if grep -qxF -- "$dominio" <<< "$maquinas"; then
        uuid="$(virsh domuuid "$dominio" 2>/dev/null)" || return 1
        uuid="${uuid//[[:space:]]/}"
        [[ -n "$uuid" ]] || return 1
        echo "uuid $uuid"
    else
        huella_discos "$1"
    fi
}

huella_discos() {   # NOMBRE
    local f
    f="$(disco_pendiente "$1")"
    for f in "$f" "${f%.qcow2}"-vd?.qcow2; do
        if [[ -e "$f" ]]; then
            echo "disco ${f##*/} $(ls -i "$f" | awk '{print $1}') $(date -r "$f" +%s)"
        fi
    done
}

anotar_pendiente() {   # PREFIJO NOMBRE...
    local m h
    PENDIENTE_PREFIJO="$1"; shift
    PENDIENTE_ANTES=()
    for m in "$@"; do
        if ! h="$(huella "$m")"; then
            ko "libvirt no responde: no se puede anotar lo que ya hay, así que no se crea nada"
            exit 1
        fi
        PENDIENTE_ANTES+=( "$h" )
    done
    PENDIENTE=( "$@" )
}

# Clasifica los nombres anotados: en QUEDAN, los que tienen máquina o discos que
# ha creado la batería; en SIGUEN, los que son lo mismo que había antes; en
# MEZCLADOS, los que tienen una máquina nueva y un disco de antes (la de una base
# a medio hacer y la imagen base anterior: --eliminar borraría las dos), y en
# DUDOSOS, los que no se pueden comprobar porque libvirt no responde
QUEDAN=()
MEZCLADOS=()
SIGUEN=()
DUDOSOS=()
clasificar_pendiente() {
    local i m h antes
    QUEDAN=(); MEZCLADOS=(); SIGUEN=(); DUDOSOS=()
    for i in ${PENDIENTE[@]+"${!PENDIENTE[@]}"}; do
        m="${PENDIENTE[i]}"; antes="${PENDIENTE_ANTES[i]}"
        if ! h="$(huella "$m")"; then
            DUDOSOS+=( "$m" )
        elif [[ -n "$h" && "$h" == "$antes" ]]; then
            SIGUEN+=( "$m" )
        elif [[ "$h" == "uuid "* && "$antes" == "disco "* ]] && grep -qxF -- "$antes" <<< "$(huella_discos "$m")"; then
            MEZCLADOS+=( "$m" )
        elif [[ -n "$h" ]]; then
            QUEDAN+=( "$m" )
        fi
    done
}

# Si lo que ya había no se ha sustituido (con LIMPIAR=1, porque la creación ha
# fallado antes), la fase no puede seguir: probaría con tus máquinas y al final
# las eliminaría
sigue_lo_de_antes() {
    local -a siguen
    clasificar_pendiente
    siguen=( ${SIGUEN[@]+"${SIGUEN[@]}"} ${MEZCLADOS[@]+"${MEZCLADOS[@]}"} ${DUDOSOS[@]+"${DUDOSOS[@]}"} )
    if (( ${#siguen[@]} == 0 )); then return 1; fi
    ko "la fase se detiene: no se ha sustituido lo que ya había (${siguen[*]})"
}

orden_script() { echo "      $SCRIPT ${PENDIENTE_PREFIJO:+--prefijo $PENDIENTE_PREFIJO }$*"; }

limpieza_pendiente() {
    local nueva m d
    if (( ${#PENDIENTE[@]} == 0 )); then return 0; fi
    clasificar_pendiente
    if (( ${#QUEDAN[@]} > 0 )); then
        echo
        if [[ -n "${CONSERVAR:-}" ]]; then
            info "CONSERVAR=1: se conserva lo que había creado la batería. Para eliminarlo:"
            orden_script --eliminar "${QUEDAN[@]}"
        else
            info "se elimina lo que había creado la batería (${QUEDAN[*]}); espera a que termine…"
            ejecutar_script ${PENDIENTE_PREFIJO:+--prefijo "$PENDIENTE_PREFIJO"} --eliminar "${QUEDAN[@]}" >>"$LOG" 2>&1
            clasificar_pendiente
            if (( ${#QUEDAN[@]} > 0 )); then
                ko "OJO: ha quedado sin eliminar: ${QUEDAN[*]} (el motivo, en $LOG). Para eliminarlo:"
                orden_script --eliminar "${QUEDAN[@]}"
            fi
        fi
    fi
    for m in ${MEZCLADOS[@]+"${MEZCLADOS[@]}"}; do
        d="$(pd_pendiente "$m")"
        ko "OJO: ha quedado la máquina $d. No uses --eliminar: borraría también $(disco_pendiente "$m"), que ya tenías. Elimina solo la máquina con:"
        echo "      virsh destroy $d; virsh undefine $d --snapshots-metadata --managed-save --checkpoints-metadata"
    done
    if (( ${#DUDOSOS[@]} > 0 )); then
        ko "OJO: libvirt no responde y no se sabe si esto lo ha creado la batería: ${DUDOSOS[*]}. No se elimina; mira qué queda con:"
        orden_script --listar
    fi
    # Una imagen base terminada a la que no dio tiempo a ponerle su nombre:
    # --eliminar no admite nombres con punto
    nueva="$(disco_pendiente gluster-base.nueva)"
    if [[ " ${PENDIENTE[*]} " == *" gluster-base "* && -e "$nueva" ]]; then
        ko "OJO: ha quedado la imagen base provisional. Si no la usa ninguna máquina, elimínala con:"
        echo "      rm $nueva"
    fi
    PENDIENTE=()
}

# Los directorios de los --dry-run y el que se aparta en B2: al salir se borran
# los que no existían al empezar
temporales() { compgen -G "$SILO/cloudinit-*.dry-run"; compgen -G "$SILO/cloudinit-*.apartado"; }
TEMPORALES_ANTES="$(temporales)"
borrar_temporales() {
    local d
    while IFS= read -r d; do
        if [[ -n "$d" ]] && ! grep -qxF -- "$d" <<< "$TEMPORALES_ANTES"; then rm -rf "$d"; fi
    done < <(temporales)
}

# Pasarela de la red del usuario y una IP libre para las pruebas
descubrir_red() {
    # --limpiar en un --dry-run solo enumera: así no estorban los restos de
    # una ejecución anterior (error 21)
    local salida
    salida="$(ejecutar_script --dry-run --limpiar pruebas1 2>&1)" || {
        echo "No puedo ni hacer un --dry-run. Salida:"; echo "$salida"; exit 1; }
    RED="$(sed -n 's/^    Red     : \([^ ]*\).*/\1/p' <<< "$salida" | head -1)"
    GW="$(sed -n 's/.*pasarela \([0-9.]*\),.*/\1/p' <<< "$salida" | head -1)"

    # Una IP dentro del rango DHCP de la red real (la primera del primer rango)
    IP_DHCP="$(virsh net-dumpxml "$RED" 2>/dev/null | sed -n "s/.*<range start='\([0-9.]*\)'.*/\1/p" | head -1)"
    [[ -n "$IP_DHCP" ]] || IP_DHCP="${GW%.*}.200"

    # Pedimos una IP que no puede ser de ninguna red (203.0.113.0/24 está
    # reservada para documentación): falla con 41 y enumera los bloques libres
    salida="$(ejecutar_script --dry-run pruebas1 203.0.113.9 2>&1)"
    local bloque ini fin
    bloque="$(sed -n '/IPs libres/{n;p;}' <<< "$salida" | head -1)"
    ini="$(awk '{print $1}' <<< "$bloque")"
    fin="$(awk '{print $3}' <<< "$bloque")"
    if [[ -z "$ini" || "$ini" == "(ninguna)" ]]; then
        IP_LIBRE=""
    else
        # Unas cuantas por encima del inicio, sin salirnos del bloque
        local o_ini="${ini##*.}" o_fin="${fin##*.}" o
        o=$(( o_ini + 48 ))
        (( o > o_fin )) && o="$o_ini"
        IP_LIBRE="${ini%.*}.${o}"
    fi
}

########################################
# Fase A: validaciones (no crea nada)
########################################
fase_a() {
    local salida
    titulo "Fase A: validaciones (no se crea nada)"
    descubrir_red
    info "Red detectada: $RED (pasarela $GW). IP libre para pruebas: ${IP_LIBRE:-ninguna}"

    espera_codigo 0  "ayuda"                                   -h
    espera_codigo 10 "sin parámetros"
    espera_codigo 10 "sintaxis antigua (4 posicionales)"       u-s1 s1.qcow2 s1 red
    espera_codigo 12 "opción antigua --enable-root"            --enable-root pruebas1
    espera_codigo 12 "opción antigua --user-pass"              --user-pass x pruebas1
    espera_codigo 12 "opción antigua --virt-viewer"            --virt-viewer pruebas1
    espera_codigo 12 "opción con = en vez de espacio"          --dry-run --ram=2048 pruebas1
    espera_codigo 11 "--ssh-pass seguido de otra opción"       --dry-run --ssh-pass --extra-disks pruebas1
    espera_codigo 10 "--glusterfs con --extra-disks"           --dry-run --glusterfs --extra-disks pruebasgluster
    espera_codigo 20 "nombre con el usuario delante"           --dry-run "${USUARIO}-pruebas1"
    espera_codigo 10 "--menu con MAQUINA"                      --menu pruebas1
    espera_codigo 12 "opción desconocida"                      --noexiste pruebas1
    espera_codigo 11 "opción sin valor"                        pruebas1 --ram
    espera_codigo 20 "nombre de máquina inválido"              "a b"
    espera_codigo 13 "RAM no numérica"                         --dry-run --ram abc pruebas1
    espera_codigo 15 "tamaño de disco inválido"                --dry-run --tam 40 pruebas1
    espera_codigo 16 "nombre de disco con ruta"                --dry-run --disco ../x.qcow2 pruebas1
    espera_codigo 16 "--base con ruta"                         --dry-run --base ../x.qcow2 pruebas1
    espera_codigo 39 "--base inexistente"                      --dry-run --limpiar --base no-existe-xyz.qcow2 pruebas1
    espera_codigo 14 "contraseña con tilde"                    --dry-run --ssh-pass "contraseñá" pruebas1
    espera_codigo 40 "--red inexistente"                       --dry-run --red red-que-no-existe-xyz pruebas1
    espera_codigo 41 "IP que es la pasarela"                   --dry-run pruebas1 "$GW"
    espera_codigo 41 "IP de otra subred"                       --dry-run pruebas1 10.9.9.9
    espera_codigo 41 "IP mal formada"                          --dry-run pruebas1 192.168.1.999
    espera_codigo 42 "IP dentro del rango DHCP"                --dry-run pruebas1 "$IP_DHCP"
    espera_codigo 10 "--gluster-cluster con MAQUINA"           --dry-run --gluster-cluster pruebas1
    espera_codigo 10 "--examen-glusterfs con MAQUINA"          --dry-run --examen-glusterfs pruebas1
    espera_codigo 10 "--examen-glusterfs con --base"           --dry-run --examen-glusterfs --base gluster-base.qcow2
    espera_codigo 10 "--examen-glusterfs con --eliminar"       --examen-glusterfs --eliminar pruebas1
    espera_codigo 10 "--imagen desconocida"                    --dry-run --imagen fedora pruebas1
    espera_codigo 10 "--imagen ubuntu-base en una máquina suelta" --dry-run --imagen ubuntu-base pruebas1
    espera_codigo 10 "--imagen desconocida con --base"         --dry-run --imagen fedora --base debian12.qcow2 pruebas1
    espera_codigo 10 "--discos-nodo sin --gluster-cluster"     --dry-run --discos-nodo 7 pruebas1
    espera_codigo 13 "--discos-nodo fuera de rango"            --dry-run --gluster-cluster --discos-nodo 8
    espera_codigo 10 "máquina llamada como una imagen cloud"   --dry-run --limpiar debian12
    if [[ -n "$IP_LIBRE" ]]; then
        espera_codigo 0 "--dry-run con IP libre y discos extra" --dry-run --limpiar --extra-disks pruebas1 "$IP_LIBRE"
    fi
    espera_codigo 0  "--dry-run --limpiar --gluster-cluster (solo enumera)" --dry-run --limpiar --gluster-cluster
    salida="$(ejecutar_script --dry-run --limpiar --no-virt-viewer pruebas1 2>&1)"
    grep -q -- '--graphics none' <<< "$salida" && ok "--dry-run --no-virt-viewer: el comando lleva --graphics none" || ko "--no-virt-viewer no cambia --graphics"
    salida="$(ejecutar_script --dry-run --prefijo demo pruebas1 2>&1)"
    grep -q -- '--name demo-pruebas1' <<< "$salida" && grep -q 'demo-pruebas1.qcow2' <<< "$salida" && ok "--dry-run --prefijo demo: dominio y disco con prefijo" || ko "--prefijo no se aplica a dominio y disco"
    grep -q -- '--os-variant ubuntu24.04' <<< "$salida" && grep -q "copia COW de $NOBLE" <<< "$salida" && ok "--dry-run: por defecto, Ubuntu 24.04 ($NOBLE)" || ko "la imagen por defecto no es Noble"
    salida="$(ejecutar_script --dry-run --prefijo demo --imagen debian12 pruebas1 2>&1)"
    grep -q -- '--os-variant debian12' <<< "$salida" && grep -q "copia COW de debian12.qcow2" <<< "$salida" && ok "--dry-run --imagen debian12: Debian 12" || ko "--imagen debian12 no cambia la imagen"
    # Si las .10 a .13 ya las tienen otras máquinas del usuario, con IP_INICIAL
    local -a io=()
    if [[ -n "${IP_INICIAL:-}" ]]; then io=( --ip-inicial "$IP_INICIAL" ); fi
    salida="$(ejecutar_script --dry-run --prefijo demo --gluster-cluster ${io[@]+"${io[@]}"} 2>&1)"
    grep -q "copia COW de $NOBLE, 40G" <<< "$salida" && ok "--dry-run --gluster-cluster: base COW de $NOBLE" || ko "la base del clúster no sale de la imagen de Ubuntu"
    salida="$(ejecutar_script --dry-run --prefijo demo --gluster-cluster --imagen ubuntu-base ${io[@]+"${io[@]}"} 2>&1)"
    grep -q "copia completa de /home/ssoo-shared/ubuntu-base.qcow2, 64G" <<< "$salida" && ok "--dry-run --gluster-cluster --imagen ubuntu-base: copia completa (64G)" || ko "--imagen ubuntu-base no copia ubuntu-base"

    comprueba "el --dry-run no ha creado ningún disco" bash -c "[ ! -e '$SILO/pruebas1.qcow2' ] && [ ! -e '$SILO/pruebas1-vdb.qcow2' ]"
    comprueba "el --dry-run no ha creado ningún dominio" bash -c "! virsh dominfo '${USUARIO}-pruebas1' >/dev/null 2>&1"
    comprueba "el --dry-run escribe en un directorio .dry-run con permisos 700" \
        bash -c "[ \"\$(stat -c %a '$SILO/cloudinit-${USUARIO}-pruebas1.dry-run')\" = 700 ]"
    borrar_temporales

    echo
    echo "  Revisa a mano estos dos mensajes (deben citar la pasarela y las IPs libres de TU red):"
    ejecutar_script --dry-run pruebas1 "$IP_DHCP" 2>&1 | sed 's/^/    | /'
    echo
    ejecutar_script --dry-run --limpiar --gluster-cluster 2>&1 | sed -n '1,/^$/p' | sed 's/^/    | /'
}

########################################
# Fase B: máquinas sueltas
########################################
fase_b() {
    titulo "Fase B: máquinas sueltas"
    descubrir_red
    local salida ip inicio

    # Restos de una ejecución anterior con los nombres de las pruebas
    salida="$(ejecutar_script --eliminar pruebas1 pruebasgluster pruebasub 2>&1)"
    echo "$salida" >> "$LOG"
    PENDIENTE_PREFIJO=""
    PENDIENTE=( pruebas1 pruebasgluster pruebasub )
    PENDIENTE_ANTES=( "" "" "" )
    clasificar_pendiente
    if (( ${#QUEDAN[@]} + ${#DUDOSOS[@]} > 0 )); then
        PENDIENTE=()     # no lo ha creado esta ejecución
        echo "  No se ha podido eliminar todo lo que hay con los nombres de las pruebas:"
        echo "$salida" | sed 's/^/    | /'
        exit 1
    fi

    # ---------- B1: DHCP ----------
    titulo "B1: pruebas1 con DHCP (Ubuntu 24.04, la imagen por defecto)"
    inicio=$SECONDS
    salida="$(ejecutar_script pruebas1 2>&1)"; rc=$?
    echo "$salida" >> "$LOG"
    info "tiempo total: $(( SECONDS - inicio ))s"
    [[ $rc == 0 ]] && ok "termina con código 0" || { ko "código $rc"; echo "$salida" | tail -15 | sed 's/^/    | /'; }
    ip="$(ip_del_resumen "$salida")"
    info "IP: ${ip:-no encontrada en el resumen}"
    grep -q "operativa tras" <<< "$salida" && ok "espera activa: 'operativa tras'" || ko "no aparece 'operativa tras'"
    grep -q "no se ha podido consultar el estado de cloud-init" <<< "$salida" \
        && ko "el agente NO ha permitido consultar cloud-init (revisar qemu-agent-command)" \
        || ok "el estado de cloud-init se ha consultado a través del agente"
    grep -q "Medio de cloud-init expulsado" <<< "$salida" && ok "medio de cloud-init expulsado" || ko "no se expulsó el medio"
    grep -q "pruebas1 reiniciada" <<< "$salida" && ok "reiniciada en frío al terminar" || ko "no se reinició en frío"
    comprueba "on_reboot=restart en la definición en ejecución" reinicia_bien "${USUARIO}-pruebas1"

    comprueba "el dominio está en ejecución" bash -c "[ \"\$(virsh domstate ${USUARIO}-pruebas1)\" = running ]"
    comprueba "gráficos SPICE en la definición" bash -c "virsh dumpxml ${USUARIO}-pruebas1 | grep -q \"graphics type='spice'\""
    comprueba "sin ISO de cloud-init (activa)"   bash -c "! virsh domblklist ${USUARIO}-pruebas1 | grep -q cloudinit"
    comprueba "sin ISO de cloud-init (persistente)" bash -c "! virsh domblklist ${USUARIO}-pruebas1 --inactive | grep -q cloudinit"
    comprueba "disco COW de $NOBLE" bash -c "[ \"\$(qemu-img info -U --output=json '$SILO/pruebas1.qcow2' | jq -r '.\"backing-filename\"')\" = $NOBLE ]"
    comprueba "variante de SO ubuntu24.04" bash -c "virsh dumpxml ${USUARIO}-pruebas1 | grep -q 'ubuntu.com/ubuntu/24.04'"
    comprueba "el disco con discard y detect_zeroes en unmap" discos_sin_ceros "${USUARIO}-pruebas1" 1
    comprueba "directorio cloud-init 700" bash -c "[ \"\$(stat -c %a '$SILO/cloudinit-${USUARIO}-pruebas1')\" = 700 ]"
    comprueba "cip-user.yaml 600" bash -c "[ \"\$(stat -c %a '$SILO/cloudinit-${USUARIO}-pruebas1/cip-user.yaml')\" = 600 ]"

    if [[ -n "$ip" ]]; then
        en_vm_es "$ip" "hostname"                        "pruebas1"      hostname
        en_vm_es "$ip" "cloud-init terminó (boot-finished)" "si"         "test -f /var/lib/cloud/instance/boot-finished && echo si"
        en_vm_es "$ip" "cloud-init sin errores ni avisos" "0"            "$CI_SIN_ERRORES"
        en_vm_es "$ip" "Ubuntu 24.04"                    "24.04"         ". /etc/os-release; echo \$VERSION_ID"
        en_vm_es "$ip" "interfaz enp1s0"                 "enp1s0"        "ip -br link | awk '\$1 != \"lo\" {print \$1}'"
        en_vm_es "$ip" "qemu-guest-agent activo"         "active"        systemctl is-active qemu-guest-agent
        en_vm_es "$ip" "zona horaria Europe/Madrid"      "Europe/Madrid" timedatectl show -p Timezone --value
        en_vm_es "$ip" "sshd: SSH por contraseña desactivado" "passwordauthentication no" "sudo sshd -T | grep -i '^passwordauthentication'"
        en_vm_es "$ip" "administrador sin contraseña propia" "sin-contraseña" "sudo passwd -S administrador | awk '{print (\$2==\"P\")?\"con-contraseña\":\"sin-contraseña\"}'"
        en_vm_es "$ip" "root tiene contraseña de consola"    "P"              "sudo passwd -S root | awk '{print \$2}'"
        en_vm_es "$ip" "la contraseña de root es s1st3mas"   "si"             "sudo $ROOT_ES_S1ST3MAS"
        en_vm_es "$ip" "sudo sin contraseña"             "root"          sudo id -un
        sin_actualizaciones "$ip" ""
    fi

    # Instantánea en caliente: es el caso del apartado B.6 del manual
    comprueba "instantánea en caliente creada"  virsh snapshot-create-as "${USUARIO}-pruebas1" --atomic --name prueba-b6
    comprueba "instantánea revertida sin error" virsh snapshot-revert "${USUARIO}-pruebas1" prueba-b6
    virsh snapshot-delete "${USUARIO}-pruebas1" prueba-b6 >/dev/null 2>&1

    # ---------- B2: IP fija + discos extra, rehaciendo con --limpiar ----------
    if [[ -z "$IP_LIBRE" ]]; then
        info "No hay IPs libres en tu red: se omite B2"
    else
        titulo "B2: pruebas1 con IP fija $IP_LIBRE y --extra-disks (con --limpiar)"
        inicio=$SECONDS
        salida="$(ejecutar_script --limpiar --extra-disks pruebas1 "$IP_LIBRE" 2>&1)"; rc=$?
        echo "$salida" >> "$LOG"
        info "tiempo total: $(( SECONDS - inicio ))s"
        [[ $rc == 0 ]] && ok "termina con código 0" || { ko "código $rc"; echo "$salida" | tail -15 | sed 's/^/    | /'; }
        grep -q "^--limpiar: se van a eliminar" <<< "$salida" && ok "--limpiar ha eliminado la máquina anterior" || ko "--limpiar no actuó"
        comprueba "7 discos virtio conectados" bash -c "[ \"\$(virsh domblklist ${USUARIO}-pruebas1 | grep -c '^ vd')\" = 7 ]"
        comprueba "los 7 discos con discard y detect_zeroes en unmap" discos_sin_ceros "${USUARIO}-pruebas1" 7
        comprueba "network-config con 'routes:'" grep -q "routes:" "$SILO/cloudinit-${USUARIO}-pruebas1/cip-net.yaml"
        comprueba "el agente reporta la IP fija" bash -c "virsh domifaddr ${USUARIO}-pruebas1 --source agent | grep -q ' $IP_LIBRE/'"

        en_vm_es "$IP_LIBRE" "ruta por defecto hacia la pasarela" "default via $GW dev enp1s0 proto static" "ip route | head -1"
        en_vm_es "$IP_LIBRE" "ping a la pasarela"              "0"  "ping -c2 -W2 $GW >/dev/null 2>&1; echo \$?"
        en_vm_es "$IP_LIBRE" "7 discos virtio dentro de la máquina" "7" "lsblk -dn -o NAME | grep -c '^vd'"
        en_vm_es "$IP_LIBRE" "apt update (DNS y salida a Internet)" "0" "sudo apt-get update >/dev/null 2>&1; echo \$?"
        en_vm_es "$IP_LIBRE" "netplan renderizado con routes"   "1" "sudo grep -c 'to: \"\\?default' /etc/netplan/50-cloud-init.yaml"
        en_vm_es "$IP_LIBRE" "apt instala lvm2 (boletín 2, 2.2 a)" "0" "sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq lvm2 >/dev/null 2>&1; echo \$?"
        comprueba "on_reboot=restart en la definición en ejecución" reinicia_bien "${USUARIO}-pruebas1"
        comprueba "'sudo systemctl reboot' desde dentro: vuelve a arrancar (no se apaga)" reinicia_desde_dentro "$IP_LIBRE" "${USUARIO}-pruebas1"

        # Instantáneas internas como en los epígrafes 2.1 e) y o)-s) del boletín:
        # en caliente con los seis discos, en frío, detach-disk de vdb y reversión
        local d="${USUARIO}-pruebas1"
        comprueba "sin CD-ROM con medio (nada que impida instantáneas internas)" bash -c "! virsh domblklist $d | awk 'NR>2 && NF && \$2 != \"-\"' | grep -qv '\.qcow2\$'"
        comprueba "instantánea 'inicio' en caliente con 7 discos (--atomic)" virsh snapshot-create-as "$d" --name inicio --atomic
        comprueba "la instantánea 'inicio' guarda on_reboot=restart" bash -c "virsh snapshot-dumpxml $d inicio | grep -q '<on_reboot>restart</on_reboot>'"
        comprueba "apagado limpio" bash -c "virsh shutdown $d >/dev/null; for i in \$(seq 60); do [ \"\$(virsh domstate $d)\" = 'shut off' ] && exit 0; sleep 2; done; exit 1"
        comprueba "instantánea 'antesdeliarla' en frío (--atomic)" virsh snapshot-create-as "$d" --name antesdeliarla --atomic
        comprueba "detach-disk de \$PWD/pruebas1-vdb.qcow2, como en el boletín" bash -c "cd '$SILO' && virsh detach-disk $d \$PWD/pruebas1-vdb.qcow2 --persistent"
        comprueba "revertir 'antesdeliarla' recupera vdb (7 discos)" bash -c "virsh snapshot-revert $d antesdeliarla && [ \"\$(virsh domblklist $d | grep -c '^ vd')\" = 7 ]"
        comprueba "revertir 'inicio' deja la máquina en marcha" bash -c "virsh snapshot-revert $d inicio && [ \"\$(virsh domstate $d)\" = running ]"
        comprueba "tras revertir 'inicio', on_reboot sigue siendo restart" reinicia_bien "$d"
        comprueba "tras revertir 'inicio', un reboot desde dentro no la apaga" reinicia_desde_dentro "$IP_LIBRE" "$d"
        virsh snapshot-delete "$d" antesdeliarla >/dev/null 2>&1
        virsh snapshot-delete "$d" inicio >/dev/null 2>&1

        # Como una máquina hecha a mano: encendida en su IP fija y sin sus
        # ficheros cloud-init (se apartan un momento). --limpiar tiene que
        # reconocerla por la tabla ARP del servidor y no dar el error 42.
        ping -c1 -W1 "$IP_LIBRE" >/dev/null 2>&1
        comprueba "tras un ping, 'ip neigh' da para la IP fija la MAC de la máquina" arp_da_mac "$d" "$IP_LIBRE"
        if [[ ! -d "$SILO/cloudinit-$d" ]]; then
            ko "no está $SILO/cloudinit-$d: no se puede probar --limpiar sin los ficheros cloud-init"
        else
            mv "$SILO/cloudinit-$d" "$SILO/cloudinit-$d.apartado"
            salida="$(ejecutar_script --dry-run --limpiar --extra-disks pruebas1 "$IP_LIBRE" 2>&1)"; rc=$?
            echo "$salida" >> "$LOG"
            mv "$SILO/cloudinit-$d.apartado" "$SILO/cloudinit-$d"
            if [[ $rc == 0 ]]; then
                ok "--limpiar acepta la IP de la máquina que rehace, sin sus ficheros cloud-init"
            else
                ko "código $rc con la máquina sin ficheros cloud-init"; echo "$salida" | tail -8 | sed 's/^/    | /'
            fi
        fi
    fi

    # ---------- B3: --ssh-pass, --no-root y --no-virt-viewer ----------
    titulo "B3: pruebas1 con Debian 12 (--imagen debian12), --ssh-pass, --no-root y --no-virt-viewer (con --limpiar)"
    salida="$(ejecutar_script --limpiar --imagen debian12 --no-root --no-virt-viewer --ssh-pass Prueba123 pruebas1 2>&1)"; rc=$?
    echo "$salida" >> "$LOG"
    [[ $rc == 0 ]] && ok "termina con código 0" || ko "código $rc"
    comprueba "sin consola gráfica (--no-virt-viewer)" bash -c "! virsh dumpxml ${USUARIO}-pruebas1 | grep -q \"graphics type='spice'\""
    comprueba "disco COW de debian12.qcow2" bash -c "[ \"\$(qemu-img info -U --output=json '$SILO/pruebas1.qcow2' | jq -r '.\"backing-filename\"')\" = debian12.qcow2 ]"
    comprueba "variante de SO debian12" bash -c "virsh dumpxml ${USUARIO}-pruebas1 | grep -q 'debian.org/debian/12'"
    ip="$(ip_del_resumen "$salida")"
    if [[ -n "$ip" ]]; then
        en_vm_es "$ip" "Debian 12"                          "12"             ". /etc/os-release; echo \$VERSION_ID"
        en_vm_es "$ip" "cloud-init sin errores (sintaxis nueva de chpasswd en Debian)" "0" "$CI_SIN_ERRORES"
        en_vm_es "$ip" "sshd: SSH por contraseña activado" "passwordauthentication yes" "sudo sshd -T | grep -i '^passwordauthentication'"
        en_vm_es "$ip" "administrador con contraseña"      "con-contraseña" "sudo passwd -S administrador | awk '{print (\$2==\"P\")?\"con-contraseña\":\"sin-contraseña\"}'"
        en_vm_es "$ip" "root sin contraseña (--no-root)"   "sin-contraseña" "sudo passwd -S root | awk '{print (\$2==\"P\")?\"con-contraseña\":\"sin-contraseña\"}'"
        sin_actualizaciones "$ip" "Debian: "
        IP_B3="$ip"
    fi

    # ---------- B4: --glusterfs (imagen base: al final solo queda el disco) ----------
    titulo "B4: pruebasgluster con --glusterfs (desde la imagen de Ubuntu)"
    inicio=$SECONDS
    salida="$(ejecutar_script --glusterfs pruebasgluster 2>&1)"; rc=$?
    echo "$salida" >> "$LOG"
    info "tiempo total: $(( SECONDS - inicio ))s"
    [[ $rc == 0 ]] && ok "termina con código 0" || { ko "código $rc"; echo "$salida" | tail -8 | sed 's/^/    | /'; }
    grep -q "operativa tras" <<< "$salida" && ok "espera a que cloud-init termine" || ko "no esperó"
    grep -q "Imagen base GlusterFS lista" <<< "$salida" && ok "resumen de imagen base" || ko "sin resumen de base"
    comprueba "el dominio se ha eliminado" bash -c "! virsh dominfo ${USUARIO}-pruebasgluster >/dev/null 2>&1"
    comprueba "el disco base se conserva, COW de $NOBLE" bash -c "[ \"\$(qemu-img info -U --output=json '$SILO/pruebasgluster.qcow2' | jq -r '.\"backing-filename\"')\" = $NOBLE ]"
    info "el contenido de la base (glusterd, xfsprogs, machine-id) se comprueba en la fase C, dentro de los nodos"

    # ---------- B4b: --glusterfs --imagen ubuntu-base (como la construcción manual) ----------
    titulo "B4b: pruebasub con --glusterfs --imagen ubuntu-base"
    inicio=$SECONDS
    salida="$(ejecutar_script --glusterfs --imagen ubuntu-base pruebasub 2>&1)"; rc=$?
    echo "$salida" >> "$LOG"
    info "tiempo total: $(( SECONDS - inicio ))s"
    [[ $rc == 0 ]] && ok "termina con código 0" || { ko "código $rc"; echo "$salida" | tail -8 | sed 's/^/    | /'; }
    comprueba "el dominio se ha eliminado" bash -c "! virsh dominfo ${USUARIO}-pruebasub >/dev/null 2>&1"
    comprueba "pruebasub.qcow2 es una copia completa (sin respaldo)" bash -c "[ \"\$(qemu-img info -U --output=json '$SILO/pruebasub.qcow2' | jq -r '.\"backing-filename\" // \"ninguno\"')\" = ninguno ]"
    comprueba "con el tamaño de ubuntu-base (64 GiB)" bash -c "[ \"\$(qemu-img info -U --output=json '$SILO/pruebasub.qcow2' | jq -r '.\"virtual-size\"')\" = 68719476736 ]"
    comprueba "ubuntu-base.qcow2 original intacta" bash -c "[ \"\$(stat -c %Y /home/ssoo-shared/ubuntu-base.qcow2)\" -lt \"\$(stat -c %Y '$SILO/pruebasub.qcow2')\" ]"

    # ---------- B5: --listar y --eliminar ----------
    titulo "B5: --listar, --dry-run --eliminar-todo y --eliminar"
    salida="$(ejecutar_script --listar 2>&1)"; rc=$?
    echo "$salida" >> "$LOG"
    [[ $rc == 0 ]] && ok "--listar termina con código 0" || ko "--listar: código $rc"
    grep -q "${USUARIO}-pruebas1 .*en ejecución" <<< "$salida" && ok "--listar muestra pruebas1 en ejecución" || ko "--listar no muestra pruebas1"
    grep -q "pruebasgluster.qcow2 .*copia de $NOBLE" <<< "$salida" && ok "--listar muestra pruebasgluster.qcow2 como disco sin máquina" || ko "--listar no muestra pruebasgluster.qcow2"
    grep -q "$NOBLE .*imagen cloud de Ubuntu" <<< "$salida" && ok "--listar muestra la imagen de Ubuntu como imagen cloud" || ko "--listar no muestra $NOBLE"
    echo "$salida" | sed 's/^/    | /'
    salida="$(ejecutar_script --dry-run --eliminar-todo 2>&1)"; rc=$?
    echo "$salida" >> "$LOG"
    [[ $rc == 0 ]] && ok "--dry-run --eliminar-todo termina con código 0" || ko "--dry-run --eliminar-todo: código $rc"
    comprueba "y no ha eliminado pruebas1" virsh dominfo "${USUARIO}-pruebas1"
    if [[ -z "${CONSERVAR:-}" ]]; then
        # pruebas1, con su estado guardado en disco (virsh managedsave)
        comprueba "virsh managedsave de pruebas1" virsh managedsave "${USUARIO}-pruebas1"
        salida="$(ejecutar_script --eliminar pruebas1 pruebasgluster pruebasub 2>&1)"; rc=$?
        echo "$salida" >> "$LOG"
        [[ $rc == 0 ]] && ok "--eliminar pruebas1 pruebasgluster pruebasub termina con código 0" || ko "--eliminar: código $rc"
        comprueba "pruebas1 eliminada (con su estado guardado)" bash -c "! virsh dominfo ${USUARIO}-pruebas1 >/dev/null 2>&1"
        comprueba "sus discos, pruebasgluster.qcow2 y pruebasub.qcow2 eliminados" bash -c "! ls $SILO/pruebas1*.qcow2 $SILO/pruebasgluster.qcow2 $SILO/pruebasub.qcow2 >/dev/null 2>&1"
        comprueba "las imágenes cloud siguen ahí" bash -c "[ -f '$SILO/$NOBLE' ] && [ -f '$SILO/debian12.qcow2' ]"
        comprueba "sus ficheros cloud-init eliminados" bash -c "[ ! -d $SILO/cloudinit-${USUARIO}-pruebas1 ]"
    fi

    limpieza_pendiente
    if [[ -z "${CONSERVAR:-}" ]]; then
        info "fin de la fase B (CONSERVAR=1 para mantener las máquinas de prueba)"
    else
        echo
        info "Queda ${USUARIO}-pruebas1 tal como la dejó B3 (Debian, --ssh-pass Prueba123, --no-root, --no-virt-viewer). A mano:"
        info "  ssh -o PubkeyAuthentication=no administrador@${IP_B3:-IP}   debe pedir la contraseña Prueba123 y entrar"
        info "  virsh console ${USUARIO}-pruebas1                          root NO debe poder entrar (--no-root)"
        info "  root / s1st3mas por consola: créala sin --no-root, p. ej. $SCRIPT --limpiar pruebas1"
    fi
}

########################################
# Fase C: clúster GlusterFS
########################################
fase_c() {
    # Con PREFIJO=xxx, el clúster de prueba es xxx-server1..4 y xxx-gluster-base,
    # para no chocar con un clúster o un SERVER1 que tengas con los nombres normales
    local PD="${PREFIJO:-$USUARIO}" PF="${PREFIJO:+$PREFIJO-}"
    local -a PO=() IO=()
    if [[ -n "${PREFIJO:-}" ]]; then PO=( --prefijo "$PREFIJO" ); fi
    # Último número de la IP de server1: el del script, salvo IP_INICIAL
    local IPI="${IP_INICIAL:-10}"
    if [[ ! "$IPI" =~ ^[0-9]+$ ]]; then
        echo "IP_INICIAL debe ser un número (el último de la IP de server1): '$IPI'" >&2
        exit 1
    fi
    if [[ -n "${IP_INICIAL:-}" ]]; then IO=( --ip-inicial "$IPI" ); fi
    titulo "Fase C: clúster GlusterFS${PREFIJO:+ (prefijo $PREFIJO)}${IP_INICIAL:+ (IPs desde la .$IPI)}"
    descubrir_red

    local -a extra=()
    local salida rc inicio
    salida="$(ejecutar_script ${PO[@]+"${PO[@]}"} --dry-run --gluster-cluster ${IO[@]+"${IO[@]}"} 2>&1)"; rc=$?
    if [[ $rc == 21 ]]; then
        if [[ -z "${LIMPIAR:-}" ]]; then
            echo "  Ya existen elementos que el clúster tendría que crear:"
            echo "$salida" | sed -n '/Ya existen/,/^$/p' | sed 's/^/    | /'
            echo
            echo "  Si quieres que el script los elimine (solo esos), repite con:"
            echo "    LIMPIAR=1 bash $0 c      (o, para no tocarlos: PREFIJO=prueba bash $0 c)"
            exit 1
        fi
        extra=( --limpiar )
        info "se usará --limpiar; el script enumerará lo que elimina"
    elif [[ $rc != 0 ]]; then
        ko "el --dry-run del clúster falla con código $rc"
        echo "$salida" | head -10 | sed 's/^/    | /'
        if [[ $rc == 42 ]]; then
            echo "  Si esas IPs las tienen máquinas tuyas que quieres conservar, repite con otras:"
            echo "    IP_INICIAL=N ${PREFIJO:+PREFIJO=$PREFIJO }bash $0 c      (los nodos usarán de la .N a la .N+3)"
        fi
        exit 1
    fi

    # ---------- C1: el clúster por defecto (base Noble, 3 discos por nodo) ----------
    titulo "C1: --gluster-cluster (base desde la imagen de Ubuntu, 3 discos por nodo)"
    anotar_pendiente "${PREFIJO:-}" server1 server2 server3 server4 gluster-base
    inicio=$SECONDS
    salida="$(ejecutar_script ${PO[@]+"${PO[@]}"} ${extra[@]+"${extra[@]}"} --gluster-cluster ${IO[@]+"${IO[@]}"} 2>&1)"; rc=$?
    echo "$salida" >> "$LOG"
    info "tiempo total: $(( SECONDS - inicio ))s"
    [[ $rc == 0 ]] && ok "termina con código 0" || { ko "código $rc"; echo "$salida" | tail -20 | sed 's/^/    | /'; }
    echo "$salida" | grep -E "operativa tras|Base lista|Deshaciendo|AVISO|ERROR" | sed 's/^/    | /'
    if [[ $rc != 0 ]] && sigue_lo_de_antes; then limpieza_pendiente; return; fi

    comprueba "la base ya no existe como dominio" bash -c "! virsh dominfo ${PD}-gluster-base >/dev/null 2>&1"
    comprueba "gluster-base.qcow2 se conserva, COW de $NOBLE" bash -c "[ \"\$(qemu-img info -U --output=json '$SILO/${PF}gluster-base.qcow2' | jq -r '.\"backing-filename\"')\" = $NOBLE ]"
    comprueba "no queda el disco provisional gluster-base.nueva.qcow2" bash -c "[ ! -e '$SILO/${PF}gluster-base.nueva.qcow2' ]"

    local i j h ip esperado mids=() hks=()
    for i in 0 1 2 3; do
        h="server$(( i + 1 ))"
        ip="${GW%.*}.$(( IPI + i ))"
        titulo "Nodo $h ($ip)"
        comprueba "dominio en ejecución" bash -c "[ \"\$(virsh domstate ${PD}-$h)\" = running ]"
        comprueba "4 discos virtio conectados (vda + vdb..vdd)" bash -c "[ \"\$(virsh domblklist ${PD}-$h | grep -c '^ vd')\" = 4 ]"
        comprueba "COW de gluster-base.qcow2" bash -c "[ \"\$(qemu-img info -U --output=json '$SILO/${PF}$h.qcow2' | jq -r '.\"backing-filename\"')\" = ${PF}gluster-base.qcow2 ]"
        comprueba "variante de SO ubuntu24.04" bash -c "virsh dumpxml ${PD}-$h | grep -q 'ubuntu.com/ubuntu/24.04'"
        comprueba "sin ISO de cloud-init" bash -c "! virsh domblklist ${PD}-$h | grep -q cloudinit"
        comprueba "on_reboot=restart en la definición en ejecución" reinicia_bien "${PD}-$h"
        comprueba "el agente reporta la IP $ip" bash -c "virsh domifaddr ${PD}-$h --source agent | grep -q ' $ip/'"

        en_vm_es "$ip" "hostname"                    "$h"           hostname
        en_vm_es "$ip" "cloud-init terminó (boot-finished)" "si"     "test -f /var/lib/cloud/instance/boot-finished && echo si"
        en_vm_es "$ip" "cloud-init sin errores ni avisos" "0"        "$CI_SIN_ERRORES"
        en_vm_es "$ip" "3 montajes xfs en /gluster*" "3"            "mount -t xfs | grep -c ' /gluster[123] '"
        en_vm_es "$ip" "fstab con las líneas de crea-entorno.sh" "3" "grep -c '^/dev/vd[bcd] /gluster[123] xfs auto,async,nofail 0 0$' /etc/fstab"
        en_vm_es "$ip" "xfsprogs instalado"          "install ok installed" "dpkg-query -W -f='\${Status}' xfsprogs"
        en_vm_es "$ip" "4 discos dentro de la máquina" "4"          "lsblk -dn -o NAME | grep -c '^vd'"
        # Cada nombre resuelve a su IP; el propio, a 127.0.1.1 (como con crea-entorno.sh)
        esperado=""
        for j in 0 1 2 3; do
            if (( j == i )); then esperado+="127.0.1.1 "; else esperado+="${GW%.*}.$(( IPI + j )) "; fi
        done
        en_vm_es "$ip" "/etc/hosts: server1..4 resuelven a sus IPs" "${esperado% }" \
            "for n in server1 server2 server3 server4; do getent hosts \$n | awk 'NR==1 {print \$1}'; done | tr '\n' ' ' | sed 's/ \$//'"
        en_vm_es "$ip" "glusterd habilitado"         "enabled"      systemctl is-enabled glusterd
        en_vm_es "$ip" "glusterd en ejecución"       "active"       systemctl is-active glusterd
        sin_actualizaciones "$ip" "" gluster
        en_vm_es "$ip" "cliente de Gluster (mount.glusterfs)" "si"  "test -x /sbin/mount.glusterfs && echo si"
        en_vm_es "$ip" "1 vCPU"                      "1"            nproc
        en_vm_es "$ip" "zona horaria Europe/Madrid"  "Europe/Madrid" timedatectl show -p Timezone --value
        en_vm_es "$ip" "hora sincronizada por NTP activada" "yes"   timedatectl show -p NTP --value
        en_vm_es "$ip" "sudo sin contraseña (como SERVER1)" "root"  sudo -n id -un
        en_vm_es "$ip" "la contraseña de root es s1st3mas" "si"     "sudo $ROOT_ES_S1ST3MAS"
        mids+=( "$(en_vm "$ip" cat /etc/machine-id 2>/dev/null)" )
        hks+=( "$(en_vm "$ip" cat /etc/ssh/ssh_host_ed25519_key.pub 2>/dev/null)" )
    done

    titulo "Entre nodos"
    comprueba "los 4 machine-id son distintos" bash -c "[ \"\$(printf '%s\n' \"\$@\" | sort -u | grep -c .)\" = 4 ]" _ "${mids[@]}"
    comprueba "las 4 claves SSH de host son distintas" bash -c "[ \"\$(printf '%s\n' \"\$@\" | sort -u | grep -c .)\" = 4 ]" _ "${hks[@]}"
    local ip1="${GW%.*}.$IPI" ip4="${GW%.*}.$(( IPI + 3 ))"
    en_vm_es "$ip1" "server1 hace ping a server2 por nombre" "0" "ping -c2 -W2 server2 >/dev/null 2>&1; echo \$?"
    en_vm_es "$ip1" "gluster peer probe server2"     "peer probe: success" "sudo gluster peer probe server2"
    en_vm_es "$ip1" "gluster peer probe server3"     "peer probe: success" "sudo gluster peer probe server3"
    en_vm_es "$ip1" "gluster peer probe server4"     "peer probe: success" "sudo gluster peer probe server4"
    sleep 3
    en_vm_es "$ip1" "3 peers conectados"             "3" "sudo gluster peer status | grep -c 'State: Peer in Cluster (Connected)'"
    comprueba "'sudo systemctl reboot' en server2: vuelve a arrancar (no se apaga)" reinicia_desde_dentro "${GW%.*}.$(( IPI + 1 ))" "${PD}-server2"
    en_vm_es "${GW%.*}.$(( IPI + 1 ))" "server2 tras el reinicio: 3 montajes xfs" "3" "mount -t xfs | grep -c ' /gluster[123] '"

    # ---------- C1b: el epígrafe 2.9 e)-h): MySQL en Podman sobre vDisperso, en server4 ----------
    if [[ -n "${SIN_MYSQL:-}" ]]; then
        info "SIN_MYSQL=1: se omite la prueba de MySQL en server4"
    else
        titulo "C1b: vDisperso montado en server4 y MySQL en Podman encima (boletín 2, 2.9 e-h; 1 GB de RAM)"
        for i in 0 1 2; do en_vm "${GW%.*}.$(( IPI + i ))" sudo mkdir -p /gluster3/brick >>"$LOG" 2>&1; done
        en_vm_es "$ip1" "volumen vDisperso creado (disperse 3, redundancy 1)" "volume create: vDisperso: success: please start the volume to access data" \
            "sudo gluster --mode=script volume create vDisperso disperse 3 redundancy 1 server1:/gluster3/brick server2:/gluster3/brick server3:/gluster3/brick"
        en_vm_es "$ip1" "vDisperso iniciado"             "volume start: vDisperso: success" "sudo gluster volume start vDisperso"
        en_vm_es "$ip4" "server4 monta vDisperso en /disperso" "0" "sudo mkdir -p /disperso && sudo mount -t glusterfs server1:/vDisperso /disperso; echo \$?"
        inicio=$SECONDS
        en_vm_es "$ip4" "apt instala podman"             "0" "sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq podman >/dev/null 2>&1; echo \$?"
        en_vm_es "$ip4" "contenedor mysql:latest con /var/lib/mysql en /disperso" "0" \
            "sudo podman run -d --name glusterSQL -e MYSQL_ROOT_PASSWORD=pruebas -v /disperso:/var/lib/mysql docker.io/library/mysql:latest >/dev/null 2>&1; echo \$?"
        sleep 90
        en_vm_es "$ip4" "MySQL sigue en marcha a los 90 s" "running" "sudo podman inspect -f '{{.State.Status}}' glusterSQL"
        # La línea del servidor ('port: 3306  MySQL Community Server'), no la del X Plugin (33060)
        en_vm_es "$ip4" "MySQL acepta conexiones"        "1" "sudo podman logs glusterSQL 2>&1 | grep -c 'ready for connections.* port: 3306 '"
        en_vm_es "$ip4" "sin OOM killer"                 "0" "sudo dmesg | grep -ci 'out of memory'"
        info "memoria de server4 con MySQL: $(en_vm "$ip4" "free -m | awk '/^Mem:/ {print \$2\" MB en total, \"\$7\" MB disponibles\"}'" 2>/dev/null); contenedor: $(en_vm "$ip4" "sudo podman stats --no-stream --format '{{.MemUsage}}' glusterSQL" 2>/dev/null)"
        info "tiempo de C1b: $(( SECONDS - inicio ))s"
    fi

    # ---------- C2: rehacer los nodos reutilizando la base, con los 7 discos de crea-entorno.sh ----------
    titulo "C2: los 4 nodos de nuevo a partir de gluster-base.qcow2 (--limpiar --base) con --discos-nodo 7"
    inicio=$SECONDS
    salida="$(ejecutar_script ${PO[@]+"${PO[@]}"} --limpiar --gluster-cluster --base ${PF}gluster-base.qcow2 --discos-nodo 7 ${IO[@]+"${IO[@]}"} 2>&1)"; rc=$?
    echo "$salida" >> "$LOG"
    info "tiempo total: $(( SECONDS - inicio ))s"
    [[ $rc == 0 ]] && ok "termina con código 0" || { ko "código $rc"; echo "$salida" | tail -12 | sed 's/^/    | /'; }
    grep -q "Fase 1 de 2: se omite" <<< "$salida" && ok "se omite la fase 1" || ko "no omitió la fase 1"
    comprueba "gluster-base.qcow2 sigue existiendo (--limpiar no lo ha tocado)" test -f "$SILO/${PF}gluster-base.qcow2"
    comprueba "los 4 nodos en ejecución" bash -c "[ \"\$(virsh list --name | grep -c '^${PD}-server[1-4]$')\" = 4 ]"
    comprueba "server3 es COW de gluster-base.qcow2" bash -c "[ \"\$(qemu-img info -U --output=json '$SILO/${PF}server3.qcow2' | jq -r '.\"backing-filename\"')\" = ${PF}gluster-base.qcow2 ]"
    comprueba "server3 con 8 discos virtio (vda + vdb..vdh)" bash -c "[ \"\$(virsh domblklist ${PD}-server3 | grep -c '^ vd')\" = 8 ]"
    ip="${GW%.*}.$(( IPI + 2 ))"
    en_vm_es "$ip" "server3: hostname"                    "server3"      hostname
    en_vm_es "$ip" "server3: cloud-init sin errores ni avisos" "0"     "$CI_SIN_ERRORES"
    en_vm_es "$ip" "server3: 3 montajes xfs en /gluster*" "3"            "mount -t xfs | grep -c ' /gluster[123] '"
    en_vm_es "$ip" "server3: vde..vdh sin formatear"      ""             "lsblk -no FSTYPE /dev/vde /dev/vdf /dev/vdg /dev/vdh | tr -d '\n '"
    en_vm_es "$ip" "server3: glusterd en ejecución"       "active"       systemctl is-active glusterd
    sin_actualizaciones "$ip" "server3: " gluster

    # ---------- Limpieza ----------
    echo
    if [[ -n "${CONSERVAR:-}" ]]; then
        info "OJO: la clave de pruebas se borra al terminar; solo podrás entrar por consola (root / s1st3mas)"
    else
        salida="$(ejecutar_script ${PO[@]+"${PO[@]}"} --eliminar server1 server2 server3 server4 gluster-base 2>&1)"; rc=$?
        echo "$salida" >> "$LOG"
        [[ $rc == 0 ]] && ok "clúster eliminado con --eliminar" || ko "--eliminar del clúster: código $rc"
        comprueba "no queda ningún nodo ni la base" bash -c "! virsh list --all --name | grep -qE '^${PD}-(server[1-4]|gluster-base)$' && [ ! -e '$SILO/${PF}gluster-base.qcow2' ]"
        info "fin de la fase C (CONSERVAR=1 para mantener el clúster)"
    fi
    limpieza_pendiente
}

########################################
# Fase D: --examen-glusterfs (la infraestructura de los controles)
########################################

# Espera a que un nodo arrancado responda por SSH en su IP
espera_ssh() {   # DOMINIO IP
    local d="$1" ip="$2" i
    for i in $(seq 60); do
        if virsh domifaddr "$d" --source agent 2>/dev/null | grep " $ip/" >/dev/null && en_vm "$ip" true 2>/dev/null; then
            return 0
        fi
        sleep 3
    done
    return 1
}

fase_d() {
    local PD="${PREFIJO:-$USUARIO}" PF="${PREFIJO:+$PREFIJO-}"
    local -a PO=() IO=()
    if [[ -n "${PREFIJO:-}" ]]; then PO=( --prefijo "$PREFIJO" ); fi
    # Último número de la IP de server1: el del script, salvo IP_INICIAL
    local IPI="${IP_INICIAL:-10}"
    if [[ ! "$IPI" =~ ^[0-9]+$ ]]; then
        echo "IP_INICIAL debe ser un número (el último de la IP de server1): '$IPI'" >&2
        exit 1
    fi
    if [[ -n "${IP_INICIAL:-}" ]]; then IO=( --ip-inicial "$IPI" ); fi
    titulo "Fase D: --examen-glusterfs${PREFIJO:+ (prefijo $PREFIJO)}${IP_INICIAL:+ (IPs desde la .$IPI)}"
    descubrir_red

    local salida rc inicio i h ip d
    salida="$(ejecutar_script ${PO[@]+"${PO[@]}"} --dry-run --examen-glusterfs ${IO[@]+"${IO[@]}"} 2>&1)"; rc=$?
    if [[ $rc != 0 ]]; then
        ko "el --dry-run de --examen-glusterfs falla con código $rc"
        echo "$salida" | head -12 | sed 's/^/    | /'
        if [[ $rc == 42 ]]; then
            echo "  Si esas IPs las tienen máquinas tuyas que quieres conservar, repite con otras:"
            echo "    IP_INICIAL=N ${PREFIJO:+PREFIJO=$PREFIJO }bash $0 d      (los nodos usarán de la .N a la .N+3)"
        fi
        exit 1
    fi
    if grep -q "se van a eliminar estos elementos" <<< "$salida" && [[ -z "${LIMPIAR:-}" ]]; then
        echo "  --examen-glusterfs eliminaría esto, que ya existe:"
        echo "$salida" | sed -n '/se van a eliminar/,/dry-run: no se elimina/p' | sed 's/^/    | /'
        echo
        echo "  Si quieres que lo elimine, repite con:"
        echo "    LIMPIAR=1 bash $0 d      (o, para no tocarlo: PREFIJO=prueba bash $0 d)"
        exit 1
    fi
    grep -q "instala Podman al crearse" <<< "$salida" && ok "el plan anuncia Podman en server4" || ko "el plan no menciona Podman"
    grep -q "instantánea estado_inicial" <<< "$salida" && ok "el plan anuncia la instantánea" || ko "el plan no menciona la instantánea"

    # ---------- D1: la infraestructura, de cero ----------
    titulo "D1: --examen-glusterfs"
    anotar_pendiente "${PREFIJO:-}" server1 server2 server3 server4 gluster-base
    inicio=$SECONDS
    salida="$(ejecutar_script ${PO[@]+"${PO[@]}"} --examen-glusterfs ${IO[@]+"${IO[@]}"} 2>&1)"; rc=$?
    echo "$salida" >> "$LOG"
    info "tiempo total: $(( SECONDS - inicio ))s"
    [[ $rc == 0 ]] && ok "termina con código 0" || { ko "código $rc"; echo "$salida" | tail -20 | sed 's/^/    | /'; }
    echo "$salida" | grep -E "operativa tras|Base lista|apagada, con la instantánea|Deshaciendo|AVISO|ERROR|OJO" | sed 's/^/    | /'
    if [[ $rc != 0 ]] && sigue_lo_de_antes; then limpieza_pendiente; return; fi
    grep -q "Estado       : apagados, cada uno con la instantánea estado_inicial" <<< "$salida" \
        && ok "el resumen dice que quedan apagados y con la instantánea" || ko "el resumen no da los cuatro por apagados y con instantánea"
    grep -q "Podman       : instalado en server4" <<< "$salida" \
        && ok "el resumen da Podman por instalado en server4" || ko "el resumen no da Podman por instalado"

    comprueba "la base ya no existe como dominio" bash -c "! virsh dominfo ${PD}-gluster-base >/dev/null 2>&1"
    comprueba "gluster-base.qcow2 se conserva, COW de $NOBLE" bash -c "[ \"\$(qemu-img info -U --output=json '$SILO/${PF}gluster-base.qcow2' | jq -r '.\"backing-filename\"')\" = $NOBLE ]"
    comprueba "no queda el disco provisional gluster-base.nueva.qcow2" bash -c "[ ! -e '$SILO/${PF}gluster-base.nueva.qcow2' ]"
    for i in 0 1 2 3; do
        h="server$(( i + 1 ))"; d="${PD}-$h"
        comprueba "$h: apagado" bash -c "[ \"\$(virsh domstate $d)\" = 'shut off' ]"
        comprueba "$h: con la instantánea estado_inicial" bash -c "virsh snapshot-list $d --name | grep -qx estado_inicial"
        comprueba "$h: 8 discos virtio (vda + vdb..vdh)" bash -c "[ \"\$(virsh domblklist $d --inactive | grep -c '^ vd')\" = 8 ]"
        comprueba "$h: sin ISO de cloud-init en la definición" bash -c "! virsh domblklist $d --inactive | grep -q cloudinit"
        comprueba "$h: COW de gluster-base.qcow2" bash -c "[ \"\$(qemu-img info --output=json '$SILO/${PF}$h.qcow2' | jq -r '.\"backing-filename\"')\" = ${PF}gluster-base.qcow2 ]"
    done

    # ---------- D2: arrancarlos con la orden del resumen y mirarlos por dentro ----------
    titulo "D2: arranque con la orden del resumen y estado inicial de cada nodo"
    comprobar_nodos_examen() {   # TEXTO
        local i h ip d
        for i in 0 1 2 3; do
            h="server$(( i + 1 ))"; d="${PD}-$h"; ip="${GW%.*}.$(( IPI + i ))"
            if ! espera_ssh "$d" "$ip"; then
                ko "$h ($1): no responde por SSH en $ip"
                continue
            fi
            comprueba "$h ($1): on_reboot=restart en la definición en ejecución" reinicia_bien "$d"
            en_vm_es "$ip" "$h ($1): hostname"                    "$h"       hostname
            en_vm_es "$ip" "$h ($1): cloud-init sin errores ni avisos" "0"   "$CI_SIN_ERRORES"
            en_vm_es "$ip" "$h ($1): 3 montajes xfs en /gluster*" "3"        "mount -t xfs | grep -c ' /gluster[123] '"
            en_vm_es "$ip" "$h ($1): /gluster1 vacío"             "0"        "ls -A /gluster1 | wc -l"
            en_vm_es "$ip" "$h ($1): vde..vdh sin formatear"      ""         "lsblk -no FSTYPE /dev/vde /dev/vdf /dev/vdg /dev/vdh | tr -d '\n '"
            en_vm_es "$ip" "$h ($1): glusterd habilitado"         "enabled"  systemctl is-enabled glusterd
            # Recién arrancado el nodo, glusterd puede estar aún arrancando
            # ("activating"): se le da hasta un minuto
            en_vm_es "$ip" "$h ($1): glusterd en ejecución"       "active"   "for i in \$(seq 1 30); do [ \"\$(systemctl is-active glusterd)\" = activating ] || break; sleep 2; done; systemctl is-active glusterd"
            sin_actualizaciones "$ip" "$h ($1): " gluster
            en_vm_es "$ip" "$h ($1): sin TSP (ningún par)"        "Number of Peers: 0" "sudo gluster peer status"
            en_vm_es "$ip" "$h ($1): /etc/hosts con los 4 nodos"  "4"        "grep -cE '^${GW%.*}\.[0-9]+ server[1-4]\$' /etc/hosts"
            en_vm_es "$ip" "$h ($1): zona horaria"                "Europe/Madrid" "timedatectl show -p Timezone --value"
            if [[ "$h" == server4 ]]; then
                en_vm_es "$ip" "$h ($1): Podman instalado"        "si"       "command -v podman >/dev/null && echo si || echo no"
            else
                en_vm_es "$ip" "$h ($1): sin Podman"              "no"       "command -v podman >/dev/null && echo si || echo no"
            fi
        done
    }
    # La orden, tal como la da el resumen
    local orden
    orden="$(grep -E '^  for n in .*; do virsh start ' <<< "$salida" | head -1)"
    if [[ -n "$orden" ]]; then
        ok "el resumen da la orden de arrancarlos"
        bash -c "$orden" >>"$LOG" 2>&1
    else
        ko "el resumen no da la orden de arrancarlos"
        for i in 1 2 3 4; do virsh start "${PD}-server$i" >>"$LOG" 2>&1; done
    fi
    comprobar_nodos_examen "recién creado"
    en_vm "${GW%.*}.$(( IPI + 3 ))" "podman --version" 2>>"$LOG" | sed 's/^/    | server4: /'

    # ---------- D3: cambiar algo, revertir la instantánea y comprobar que vuelve ----------
    titulo "D3: cambios, snapshot-revert con la orden del resumen y vuelta al estado inicial"
    ip="${GW%.*}.$IPI"
    en_vm "$ip" "sudo touch /gluster1/marca-de-prueba && sudo gluster peer probe server2" >>"$LOG" 2>&1
    en_vm_es "$ip" "server1: el cambio está hecho (un par y un fichero)" "Number of Peers: 1" "sudo gluster peer status"
    orden="$(grep -E '^  for n in .*; do virsh snapshot-revert ' <<< "$salida" | head -1)"
    if [[ -n "$orden" ]]; then
        ok "el resumen da la orden de revertirlos"
        # Con -e, el bucle se detiene en el primer nodo que falle: sin él, solo
        # contaría el resultado del último
        bash -e -c "$orden" >>"$LOG" 2>&1 && ok "snapshot-revert de los cuatro, con los nodos encendidos" || ko "snapshot-revert ha fallado en algún nodo (mira el log)"
    else
        ko "el resumen no da la orden de revertirlos"
    fi
    for i in 1 2 3 4; do
        comprueba "server$i: apagado tras revertir" bash -c "[ \"\$(virsh domstate ${PD}-server$i)\" = 'shut off' ]"
    done
    for i in 1 2 3 4; do virsh start "${PD}-server$i" >>"$LOG" 2>&1; done
    comprobar_nodos_examen "tras revertir"

    # ---------- D4: repetir la orden y que la base nueva no llegue a estar lista ----------
    # Con una espera de 20 s la base no termina: los nodos de antes tienen que
    # seguir como estaban, con su instantánea, y la base anterior intacta
    titulo "D4: --examen-glusterfs otra vez, con la base nueva sin terminar (espera de 20 s)"
    local inodo_base
    inodo_base="$(stat -c %i "$SILO/${PF}gluster-base.qcow2" 2>/dev/null)"
    salida="$(CI_PROVISION_WAIT_TIMEOUT=20 ejecutar_script ${PO[@]+"${PO[@]}"} --examen-glusterfs ${IO[@]+"${IO[@]}"} 2>&1)"; rc=$?
    echo "$salida" >> "$LOG"
    [[ $rc == 70 ]] && ok "termina con código 70 (la base no llega a estar lista)" || { ko "código $rc (se esperaba 70)"; echo "$salida" | tail -12 | sed 's/^/    | /'; }
    grep -q "se eliminan cuando la base nueva esté lista" <<< "$salida" && ok "la lista avisa de que lo de antes se elimina con la base lista" || ko "la lista no avisa de cuándo se elimina"
    grep -q "nada que existiera antes de ejecutar el script se ha tocado" <<< "$salida" && ok "el deshacer dice que no se ha tocado nada de antes" || ko "el deshacer no dice que no se ha tocado nada de antes"
    for i in 1 2 3 4; do
        comprueba "server$i: sigue, encendido y con la instantánea estado_inicial" bash -c "[ \"\$(virsh domstate ${PD}-server$i)\" = running ] && virsh snapshot-list --name ${PD}-server$i | grep -qx estado_inicial"
    done
    comprueba "la base anterior sigue intacta (el mismo fichero)" bash -c "[ \"\$(stat -c %i '$SILO/${PF}gluster-base.qcow2')\" = '$inodo_base' ]"
    comprueba "no queda el disco provisional ni el dominio de la base" bash -c "[ ! -e '$SILO/${PF}gluster-base.nueva.qcow2' ] && ! virsh dominfo ${PD}-gluster-base >/dev/null 2>&1"
    en_vm_es "${GW%.*}.$IPI" "server1 sigue respondiendo" "server1" hostname

    # ---------- D5: repetirla hasta el final, con los nodos de antes encendidos ----------
    # El camino normal de --limpiar sobre una infraestructura que ya existe: la
    # base nueva sustituye a la anterior, y los nodos nuevos a los de antes
    titulo "D5: --examen-glusterfs otra vez, hasta el final: la base y los nodos se sustituyen"
    inicio=$SECONDS
    salida="$(ejecutar_script ${PO[@]+"${PO[@]}"} --examen-glusterfs ${IO[@]+"${IO[@]}"} 2>&1)"; rc=$?
    echo "$salida" >> "$LOG"
    info "tiempo total: $(( SECONDS - inicio ))s"
    [[ $rc == 0 ]] && ok "termina con código 0" || { ko "código $rc"; echo "$salida" | tail -20 | sed 's/^/    | /'; }
    grep -q "Base lista; se elimina lo que había antes" <<< "$salida" && ok "lo de antes se elimina con la base lista" || ko "no dice que lo de antes se elimina con la base lista"
    comprueba "la base es otro fichero, COW de $NOBLE" bash -c "[ -e '$SILO/${PF}gluster-base.qcow2' ] && [ \"\$(stat -c %i '$SILO/${PF}gluster-base.qcow2')\" != '$inodo_base' ] && [ \"\$(qemu-img info -U --output=json '$SILO/${PF}gluster-base.qcow2' | jq -r '.\"backing-filename\"')\" = $NOBLE ]"
    comprueba "no queda el disco provisional ni el dominio de la base" bash -c "[ ! -e '$SILO/${PF}gluster-base.nueva.qcow2' ] && ! virsh dominfo ${PD}-gluster-base >/dev/null 2>&1"
    for i in 1 2 3 4; do
        comprueba "server$i: apagado, con la instantánea estado_inicial y COW de gluster-base.qcow2" bash -c "[ \"\$(virsh domstate ${PD}-server$i)\" = 'shut off' ] && virsh snapshot-list --name ${PD}-server$i | grep -qx estado_inicial && [ \"\$(qemu-img info -U --output=json '$SILO/${PF}server$i.qcow2' | jq -r '.\"backing-filename\"')\" = ${PF}gluster-base.qcow2 ]"
    done

    # ---------- Limpieza ----------
    echo
    if [[ -n "${CONSERVAR:-}" ]]; then
        info "OJO: la clave de pruebas se borra al terminar; solo podrás entrar por consola (root / s1st3mas)"
    else
        salida="$(ejecutar_script ${PO[@]+"${PO[@]}"} --eliminar server1 server2 server3 server4 gluster-base 2>&1)"; rc=$?
        echo "$salida" >> "$LOG"
        [[ $rc == 0 ]] && ok "infraestructura eliminada con --eliminar (nodos con instantánea incluidos)" || ko "--eliminar: código $rc"
        comprueba "no queda ningún nodo ni la base" bash -c "! virsh list --all --name | grep -qE '^${PD}-(server[1-4]|gluster-base)$' && [ ! -e '$SILO/${PF}gluster-base.qcow2' ] && [ ! -e '$SILO/${PF}server1-vdh.qcow2' ]"
    fi
    limpieza_pendiente
}

########################################
# Main
########################################
[[ -f "$SCRIPT" ]] || { echo "No encuentro $SCRIPT"; exit 1; }

# Al salir, también con Ctrl+C o si se corta la conexión, se elimina lo que haya
# creado la batería y se borra la clave. Desde la primera señal se ignoran las
# demás, también en lo que se lanza para limpiar. PIPE: sin terminal, un corte de
# la conexión se nota al escribir.
CLAVE_DIR=""
al_salir() {
    trap '' INT TERM HUP PIPE
    limpieza_pendiente
    borrar_temporales
    if [[ -n "$CLAVE_DIR" ]]; then rm -rf "$CLAVE_DIR"; fi
}
trap al_salir EXIT
trap 'trap "" INT TERM HUP PIPE; exit 130' INT TERM HUP PIPE

# Clave de usar y tirar para entrar en las máquinas de prueba (fases B, C y D)
if [[ "$FASE" != a ]]; then
    CLAVE_DIR="$(mktemp -d "$HOME/.ci-provision-pruebas.XXXXXX")" || { echo "No puedo crear el directorio de la clave de pruebas"; exit 1; }
    chmod 700 "$CLAVE_DIR"
    ssh-keygen -q -t ed25519 -N '' -C "ci-provision-pruebas (desechable)" -f "$CLAVE_DIR/clave" || { echo "No puedo generar la clave de pruebas"; exit 1; }
    export CI_PROVISION_PUBKEY="$CLAVE_DIR/clave.pub"
fi

echo "Script : $SCRIPT"
echo "Silo   : $SILO"
echo "Usuario: $USUARIO"
echo "Log    : $LOG"
if [[ -n "$CLAVE_DIR" ]]; then
    echo "Clave  : de usar y tirar, en $CLAVE_DIR (se borra al terminar)"
fi

case "$FASE" in
    a)     fase_a ;;
    b)     fase_b ;;
    c)     fase_c ;;
    d)     fase_d ;;
    todas) fase_a; fase_b; fase_c; fase_d ;;
    *)     echo "Fase desconocida '$FASE'. Usa: a | b | c | d | todas"; exit 1 ;;
esac

echo
echo "═══ Resultado: $OK correctas, $KO fallidas. Detalle en $LOG ═══"
exit $(( KO > 0 ))
