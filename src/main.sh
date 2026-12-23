#!/bin/bash
set -euo pipefail

# Los diálogos de whiptail necesitan una locale UTF-8 (si no, cortan los
# textos en la primera tilde): la del usuario si lo es, o C.UTF-8
LOCALE_UTF8="${LC_ALL:-${LANG:-}}"
case "${LOCALE_UTF8,,}" in
    *utf-8*|*utf8*) ;;
    *) LOCALE_UTF8="C.UTF-8" ;;
esac

# Salidas de las herramientas en formato neutro, independiente del idioma
# configurado en el servidor.
export LC_ALL=C

# Las máquinas de la asignatura son las de libvirt del sistema. Sin una sesión
# de login (p.ej. 'ssh servidor ./ci-provision.sh ...'), o con una variable
# LIBVIRT_DEFAULT_URI heredada, virsh podría conectarse a qemu:///session, no
# ver ninguna máquina y dar todos los discos por sueltos. Por eso se fija
# siempre; solo para desarrollo se puede cambiar con CI_PROVISION_LIBVIRT_URI.
export LIBVIRT_DEFAULT_URI="${CI_PROVISION_LIBVIRT_URI:-qemu:///system}"

VERSION="3.1.10"

########################################
# Configuración general
########################################
SILO_DIR="$HOME/imagenesMV"
# La clave del manual. Se puede cambiar desde el entorno: la batería de pruebas
# del servidor pone aquí su clave de usar y tirar (ver DESARROLLO.md)
PUBKEY_PATH="${CI_PROVISION_PUBKEY:-$HOME/.ssh/id_rsa.pub}"

# Imágenes de partida (--imagen). Las dos imágenes cloud se descargan al silo
# si faltan, con el nombre y desde la URL que dan los boletines.
#   noble        Ubuntu 24.04: SERVER1 y nodos GlusterFS del boletín 2
#   debian12     Debian 12: SERVER1 del boletín 1
#   ubuntu-base  la imagen del boletín 1 que dejan los profesores en
#                /home/ssoo-shared; solo para la base GlusterFS, si se quiere
#                hacer como la construcción manual del boletín (epígrafe 2.4),
#                sobre una copia suya en el silo
IMAGEN_NOBLE="noble-server-cloudimg-amd64.img"
URL_NOBLE="https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img"
IMAGEN_DEBIAN="debian12.qcow2"
URL_DEBIAN="https://cloud.debian.org/images/cloud/bookworm/latest/debian-12-generic-amd64.qcow2"
# Sumas publicadas junto a cada imagen, para comprobar la descarga
SUMAS_NOBLE="https://cloud-images.ubuntu.com/noble/current/SHA256SUMS"
SUMAS_DEBIAN="https://cloud.debian.org/images/cloud/bookworm/latest/SHA512SUMS"
# Directorio compartido de los profesores: ubuntu-base.qcow2 y, si están ahí,
# copias de las imágenes cloud (se copian en vez de descargarlas). Se puede
# cambiar desde el entorno; los tests lo usan para no depender del servidor.
DIR_COMPARTIDO="${CI_PROVISION_DIR_COMPARTIDO:-/home/ssoo-shared}"
UBUNTU_BASE_COMPARTIDA="$DIR_COMPARTIDO/ubuntu-base.qcow2"
IMAGEN_DEFECTO="noble"                # máquinas sueltas
IMAGEN_DEFECTO_GLUSTER="noble"        # --glusterfs y --gluster-cluster

# Los fija elegir_imagen según --imagen (o comprobar_imagen_base, con --base)
IMAGEN=""          # noble | debian12 | ubuntu-base
BASE_IMG=""        # fichero del que sale el disco principal
BASE_IMG_URL=""    # de dónde se descarga si falta (vacío: no se descarga)
BASE_IMG_SUMAS=""  # fichero de sumas publicado junto a la imagen
OS_VARIANT=""      # variante de SO que se declara a virt-install

# Usuario del servidor: de él salen los nombres de los dominios y el de la red
USUARIO="$(id -un)"

# Contraseña de consola de 'root' (la misma que usa el manual de laboratorio).
# 'administrador' no tiene contraseña: por SSH se entra con clave; solo con
# --ssh-pass se le da una, y entonces la elige el alumno.
PASS_CONSOLA="s1st3mas"

# Discos
TAM_DISCO_DEFECTO="40G"
TAM_DISCO_EXTRA="40G"
UNIDADES_EXTRA=(vdb vdc vdd vde vdf vdg)          # --extra-disks (boletín 2, epígrafe 2.1)

# Clúster GlusterFS (boletín 2, epígrafe 2.4)
CLUSTER_BASE="gluster-base"
CLUSTER_NODOS=(server1 server2 server3 server4)
CLUSTER_IP_INICIAL=10                             # server1 = .10, server2 = .11, ... (--ip-inicial)
CLUSTER_RAM_MB=1024                               # recursos por nodo: los mismos que
CLUSTER_VCPUS=1                                   # usa crea-entorno.sh
CLUSTER_MONTAJES=(/gluster1 /gluster2 /gluster3)  # vdb, vdc y vdd, formateados en xfs
OPCIONES_FSTAB_CLUSTER="auto,async,nofail"        # las mismas líneas de fstab que crea-entorno.sh
# Discos extra por nodo (--discos-nodo): los tres del boletín por defecto;
# crea-entorno.sh conecta siete (vdb..vdh), de los que solo formatea tres
UNIDADES_POSIBLES_NODO=(vdb vdc vdd vde vdf vdg vdh)
DISCOS_NODO_DEFECTO=3
UNIDADES_CLUSTER=()                               # las fija validar_opciones

# Infraestructura de los controles de GlusterFS (--examen-glusterfs): el
# clúster anterior con todos los discos por nodo y Podman en uno de ellos; al
# terminar, los nodos quedan apagados y con una instantánea de recién creados
OPCION_EXAMEN="--examen-glusterfs"
NODO_PODMAN="server4"
PAQUETE_PODMAN="podman"
INSTANTANEA_INICIAL="estado_inicial"

# Recursos por defecto de una máquina suelta
RAM_MB_DEFECTO=2048
VCPUS_DEFECTO=2
RAM_MB_MINIMO=512

# Espera a que cloud-init termine (segundos). Se pueden ajustar desde el
# entorno (con nombres propios, para no recoger por accidente variables del
# alumno); los tests lo usan para no esperar de verdad. Se validan en
# validar_opciones.
WAIT_TIMEOUT="${CI_PROVISION_WAIT_TIMEOUT:-300}"          # máximo antes de rendirse
# Lo mismo, cuando hay que instalar paquetes (la base GlusterFS y los nodos de
# --examen-glusterfs): con el servidor muy cargado, cinco minutos no bastan
WAIT_TIMEOUT_BASE="${CI_PROVISION_WAIT_TIMEOUT_BASE:-${CI_PROVISION_WAIT_TIMEOUT:-900}}"
POLL_SECS="${CI_PROVISION_POLL_SECS:-3}"                  # cada cuánto se consulta
GRACE_SECS="${CI_PROVISION_GRACE_SECS:-5}"                # margen si no se puede consultar cloud-init
SHUTDOWN_TIMEOUT="${CI_PROVISION_SHUTDOWN_TIMEOUT:-120}"  # apagado limpio (la base del clúster, el reinicio en frío y la entrega de --examen-glusterfs)

########################################
# Opciones (valores por defecto)
########################################
EXTRA_DISKS=false
GLUSTERFS=false
CLUSTER=false
EXAMEN=false        # --examen-glusterfs
LIMPIAR=false
DRY_RUN=false
NO_WAIT=false
LISTAR=false        # --listar
ELIMINAR=false      # --eliminar MAQUINA...
ELIMINAR_TODO=false # --eliminar-todo
MENU=false          # --menu: asistente con whiptail
SI=false            # --si: da por contestadas que sí las confirmaciones
NOMBRES=()          # --eliminar: máquinas a eliminar

RED_OPT=""
DISCO_OPT=""
TAM_DISCO="$TAM_DISCO_DEFECTO"
TAM_EXPLICITO=false  # --tam: si no se indica, el disco crece hasta el tamaño de la imagen
IMAGEN_OPT=""        # --imagen
DISCOS_NODO_OPT=""   # --discos-nodo
IP_INICIAL_OPT=""    # --ip-inicial
RAM_OPT=""
VCPUS_OPT=""
SSH_PASS=""
NO_ROOT=false      # --no-root: root sin contraseña, como en las máquinas hechas a mano
NO_GRAFICOS=false  # --no-virt-viewer: sin consola gráfica
BASE_OPT=""        # --base: imagen del silo de la que hacer la copia COW
PREFIJO_OPT=""     # --prefijo: sustituye al usuario en los nombres de lo que se crea

MAQUINA=""
IP=""

# Derivados
PREFIJO_DOMINIO=""   # delante de MAQUINA en el dominio: el usuario o --prefijo
PREFIJO_FICHERO=""   # delante de MAQUINA en los ficheros: nada o "PREFIJO-"
VM_NAME=""
HOST_NAME=""
DISCO_MAIN=""
NET_NAME=""
RAM_MB=""
VCPUS=""

# Ficheros cloud-init de la máquina que se está generando
WORKDIR=""
USER_DATA=""
META_DATA=""
NETWORK_DATA=""

# Comando virt-install, como array para poder ejecutarlo y mostrarlo tal cual
VIRT_INSTALL_CMD=()

# En --dry-run: la imagen base no está y habría que descargarla
BASE_IMG_FALTA=false

########################################
# Registro de lo creado, para poder deshacerlo si algo falla a medias
########################################
DOMINIOS_CREADOS=()
DISCOS_CREADOS=()
DIRS_CREADOS=()          # directorios cloud-init nuevos de esta ejecución
BASE_CONSERVADA=""       # imagen base GlusterFS ya terminada: no se deshace aunque falle lo siguiente
ELIMINADOS_ANTES=()      # lo que existía y ya se ha eliminado (--limpiar, --examen-glusterfs)
RESTOS_ELIMINADOS=()     # lo que se ha eliminado al empezar porque estorbaba para construir la base
SIN_ELIMINAR=""          # la máquina que se está eliminando (si se corta ahí, puede haber quedado apagada)
SIN_ELIMINAR_EN=""       # la lista en la que se anotaría
LUEGO_DOMINIOS=()        # lo que existía y se elimina cuando la base GlusterFS nueva esté lista
LUEGO_FICHEROS=()
CREACION_COMPLETA=false   # true cuando ya solo queda esperar: a partir de ahí no se deshace nada
SALIDA_CONTROLADA=false   # true si se sale por un error propio (validaciones)
INTERRUMPIDO=false        # true si el usuario pulsa Ctrl-C

########################################
# Carga de librerías
########################################
source "$(dirname "${BASH_SOURCE[0]}")/../lib/validations.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/limpieza.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/cloudinit.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/discos.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/espera.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/cluster.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/gestion.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/asistente.sh"

########################################
# Función de error con código
########################################
error() {
    local code="$1"
    shift
    SALIDA_CONTROLADA=true
    echo "ERROR [$code] $*" >&2
    exit "$code"
}

########################################
# Deshacer lo creado si la ejecución se interrumpe a medias
#
# Solo se eliminan los elementos creados por ESTA ejecución: los dominios, los
# discos y los ficheros cloud-init que el propio script acaba de crear. Nada
# preexistente se toca.
########################################
revertir_cambios() {
    # Con la imagen base terminada ya no hay dominios ni discos que deshacer,
    # pero sí que decir: dónde queda la base y qué se ha eliminado
    if (( ${#DOMINIOS_CREADOS[@]} + ${#DISCOS_CREADOS[@]} + ${#ELIMINADOS_ANTES[@]} + ${#RESTOS_ELIMINADOS[@]} == 0 )) &&
       [[ -z "$BASE_CONSERVADA" && -z "$SIN_ELIMINAR" ]]; then
        return 0
    fi

    echo >&2
    if (( ${#DOMINIOS_CREADOS[@]} + ${#DISCOS_CREADOS[@]} + ${#DIRS_CREADOS[@]} > 0 )); then
        echo "Deshaciendo lo que se había creado en esta ejecución:" >&2
    fi

    local dominio disco rc cortado=false ajenos=()
    for dominio in ${DOMINIOS_CREADOS[@]+"${DOMINIOS_CREADOS[@]}"}; do
        # Se registra antes de lanzar virt-install: puede que no llegara a definirlo
        rc=0
        virsh dominfo "$dominio" >/dev/null 2>&1 || rc=$?
        if (( rc == 0 )); then
            # Antes de eliminarlo, que sea de esta ejecución: otro alumno con el
            # mismo prefijo puede haberlo definido entre la comprobación y
            # virt-install. Si no se puede comprobar, no se toca, ni sus discos
            # (podría estar usándolos).
            if ! discos_de_libvirt "$dominio" >/dev/null; then
                echo "  - dominio '$dominio': no se ha podido comprobar si es de esta ejecución; no se toca" >&2
                cortado=true
                continue
            elif ! dominio_en_silo "$dominio"; then
                echo "  - dominio '$dominio': no lo ha creado esta ejecución (sus discos no están en tu silo); no se toca" >&2
                ajenos+=( "$dominio" )
                continue
            fi
        fi
        if (( rc == 0 )); then
            # Falla si ya estaba apagada, y eso no importa: solo cuenta si la
            # ha cortado una señal
            virsh destroy "$dominio" >/dev/null 2>&1 || rc=$?
            (( rc > 128 )) || rc=0
        fi
        if (( rc > 128 )); then
            # Un Ctrl+C ha cortado la orden: la máquina puede seguir definida, o
            # encendida y usando sus discos
            echo "  - dominio '$dominio': interrumpido antes de eliminarlo; puede seguir definido o encendido" >&2
            cortado=true
            continue
        elif (( rc != 0 )); then
            continue
        fi
        # Sin $(…): la orden la lanza el propio script, que es quien tiene
        # las señales atrapadas mientras deshace
        if undefine_dominio "$dominio" >/dev/null; then
            echo "  - dominio '$dominio' eliminado" >&2
        else
            # Sigue definida y apuntando a sus discos: se conservan con ella
            echo "  - dominio '$dominio': no se ha podido eliminar. Hazlo tú: $(orden_undefine "$dominio")" >&2
            cortado=true
        fi
    done

    if $cortado; then
        # Sin saber en qué estado ha quedado la máquina, o si sigue definida, no
        # se borran discos que podría estar usando. --eliminar lo comprueba todo
        # y lo elimina.
        local maquinas=() dir
        # Salvo el cloud-init de una máquina que el script ya eliminó a
        # propósito (la de la imagen base del clúster): no lo usa nadie, y
        # --eliminar no la nombraría
        for dir in ${DIRS_CREADOS[@]+"${DIRS_CREADOS[@]}"}; do
            en_lista "${dir##*/cloudinit-}" ${DOMINIOS_CREADOS[@]+"${DOMINIOS_CREADOS[@]}"} && continue
            [[ -d "$dir" ]] && rm -rf "$dir" && echo "  - ficheros cloud-init '$dir' eliminados" >&2
        done
        for dominio in ${DOMINIOS_CREADOS[@]+"${DOMINIOS_CREADOS[@]}"}; do
            en_lista "$dominio" ${ajenos[@]+"${ajenos[@]}"} && continue
            maquinas+=( "${dominio#"${PREFIJO_DOMINIO}-"}" )
        done
        echo "  Se conservan los discos y los ficheros cloud-init de esta ejecución. Elimínalos con:" >&2
        echo "    $0 ${PREFIJO_OPT:+--prefijo $PREFIJO_OPT }--eliminar ${maquinas[*]}" >&2
    else
        for disco in ${DISCOS_CREADOS[@]+"${DISCOS_CREADOS[@]}"}; do
            [[ -e "$disco" ]] || continue
            if rm -f "$disco"; then
                echo "  - disco '$disco' eliminado" >&2
            fi
        done
        local dir
        for dir in ${DIRS_CREADOS[@]+"${DIRS_CREADOS[@]}"}; do
            [[ -d "$dir" ]] && rm -rf "$dir" && echo "  - ficheros cloud-init '$dir' eliminados" >&2
        done
    fi
    if [[ -n "$BASE_CONSERVADA" && -e "$BASE_CONSERVADA" ]]; then
        echo "  - la imagen base $(basename "$BASE_CONSERVADA") ya estaba terminada y se conserva:" >&2
        # Con el nombre provisional, la siguiente orden que construya la base la
        # elimina: no conviene hacer nodos a partir de ella
        if $EXAMEN || [[ "$BASE_CONSERVADA" == *.nueva.qcow2 ]]; then
            echo "    al repetir la orden se elimina y se vuelve a construir" >&2
        else
            echo "    puedes reutilizarla con --base $(basename "$BASE_CONSERVADA")" >&2
        fi
    fi

    # Si la señal ha llegado con la máquina ya eliminada, cuenta como eliminada
    local e lista
    if [[ -n "$SIN_ELIMINAR" ]] && lista="$(virsh list --all --name 2>/dev/null)" &&
       ! grep -qxF -- "$SIN_ELIMINAR" <<< "$lista"; then
        local -n anotados_ref="$SIN_ELIMINAR_EN"
        anotados_ref+=( "dominio $SIN_ELIMINAR" )
        quitar_de_lista LUEGO_DOMINIOS "$SIN_ELIMINAR"
        SIN_ELIMINAR=""
    fi
    if (( ${#ELIMINADOS_ANTES[@]} > 0 )); then
        echo "  Como se te avisó, ya se ha eliminado lo que existía antes (no se recupera):" >&2
    elif (( ${#RESTOS_ELIMINADOS[@]} > 0 )); then
        echo "  De lo que existía antes solo se ha eliminado lo que estorbaba para construir la imagen base:" >&2
    elif [[ -z "$SIN_ELIMINAR" ]]; then
        echo "  (nada que existiera antes de ejecutar el script se ha tocado)" >&2
    fi
    for e in ${RESTOS_ELIMINADOS[@]+"${RESTOS_ELIMINADOS[@]}"} ${ELIMINADOS_ANTES[@]+"${ELIMINADOS_ANTES[@]}"}; do
        echo "    $e" >&2
    done
    if [[ -n "$SIN_ELIMINAR" ]]; then
        echo "  La máquina '$SIN_ELIMINAR' no se ha llegado a eliminar: puede haber quedado apagada, con sus discos." >&2
    fi
    if (( ${#ELIMINADOS_ANTES[@]} + ${#RESTOS_ELIMINADOS[@]} > 0 && ${#LUEGO_DOMINIOS[@]} + ${#LUEGO_FICHEROS[@]} > 0 )); then
        echo "  Lo demás que existía antes sigue como estaba." >&2
    fi
    if (( ${#ELIMINADOS_ANTES[@]} > 0 )); then
        echo "  Repite la orden para crearlo de nuevo, desde cero." >&2
    fi
}

al_salir() {
    local code=$?
    # Un fallo aquí dentro (p.ej. un echo con el terminal ya cerrado) no debe
    # impedir que se deshaga lo creado
    set +e
    # Ni un segundo Ctrl+C ni una tubería rota (un '| tee' al que ha matado el
    # mismo Ctrl+C): cortarían el deshacer a medias. Lo que queda (eliminar
    # dominios y ficheros) es corto. Con ':' y no con '' (que se heredaría),
    # un virsh que se quede colgado sí se puede cortar: se avisa de ese paso y
    # el deshacer sigue con el resto.
    trap ':' INT TERM HUP PIPE

    if (( code == 0 )); then
        return 0
    fi

    if $INTERRUMPIDO && (( code == 141 )); then
        echo >&2
        echo "Interrumpido: se ha cerrado la orden que recibía la salida del script (un head, un tee…)." >&2
    elif $INTERRUMPIDO; then
        echo >&2
        echo "Interrumpido por el usuario." >&2
    elif ! $SALIDA_CONTROLADA; then
        echo >&2
        echo "ERROR: el script ha terminado de forma inesperada (código $code)." >&2
        echo "       Si el problema persiste, avisa a tu profesor indicando el comando usado." >&2
    fi

    if $CREACION_COMPLETA; then
        echo "Lo creado se conserva: no se deshace nada. Comprueba su estado con:" >&2
        echo "  virsh list --all" >&2
        # Error 71: ha fallado la imagen base y no se ha llegado a los nodos
        if (( code == 71 && ${#LUEGO_DOMINIOS[@]} + ${#LUEGO_FICHEROS[@]} > 0 )); then
            echo "Lo que ya tenías (las demás máquinas y sus discos) sigue como estaba." >&2
        fi
        if $EXAMEN && (( code == 71 )); then
            echo "OJO: la imagen base no ha quedado bien y no se ha creado ningún nodo nuevo. Repite la orden:" >&2
            echo "       $ORDEN_EJECUTADA" >&2
        elif $EXAMEN; then
            # Puede haberse cortado en la espera, en el reinicio en frío o con
            # la mitad de las instantáneas tomadas: lo seguro es rehacerla
            echo "OJO: la infraestructura ha quedado a medias: puede haber nodos encendidos y nodos" >&2
            echo "     sin la instantánea ${INSTANTANEA_INICIAL}. Repite la orden, que los elimina y los vuelve a crear:" >&2
            echo "       $ORDEN_EJECUTADA" >&2
        elif $INTERRUMPIDO; then
            echo "OJO: no se ha expulsado el medio de cloud-init y la máquina se apagará en su primer" >&2
            echo "     reinicio. Cuando termine de configurarse, apágala y arráncala desde fuera" >&2
            echo "     (virsh shutdown NOMBRE; virsh start NOMBRE) antes de tomar instantáneas." >&2
        fi
    else
        revertir_cambios
    fi
}

trap al_salir EXIT
# Cada manejador deja ya ignoradas las señales siguientes, para que ninguna
# llegue entre su 'exit' y el comienzo de al_salir. Una tubería rota (la
# salida pasada a un 'head' o a un 'tee' que termina) se trata como una
# interrupción, con su código de siempre (141).
trap 'trap ":" INT TERM HUP PIPE; INTERRUMPIDO=true; exit 130' INT TERM HUP
trap 'trap ":" INT TERM HUP PIPE; INTERRUMPIDO=true; exit 141' PIPE

########################################
# Función de ayuda
########################################
print_help() {
    cat <<EOF
ci-provision.sh $VERSION

Uso:
  $0 [opciones] MAQUINA [IP]
  $0 [opciones] --gluster-cluster
  $0 [opciones] $OPCION_EXAMEN
  $0 --listar
  $0 --eliminar MAQUINA [MAQUINA...]
  $0 --eliminar-todo
  $0 --menu                  (asistente con menús; también al ejecutarlo sin argumentos)

Crea una máquina virtual con cloud-init en tu silo ($SILO_DIR).
De MAQUINA salen el nombre del dominio (${USUARIO}-MAQUINA), el nombre de
host (MAQUINA) y el disco (MAQUINA.qcow2), que el script crea como copia COW
de la imagen cloud de Ubuntu 24.04 ($IMAGEN_NOBLE; si no está en
el silo, la descarga). La red virtual se busca por tu nombre de usuario.

Parámetros:
  MAQUINA              Nombre corto de la máquina (server1, server2, gluster-base, ...)
  IP                   (Opcional) IP fija dentro de tu red virtual. Sin ella, DHCP.

Opciones:
  --extra-disks        Crea y conecta 6 discos extra de ${TAM_DISCO_EXTRA} (vdb..vdg)
  --imagen IMAGEN      Imagen de partida:
                         noble        Ubuntu 24.04, $IMAGEN_NOBLE (por defecto,
                                      también para la base GlusterFS)
                         debian12     Debian 12, $IMAGEN_DEBIAN (la del boletín 1)
                         ubuntu-base  la imagen del boletín 1 de $DIR_COMPARTIDO;
                                      solo para la base GlusterFS, como en la construcción
                                      manual del boletín 2
                       Las dos primeras se descargan al silo si no están.
                       Con --base, indica de qué imagen sale ese fichero si el script
                       no sabe deducirlo (te lo avisa).
  --glusterfs          Construye una imagen base GlusterFS: crea la máquina con
                       glusterfs-server instalado, glusterd habilitado y el
                       machine-id vacío y, al terminar, la apaga y elimina el
                       dominio. Queda solo MAQUINA.qcow2, listo para hacer copias.
                       Con ubuntu-base, MAQUINA.qcow2 es una copia completa de esa
                       imagen (no depende del fichero de $DIR_COMPARTIDO).
  --gluster-cluster    Construye la infraestructura completa del epígrafe 2.4 del
                       boletín 2: la base anterior (${CLUSTER_BASE}.qcow2) y ${#CLUSTER_NODOS[@]} nodos
                       (${CLUSTER_NODOS[*]}) con IP fija, /etc/hosts, ${DISCOS_NODO_DEFECTO} discos
                       cada uno y ${CLUSTER_MONTAJES[*]} en xfs. No lleva MAQUINA.
  --discos-nodo N      Discos extra por nodo del clúster, de ${DISCOS_NODO_DEFECTO} a ${#UNIDADES_POSIBLES_NODO[@]} (por defecto
                       ${DISCOS_NODO_DEFECTO}, como el boletín; con ${#UNIDADES_POSIBLES_NODO[@]}, como crea-entorno.sh). Solo los
                       tres primeros se formatean y se montan.
  $OPCION_EXAMEN   La infraestructura de los controles de GlusterFS. Como
                       --limpiar --gluster-cluster --discos-nodo ${#UNIDADES_POSIBLES_NODO[@]}: ELIMINA los nodos, la
                       imagen base y sus discos si ya existen y los crea de
                       nuevo, con Podman en ${NODO_PODMAN}. Pide confirmación al
                       empezar y los elimina cuando la imagen base nueva está
                       lista. Cuando los nuevos están configurados, los
                       deja apagados y con la instantánea ${INSTANTANEA_INICIAL}.
                       Solo se combina con --si, --prefijo, --ip-inicial, --red,
                       --ram, --vcpus, --no-root, --no-virt-viewer y --dry-run
                       (--limpiar sobra).
  --ip-inicial N       Último número de la IP del primer nodo del clúster (por defecto
                       ${CLUSTER_IP_INICIAL}: .${CLUSTER_IP_INICIAL} a .$(( CLUSTER_IP_INICIAL + ${#CLUSTER_NODOS[@]} - 1 ))). Útil si el DHCP de tu red las ocupa.
  --base FICHERO       Imagen del silo de la que hacer la copia COW (p.ej. una
                       imagen base GlusterFS que ya tengas). Con --gluster-cluster
                       se omite la fase 1 y los nodos parten de ella.
  --no-root            No habilita al usuario root (queda sin contraseña, como en
                       las máquinas que se crean a mano)
  --no-virt-viewer     No habilita la consola gráfica (virt-viewer). La consola de
                       texto (virsh console) sigue funcionando.
  --limpiar            Si ya existen los dominios o discos que el script va a
                       crear, los elimina (solo esos; nada más), previa
                       confirmación. Si construye una imagen base GlusterFS, los
                       elimina cuando la nueva está lista
  --si                 Da por contestadas que sí las confirmaciones de --limpiar,
                       $OPCION_EXAMEN, --eliminar y --eliminar-todo. Sin terminal
                       (p.ej. desde otro script) son obligatorias: sin --si no se
                       elimina nada.
  --red NOMBRE         Red virtual a usar (por defecto se busca ${USUARIO}-red)
  --prefijo PREFIJO    Sustituye a tu usuario en los nombres: dominio PREFIJO-MAQUINA
                       y, en ese caso, también los discos (PREFIJO-MAQUINA.qcow2)
  --disco NOMBRE       Nombre del disco principal (por defecto MAQUINA.qcow2)
  --tam TAMAÑO         Tamaño del disco principal (por defecto ${TAM_DISCO_DEFECTO}, o el de la
                       imagen de partida si es mayor: ubuntu-base tiene 64G)
  --ram MB             Memoria (por defecto ${RAM_MB_DEFECTO}; en el clúster, ${CLUSTER_RAM_MB} por nodo)
  --vcpus N            vCPUs (por defecto ${VCPUS_DEFECTO}; en el clúster, ${CLUSTER_VCPUS} por nodo)
  --ssh-pass CONTRASEÑA
                       Da esa contraseña a 'administrador' y permite entrar por SSH
                       escribiéndola (sin --ssh-pass, por SSH solo se entra con tu
                       clave pública). Solo caracteres ASCII. Mejor '--ssh-pass -':
                       te la pide por teclado y no la ven los demás usuarios del
                       servidor ni queda en el historial.
  --dry-run            Comprueba los datos y muestra lo que se haría, SIN crear nada
  --no-wait            No esperar a que cloud-init termine de configurar la máquina
                       (en el clúster solo afecta a los nodos: la base se espera siempre)
  -h, --help           Muestra esta ayuda

Ver y eliminar lo que ya tienes:
  --listar             Muestra tus máquinas (estado, IP, discos) y los discos del silo
                       que no usa ninguna. No lleva MAQUINA.
  --eliminar MAQUINA...
                       Elimina esas máquinas con sus discos y sus ficheros cloud-init,
                       previa confirmación. Nunca borra un disco que use otra máquina
                       ni una imagen de la que dependan otras copias.
  --eliminar-todo      Elimina todas tus máquinas (las ${USUARIO}-*) con sus discos y
                       ofrece borrar los discos del silo que queden sin máquina.
  --version            Muestra la versión del script
  --menu               Asistente con menús para hacer todo lo anterior (salvo
                       $OPCION_EXAMEN) sin tener que recordar las opciones. Es lo
                       que se abre al ejecutar el script sin argumentos desde una
                       terminal.

En todas las máquinas:
  - Usuario 'administrador' con tu clave pública ($PUBKEY_PATH) y
    sudo sin contraseña. Sin contraseña propia salvo que uses --ssh-pass.
    En las que salen de ubuntu-base (la base GlusterFS y sus nodos) se queda
    como en esa imagen: con la contraseña del boletín 1, que sudo pide; el
    script solo le añade tu clave pública.
  - Usuario 'root' con contraseña '${PASS_CONSOLA}', solo para la consola
    (virsh console o virt-viewer); por SSH no puede entrar. Con --no-root,
    sin contraseña.
  - Consola gráfica activa (virt-viewer), salvo con --no-virt-viewer.

Ejemplos (XXX es el tercer número de tu red virtual; lo ves en el resumen de --dry-run):
  $0 server1                                    # Ubuntu 24.04 con DHCP
  $0 --imagen debian12 server1 192.168.XXX.2    # SERVER1 del boletín 1 (Debian 12)
  $0 --extra-disks server1 192.168.XXX.2        # SERVER1 del boletín 2, epígrafe 2.1
  $0 --gluster-cluster                          # infraestructura del boletín 2, epígrafe 2.4
  $0 --glusterfs gluster-base                   # solo la imagen base GlusterFS
  $0 --gluster-cluster --base gluster-base.qcow2   # la infraestructura a partir de esa imagen
  $0 --dry-run --extra-disks server1 192.168.XXX.2 # solo comprobar
EOF
}

########################################
# Parseo de opciones
########################################
ARGS=()   # parámetros posicionales, los rellena parse_args
ORDEN_EJECUTADA=""   # la orden tal como se escribió, para proponer repetirla
parse_args() {
    ARGS=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --extra-disks)     EXTRA_DISKS=true; shift ;;
            --glusterfs)       GLUSTERFS=true;   shift ;;
            --gluster-cluster) CLUSTER=true;     shift ;;
            --examen-glusterfs) EXAMEN=true;     shift ;;
            --limpiar)         LIMPIAR=true;     shift ;;
            --dry-run)         DRY_RUN=true;     shift ;;
            --no-wait)         NO_WAIT=true;     shift ;;
            --no-root)         NO_ROOT=true;     shift ;;
            --no-virt-viewer)  NO_GRAFICOS=true; shift ;;
            --si)              SI=true;          shift ;;
            --listar)          LISTAR=true;        shift ;;
            --eliminar)        ELIMINAR=true;      shift ;;
            --eliminar-todo)   ELIMINAR_TODO=true; shift ;;
            --menu)            MENU=true;          shift ;;
            --version)
                echo "ci-provision.sh $VERSION"
                exit 0
                ;;
            --red|--disco|--base|--tam|--ram|--vcpus|--ssh-pass|--prefijo|--imagen|--discos-nodo|--ip-inicial)
                if [[ $# -lt 2 || "$2" == --* ]]; then
                    error 11 "Falta el valor de la opción $1. Escríbelo a continuación, separado por un espacio: $1 VALOR"
                fi
                if [[ -z "$2" ]]; then
                    error 11 "La opción $1 no admite un valor vacío."
                fi
                case "$1" in
                    --red)          RED_OPT="$2"   ;;
                    --disco)        DISCO_OPT="$2" ;;
                    --base)         BASE_OPT="$2"  ;;
                    --tam)          TAM_DISCO="$2"; TAM_EXPLICITO=true ;;
                    --imagen)       IMAGEN_OPT="$2" ;;
                    --discos-nodo)  DISCOS_NODO_OPT="$2" ;;
                    --ip-inicial)   IP_INICIAL_OPT="$2" ;;
                    --ram)          RAM_OPT="$2"   ;;
                    --vcpus)        VCPUS_OPT="$2" ;;
                    --ssh-pass)     SSH_PASS="$2"  ;;
                    --prefijo)      PREFIJO_OPT="$2" ;;
                esac
                shift 2
                ;;
            -h|--help)
                print_help
                exit 0
                ;;
            # Opciones de la versión anterior: se explica qué ha cambiado
            --enable-root)
                error 12 "La opción --enable-root ya no existe: root está habilitado por consola de forma predeterminada (contraseña ${PASS_CONSOLA}); usa --no-root si no lo quieres."
                ;;
            --virt-viewer)
                error 12 "La opción --virt-viewer ya no existe: la consola gráfica está activa de forma predeterminada; usa --no-virt-viewer si no la quieres."
                ;;
            --user-pass)
                error 12 "La opción --user-pass ha sido sustituida por --ssh-pass CONTRASEÑA (o '--ssh-pass -' para escribirla por teclado).
Sin ella, 'administrador' no tiene contraseña y por SSH se entra con tu clave; por consola entra root (contraseña ${PASS_CONSOLA})."
                ;;
            --)
                shift
                ARGS+=("$@")
                break
                ;;
            --*=*)
                error 12 "La opción '${1%%=*}' se escribe con un espacio, no con '=': ${1%%=*} ${1#*=}"
                ;;
            -*)
                error 12 "Opción desconocida '$1'. Consulta la ayuda con -h."
                ;;
            *)
                ARGS+=("$1")
                shift
                ;;
        esac
    done

    # --ssh-pass -: la contraseña se pide por teclado, para que no quede en el
    # historial ni la vean otros usuarios del servidor en 'ps'. El asistente,
    # que ya la ha pedido, la pasa por el entorno (que solo puede leer el
    # propio usuario) en lugar de en la línea de órdenes.
    # Con --examen-glusterfs no se pide: --ssh-pass no se admite (aplicar_examen)
    if [[ "$SSH_PASS" == "-" ]] && ! $EXAMEN; then
        if [[ -n "${CI_PROVISION_SSH_PASS:-}" ]]; then
            SSH_PASS="$CI_PROVISION_SSH_PASS"
            unset CI_PROVISION_SSH_PASS
        elif [[ ! -t 0 ]]; then
            error 11 "Con '--ssh-pass -' la contraseña se pide por teclado, y aquí no hay terminal."
        else
            read -r -s -p "Contraseña para administrador: " SSH_PASS || SSH_PASS=""
            echo
            if [[ -z "$SSH_PASS" ]]; then
                error 11 "La contraseña no puede estar vacía."
            fi
        fi
    fi
}

# Número entero positivo escrito en decimal, sin que los ceros a la izquierda
# lo conviertan en octal (bash leería 08 como un error y 010 como 8).
# Imprime el número normalizado; devuelve 1 si no es un número.
decimal() {   # TEXTO
    [[ "$1" =~ ^[0-9]+$ ]] || return 1
    printf '%s' "$(( 10#$1 ))"
}

# Comprobaciones de las opciones ya leídas: modos, parámetros y valores
validar_opciones() {
    if $EXAMEN; then
        aplicar_examen
    fi
    validar_modos
    if $CLUSTER; then
        validar_cluster
    elif ! $LISTAR && ! $ELIMINAR && ! $ELIMINAR_TODO && ! $MENU; then
        validar_maquina
    fi
    validar_valores
    validar_entorno_numerico
}

# --examen-glusterfs: --limpiar --gluster-cluster con todos los discos por
# nodo. No admite nada que cambie el estado de partida del control (salvo los
# recursos, la red, los nombres y el acceso de root).
aplicar_examen() {
    local par
    local -a sobran=()
    for par in "--listar:$LISTAR" "--eliminar:$ELIMINAR" "--eliminar-todo:$ELIMINAR_TODO" "--menu:$MENU" \
               "--gluster-cluster:$CLUSTER" "--discos-nodo:${DISCOS_NODO_OPT:+true}" "--glusterfs:$GLUSTERFS" \
               "--extra-disks:$EXTRA_DISKS" "--base:${BASE_OPT:+true}" "--imagen:${IMAGEN_OPT:+true}" \
               "--disco:${DISCO_OPT:+true}" "--tam:$TAM_EXPLICITO" "--ssh-pass:${SSH_PASS:+true}" \
               "--no-wait:$NO_WAIT"; do
        if [[ "${par#*:}" == true ]]; then
            sobran+=( "${par%%:*}" )
        fi
    done
    if (( ${#sobran[@]} > 0 )); then
        local lista
        printf -v lista '%s, ' "${sobran[@]}"
        error 10 "$OPCION_EXAMEN no se combina con ${lista%, }.
Ya hace lo de --limpiar --gluster-cluster --discos-nodo ${#UNIDADES_POSIBLES_NODO[@]}. Solo admite --si, --prefijo,
--ip-inicial, --red, --ram, --vcpus, --no-root, --no-virt-viewer y --dry-run (y --limpiar, que sobra)."
    fi
    if (( ${#ARGS[@]} > 0 )); then
        error 10 "Con $OPCION_EXAMEN no se indica MAQUINA ni IP (sobra: '${ARGS[*]}'): crea ${CLUSTER_NODOS[*]}.
Las IPs van de la .${CLUSTER_IP_INICIAL} en adelante (cámbialo con --ip-inicial N)."
    fi
    CLUSTER=true
    LIMPIAR=true
    DISCOS_NODO_OPT="${#UNIDADES_POSIBLES_NODO[@]}"
}

# La opción, con lo que se indicó al lanzarla y cambia lo que se crea. Como
# elimina sin escribir --limpiar, sin el prefijo iría contra las otras máquinas
# del alumno. No lleva --ip-inicial: lo añade quien propone otra.
orden_examen() {
    printf '%s' "$0 ${PREFIJO_OPT:+--prefijo $PREFIJO_OPT }${RED_OPT:+--red $RED_OPT }${RAM_OPT:+--ram $RAM_OPT }${VCPUS_OPT:+--vcpus $VCPUS_OPT }"
    if $NO_ROOT; then printf '%s' "--no-root "; fi
    if $NO_GRAFICOS; then printf '%s' "--no-virt-viewer "; fi
    printf '%s' "$OPCION_EXAMEN"
}

# Modos: --gluster-cluster, --listar, --eliminar, --eliminar-todo, --menu
validar_modos() {
    local modos=0 m
    for m in $CLUSTER $LISTAR $ELIMINAR $ELIMINAR_TODO $MENU; do
        if [[ "$m" == true ]]; then modos=$(( modos + 1 )); fi
    done
    if (( modos > 1 )); then
        error 10 "--gluster-cluster, --listar, --eliminar, --eliminar-todo y --menu son modos distintos: usa solo uno."
    fi
    if $LISTAR || $ELIMINAR || $ELIMINAR_TODO || $MENU; then
        if $EXTRA_DISKS || $GLUSTERFS || $LIMPIAR || $NO_WAIT || $NO_ROOT || $NO_GRAFICOS || $TAM_EXPLICITO || \
           [[ -n "$RED_OPT$DISCO_OPT$BASE_OPT$RAM_OPT$VCPUS_OPT$SSH_PASS$IMAGEN_OPT$DISCOS_NODO_OPT$IP_INICIAL_OPT" ]]; then
            error 10 "Con --listar, --eliminar, --eliminar-todo y --menu solo se admiten --prefijo, --dry-run y --si."
        fi
        if $ELIMINAR; then
            if (( ${#ARGS[@]} == 0 )); then
                error 10 "Falta el nombre de la máquina a eliminar: $0 --eliminar MAQUINA [MAQUINA...]
(p.ej. $0 --eliminar server1). Para ver las que tienes: $0 --listar"
            fi
            NOMBRES=( "${ARGS[@]}" )
            for m in "${NOMBRES[@]}"; do
                validar_nombre_corto "$m"
            done
        elif (( ${#ARGS[@]} > 0 )); then
            error 10 "--listar, --eliminar-todo y --menu no llevan MAQUINA (sobra: '${ARGS[*]}')."
        fi
    fi

    if $GLUSTERFS && $NO_WAIT; then
        error 10 "--no-wait no se puede combinar con --glusterfs: la base hay que apagarla
cuando cloud-init termine, así que es imprescindible esperar."
    fi
    if [[ -n "$DISCOS_NODO_OPT" ]] && ! $CLUSTER; then
        error 10 "--discos-nodo solo se aplica a --gluster-cluster. En una máquina suelta, usa --extra-disks."
    fi
    if [[ -n "$IP_INICIAL_OPT" ]] && ! $CLUSTER; then
        error 10 "--ip-inicial solo se aplica a --gluster-cluster. En una máquina suelta, indica la IP después del nombre."
    fi
}

# Nombre corto de una máquina: válido como hostname y sin el usuario (o el
# prefijo) delante, que lo antepone el script: 'usuario-server1' daría
# 'usuario-usuario-server1', que nadie quiere
validar_nombre_corto() {   # NOMBRE
    local m="$1" pref="${PREFIJO_OPT:-$USUARIO}"
    if ! [[ "$m" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ ]] || (( ${#m} > 63 )); then
        error 20 "El nombre de máquina '$m' no es válido.
Solo letras, números y guiones, empezando por letra o número (p.ej. server1, gluster-base)."
    fi
    if [[ "${m,,}" == "${pref,,}-"* ]]; then
        error 20 "El nombre de máquina '$m' ya empieza por '$pref-': el dominio sería '${pref}-${m}'.
Indica solo el nombre corto (p.ej. '${m#"${m%%-*}-"}'); '$pref-' lo antepone el script."
    fi
}

validar_cluster() {
    if (( ${#ARGS[@]} > 0 )); then
        error 10 "Con --gluster-cluster no se indica MAQUINA ni IP: los nombres (${CLUSTER_BASE}, ${CLUSTER_NODOS[*]}) son fijos
y las IPs van de la .${CLUSTER_IP_INICIAL} en adelante (cámbialo con --ip-inicial N)."
    fi
    if [[ -n "$DISCO_OPT" ]]; then
        error 10 "La opción --disco no se aplica a --gluster-cluster: los discos se llaman como los nodos."
    fi
    if $GLUSTERFS || $EXTRA_DISKS; then
        error 10 "--gluster-cluster ya construye la imagen base y los discos de cada nodo:
no se combina con --glusterfs ni con --extra-disks."
    fi
    if [[ -n "$IP_INICIAL_OPT" ]]; then
        local n
        if ! n="$(decimal "$IP_INICIAL_OPT")" || (( n < 2 || n > 250 )); then
            error 13 "La IP inicial '$IP_INICIAL_OPT' no es válida: indica el último número de la IP del primer nodo (de 2 a 250)."
        fi
        CLUSTER_IP_INICIAL="$n"
    fi
}

validar_maquina() {
    if (( ${#ARGS[@]} == 0 )); then
        error 10 "Falta el nombre de la máquina.
Uso: $0 [opciones] MAQUINA [IP]      (p.ej. $0 server1)
Consulta la ayuda con -h. En el servidor de la asignatura también puedes
ejecutarlo sin argumentos desde una terminal: se abre un asistente con menús."
    fi
    if (( ${#ARGS[@]} > 2 )); then
        error 10 "Sobran parámetros: '${ARGS[*]}'.
Parece la sintaxis de la versión anterior. Ahora solo se indica el nombre corto
de la máquina y, opcionalmente, la IP; el disco y la red se deducen de tu usuario:
  $0 [opciones] MAQUINA [IP]      (p.ej. $0 --extra-disks server1 192.168.XXX.2)
Consulta la ayuda con -h."
    fi
    MAQUINA="${ARGS[0]}"
    IP="${ARGS[1]:-}"
    validar_nombre_corto "$MAQUINA"

    if $GLUSTERFS && $EXTRA_DISKS; then
        error 10 "--extra-disks no se combina con --glusterfs: la imagen base es un solo disco,
que es lo único que queda al terminar. Los discos extra se crean al hacer las copias
(p.ej. --gluster-cluster, o --extra-disks --base ${MAQUINA}.qcow2 server1)."
    fi
    if $GLUSTERFS && [[ -n "$IP" ]]; then
        error 10 "Con --glusterfs no se indica IP: la máquina es provisional (se elimina al terminar)
y la IP la reciben las copias que hagas de ${MAQUINA}.qcow2."
    fi
}

# Valores de las opciones: recursos, tamaños, nombres, imagen, discos por nodo
validar_valores() {
    local n

    if $CLUSTER; then
        RAM_MB="${RAM_OPT:-$CLUSTER_RAM_MB}"
        VCPUS="${VCPUS_OPT:-$CLUSTER_VCPUS}"
    else
        RAM_MB="${RAM_OPT:-$RAM_MB_DEFECTO}"
        VCPUS="${VCPUS_OPT:-$VCPUS_DEFECTO}"
    fi
    if ! n="$(decimal "$RAM_MB")" || (( n < RAM_MB_MINIMO )); then
        error 13 "La memoria RAM '$RAM_MB' no es válida. Debe ser un número de MB igual o mayor que ${RAM_MB_MINIMO}."
    fi
    RAM_MB="$n"
    if ! n="$(decimal "$VCPUS")" || (( n < 1 )); then
        error 13 "El número de vCPUs '$VCPUS' no es válido. Debe ser un número igual o mayor que 1."
    fi
    VCPUS="$n"

    TAM_DISCO="${TAM_DISCO^^}"
    if ! [[ "$TAM_DISCO" =~ ^[0-9]+[MGT]$ ]] || (( 10#${TAM_DISCO%?} == 0 )); then
        error 15 "El tamaño de disco '$TAM_DISCO' no es válido. Indícalo como 40G, 20G, 512M..."
    fi
    TAM_DISCO="$(( 10#${TAM_DISCO%?} ))${TAM_DISCO: -1}"

    if [[ -n "$RED_OPT" ]] && ! [[ "$RED_OPT" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
        error 40 "El nombre de red '$RED_OPT' no es válido. Consulta tus redes con: virsh net-list --all"
    fi

    if [[ -n "$DISCO_OPT" ]] && ! [[ "$DISCO_OPT" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
        error 16 "El nombre de disco '$DISCO_OPT' no es válido. Indica solo el nombre del fichero (sin rutas), p.ej. server1.qcow2."
    fi

    if [[ -n "$BASE_OPT" ]] && ! [[ "$BASE_OPT" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
        error 16 "El nombre de imagen '$BASE_OPT' (--base) no es válido. Indica solo el nombre del fichero del silo (sin rutas), p.ej. gluster-base.qcow2."
    fi
    elegir_imagen

    n="${DISCOS_NODO_OPT:-$DISCOS_NODO_DEFECTO}"
    if ! n="$(decimal "$n")" || (( n < ${#CLUSTER_MONTAJES[@]} || n > ${#UNIDADES_POSIBLES_NODO[@]} )); then
        error 13 "El número de discos por nodo '$DISCOS_NODO_OPT' no es válido. Debe estar entre ${#CLUSTER_MONTAJES[@]} (los que se montan
en ${CLUSTER_MONTAJES[*]}) y ${#UNIDADES_POSIBLES_NODO[@]} (vdb..vdh, como crea-entorno.sh)."
    fi
    UNIDADES_CLUSTER=( "${UNIDADES_POSIBLES_NODO[@]:0:$n}" )

    if [[ -n "$PREFIJO_OPT" ]] && ! [[ "$PREFIJO_OPT" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ ]]; then
        error 20 "El prefijo '$PREFIJO_OPT' no es válido. Solo letras, números y guiones, p.ej. demo."
    fi

    # La contraseña se teclea en la consola de la máquina virtual, cuyo teclado
    # no tiene por qué corresponderse con el del alumno. El manual ya advierte
    # de no usar tildes ni caracteres del alfabeto español.
    if [[ -n "$SSH_PASS" ]] && grep -q '[^ -~]' <<< "$SSH_PASS"; then
        error 14 "La contraseña contiene caracteres no ASCII (tildes, ñ, etc.).
No podrías teclearla en la consola de la máquina virtual.
Usa solo letras sin tilde, números y signos básicos."
    fi
}

# Los tiempos de espera que se pueden ajustar desde el entorno
validar_entorno_numerico() {
    local v n
    for v in WAIT_TIMEOUT WAIT_TIMEOUT_BASE POLL_SECS GRACE_SECS SHUTDOWN_TIMEOUT; do
        if ! n="$(decimal "${!v}")" || { [[ "$v" == POLL_SECS ]] && (( n < 1 )); }; then
            error 13 "La variable de entorno CI_PROVISION_$v ('${!v}') no es válida: debe ser un número de segundos."
        fi
        printf -v "$v" '%s' "$n"
    done
}

# Nombres que salen de las opciones (dominio, hostname, disco principal)
calcular_derivados() {
    # Sin --prefijo: dominio USUARIO-MAQUINA y ficheros MAQUINA.qcow2, como en el
    # boletín. Con él, el prefijo va también en los ficheros, para que dos juegos
    # de máquinas convivan en el mismo silo sin pisarse.
    PREFIJO_DOMINIO="${PREFIJO_OPT:-$USUARIO}"
    PREFIJO_FICHERO="${PREFIJO_OPT:+${PREFIJO_OPT}-}"
    if ! $CLUSTER; then
        VM_NAME="${PREFIJO_DOMINIO}-${MAQUINA}"
        HOST_NAME="$MAQUINA"
        DISCO_MAIN="${SILO_DIR}/${DISCO_OPT:-$(disco_de "$MAQUINA")}"
    fi
}

# Nombre del disco principal de una máquina en el silo: MAQUINA.qcow2, o
# PREFIJO-MAQUINA.qcow2 con --prefijo (solo el nombre, sin ruta)
disco_de() {   # MAQUINA
    printf '%s%s.qcow2' "$PREFIJO_FICHERO" "$1"
}

########################################
# Aviso de known_hosts
#
# El DHCP reutiliza direcciones, así que es habitual que la IP de una máquina
# nueva ya figure en known_hosts con la clave de una máquina anterior. El
# resultado es el aviso alarmante del apartado B.2 del manual. Aquí solo se
# avisa y se da el comando: no se toca el known_hosts del usuario.
########################################
avisar_known_hosts() {
    local kh="$HOME/.ssh/known_hosts"
    local ip avisado=false

    if [[ ! -f "$kh" ]] || ! command -v ssh-keygen >/dev/null 2>&1; then
        return 0
    fi

    for ip in "$@"; do
        [[ -z "$ip" ]] && continue
        if ssh-keygen -F "$ip" -f "$kh" >/dev/null 2>&1; then
            if ! $avisado; then
                echo
                echo "AVISO: estas IPs ya figuran en tu known_hosts con la clave de otra máquina."
                echo "       Al conectar por SSH verás un aviso de seguridad. Para resolverlo:"
                avisado=true
            fi
            echo "         ssh-keygen -f \"$kh\" -R \"$ip\""
        fi
    done
}

########################################
# Construcción del comando virt-install
#   construir_comando NOMBRE RAM VCPUS DISCO_PRINCIPAL [DISCOS_EXTRA...]
# Usa los ficheros cloud-init generados justo antes (USER_DATA, META_DATA,
# NETWORK_DATA). Los discos se conectan en el orden dado: el primero es vda.
########################################
construir_comando() {
    local nombre="$1" ram="$2" vcpus="$3"
    shift 3
    local disco

    VIRT_INSTALL_CMD=(
        virt-install
        --quiet
        --name "$nombre"
        --ram "$ram"
        --vcpus "$vcpus"
        --import
    )

    # detect_zeroes=unmap: los bloques de ceros que escribe la máquina no ocupan
    # sitio en el servidor (un dd de una unidad, un pvmove o un RAID escriben
    # sobre todo ceros). discard=unmap: lo que la máquina descarta (fstrim,
    # lvremove) se devuelve al servidor.
    for disco in "$@"; do
        VIRT_INSTALL_CMD+=( --disk "path=${disco},format=qcow2,bus=virtio,discard=unmap,detect_zeroes=unmap" )
    done

    VIRT_INSTALL_CMD+=(
        --os-variant "$OS_VARIANT"
        --network "network=$NET_NAME"
        --cloud-init "user-data=$USER_DATA,meta-data=$META_DATA${NETWORK_DATA:+,network-config=$NETWORK_DATA}"
    )

    if $NO_GRAFICOS; then
        VIRT_INSTALL_CMD+=( --graphics none )
    else
        VIRT_INSTALL_CMD+=( --graphics spice )
    fi

    VIRT_INSTALL_CMD+=( --noautoconsole )
}

# Muestra el comando de forma legible, una opción por línea
imprimir_comando() {
    local i=1 n=${#VIRT_INSTALL_CMD[@]} arg siguiente

    printf '  virt-install \\\n'
    while (( i < n )); do
        arg="${VIRT_INSTALL_CMD[$i]}"
        siguiente="${VIRT_INSTALL_CMD[$(( i + 1 ))]:-}"

        if [[ "$arg" == --* && -n "$siguiente" && "$siguiente" != --* ]]; then
            printf '    %s %s' "$arg" "$siguiente"
            i=$(( i + 2 ))
        else
            printf '    %s' "$arg"
            i=$(( i + 1 ))
        fi

        if (( i < n )); then printf ' \\\n'; else printf '\n'; fi
    done
}

# Ejecuta virt-install y registra el dominio para poder deshacerlo
crear_dominio() {
    local nombre="$1"
    # Se registra ANTES de lanzarlo: si virt-install define el dominio y luego
    # falla (o llega un Ctrl+C), el rollback tiene que eliminarlo. Salvo si ya
    # existe: lo ha definido otra ejecución, y virt-install fallará por el nombre.
    if ! virsh dominfo "$nombre" >/dev/null 2>&1; then
        DOMINIOS_CREADOS+=( "$nombre" )
    fi
    "${VIRT_INSTALL_CMD[@]}"
}

# En --dry-run, si la imagen base no está en el silo
avisar_imagen_falta() {
    local compartida
    if $BASE_IMG_FALTA; then
        compartida="$(imagen_compartida)"
        if [[ -n "$compartida" ]]; then
            echo "    Imagen  : $(basename "$BASE_IMG") no está en el silo; se copiará de $compartida"
        else
            echo "    Imagen  : $(basename "$BASE_IMG") no está en el silo; se descargará de"
            echo "              $BASE_IMG_URL"
        fi
    fi
}

servidor_fqdn() {
    local h
    h="$(hostname 2>/dev/null || echo SERVIDOR)"
    if [[ "$h" != *.* ]]; then
        h="${h}.lsi.us.es"
    fi
    printf '%s' "$h"
}

########################################
# Resumen final de una máquina suelta
########################################
# Líneas de "Acceso" del resumen, iguales para una máquina suelta y para el clúster
bloque_acceso() {   # DOMINIO IP_PARA_SSH
    local vm="$1" ip="$2"
    printf '  %-42s %s\n' "ssh administrador@$ip" "con tu clave pública"
    if [[ -n "$SSH_PASS" ]]; then
        printf '  %-42s %s\n' "" "(o con la contraseña: $SSH_PASS)"
    elif [[ "$IMAGEN" == ubuntu-base ]]; then
        printf '  %-42s %s\n' "" "(o con la contraseña de ubuntu-base del boletín 1; sudo la pide)"
    fi
    if $NO_ROOT && [[ -z "$SSH_PASS" && "$IMAGEN" == ubuntu-base ]]; then
        printf '  %-42s %s\n' "virsh console $vm" "administrador, con la contraseña de ubuntu-base"
    elif $NO_ROOT && [[ -z "$SSH_PASS" ]]; then
        printf '  %-42s %s\n' "virsh console $vm" "(con --no-root y sin --ssh-pass nadie entra por consola: usa SSH)"
    elif $NO_ROOT; then
        printf '  %-42s %s\n' "virsh console $vm" "administrador, contraseña: $SSH_PASS"
    else
        printf '  %-42s %s\n' "virsh console $vm" "root, contraseña: $PASS_CONSOLA"
    fi
    if ! $NO_GRAFICOS; then
        echo "  virt-viewer --connect qemu+ssh://${USUARIO}@$(servidor_fqdn)/system $vm"
    fi
    if [[ "$IMAGEN" == ubuntu-base && -z "$SSH_PASS" ]]; then
        echo
        echo "AVISO: 'administrador' conserva la contraseña de ubuntu-base, que es la misma para toda"
        echo "       la clase, y entra por SSH con ella (y con sudo). Cualquier usuario del servidor"
        echo "       podría entrar en esta máquina. Cámbiala dentro con: passwd"
    fi
}

print_summary() {
    local vm_ip="${IPS_DETECTADAS[$VM_NAME]:-${IP_VISTA[$VM_NAME]:-}}"
    local ip_mostrar

    if [[ -n "$IP" && -n "$vm_ip" && "$vm_ip" != "$IP" ]]; then
        ip_mostrar="$IP (fija)  AVISO: la máquina ha respondido en $vm_ip; la configuración de red no se ha aplicado"
    elif [[ -n "$IP" ]]; then
        ip_mostrar="$IP (fija)"
    elif [[ -n "$vm_ip" ]]; then
        ip_mostrar="$vm_ip (DHCP)"
    else
        ip_mostrar="(DHCP; consúltala con: virsh domifaddr $VM_NAME --source agent)"
    fi

    echo "-------------------------------------------"
    echo "Máquina      : $VM_NAME  (hostname: $HOST_NAME)"
    echo "Sistema      : $(descripcion_imagen "$IMAGEN")"
    echo "Disco        : $DISCO_MAIN ($TAM_DISCO, copia COW de $(basename "$BASE_IMG"))"
    echo "Red          : $NET_NAME"
    echo "IP           : $ip_mostrar"
    echo "RAM / vCPUs  : ${RAM_MB} MB / ${VCPUS}"

    if $EXTRA_DISKS; then
        echo "Discos extra : ${UNIDADES_EXTRA[0]}..${UNIDADES_EXTRA[-1]} (${#UNIDADES_EXTRA[@]} × ${TAM_DISCO_EXTRA}), ver: virsh domblklist $VM_NAME"
    else
        echo "Discos extra : NO"
    fi

    if $GLUSTERFS; then
        echo "GlusterFS    : glusterfs-server instalado, glusterd habilitado, machine-id reseteado"
    else
        echo "GlusterFS    : NO"
    fi

    echo
    echo "Acceso:"
    bloque_acceso "$VM_NAME" "${vm_ip:-${IP:-IP}}"
    echo
    echo "Para eliminarla con sus discos:  $0 ${PREFIJO_OPT:+--prefijo $PREFIJO_OPT }--eliminar $MAQUINA"
    echo "-------------------------------------------"
}

########################################
# Resumen final de una base GlusterFS (--glusterfs)
########################################
print_summary_base() {
    echo "-------------------------------------------"
    echo "Imagen base GlusterFS lista"
    echo
    echo "Disco        : $DISCO_MAIN ($TAM_DISCO, $(origen_disco_principal "$BASE_IMG"))"
    echo "Contenido    : $(descripcion_imagen "$IMAGEN") con glusterfs-server instalado (y las"
    echo "               herramientas para formatear en xfs), glusterd habilitado, zona horaria"
    echo "               Europe/Madrid y machine-id vacío"
    echo "Dominio      : $VM_NAME se ha eliminado; solo queda el disco"
    echo
    echo "Úsalo como respaldo de las copias COW de tus nodos. Con el script:"
    echo "  $0 ${PREFIJO_OPT:+--prefijo $PREFIJO_OPT }--gluster-cluster --base $(basename "$DISCO_MAIN")"
    echo "  $0 ${PREFIJO_OPT:+--prefijo $PREFIJO_OPT }--extra-disks --base $(basename "$DISCO_MAIN") server1 192.168.XXX.10"
    echo "O a mano, desde el silo:"
    echo "  cd $SILO_DIR && qemu-img create -f qcow2 -b $(basename "$DISCO_MAIN") -F qcow2 server1.qcow2 $TAM_DISCO"
    echo
    echo "IMPORTANTE: no borres ni modifiques $(basename "$DISCO_MAIN") mientras existan copias de él."
    if [[ -z "$DISCO_OPT" ]]; then
        echo "Cuando ya no lo necesites:  $0 ${PREFIJO_OPT:+--prefijo $PREFIJO_OPT }--eliminar $MAQUINA"
    fi
    echo "-------------------------------------------"
}

########################################
# Una máquina suelta
########################################
# Qué va a crear esta ejecución (dominios y ficheros). Se calcula antes de la
# validación que cuesta tiempo (la descarga de la imagen), para avisar de un
# conflicto cuanto antes.
EXTRAS=()
calcular_objetivos() {
    local disco
    if $CLUSTER; then
        objetivos_cluster
        return 0
    fi
    EXTRAS=()
    if $EXTRA_DISKS; then
        while IFS= read -r disco; do EXTRAS+=( "$disco" ); done < <(discos_extra "$MAQUINA" "${UNIDADES_EXTRA[@]}")
        for disco in "${EXTRAS[@]}"; do
            if [[ "$disco" == "$DISCO_MAIN" ]]; then
                error 16 "El nombre de disco '$(basename "$DISCO_MAIN")' coincide con uno de los discos extra que se crearían.
Elige otro nombre para el disco principal."
            fi
        done
    fi
    OBJ_DOMINIOS=( "$VM_NAME" )
    OBJ_FICHEROS=( "$DISCO_MAIN" ${EXTRAS[@]+"${EXTRAS[@]}"} )
    if $GLUSTERFS; then
        # El de una construcción anterior que no llegó a terminar
        OBJ_FICHEROS+=( "$(disco_provisional "$DISCO_MAIN")" )
    fi
}

# Crea una máquina: reserva sus discos, escribe los ficheros cloud-init, crea
# los discos y el dominio, y lo registra todo para el rollback. Lo usan la máquina suelta, la base GlusterFS y cada nodo del clúster.
#   crear_maquina DOMINIO HOSTNAME IP MODO DISCO IMAGEN_DE_PARTIDA [DISCO_EXTRA...]
crear_maquina() {
    local vm="$1" host="$2" ip="$3" modo="$4" disco="$5" base="$6"
    shift 6
    local -a extras=( "$@" )
    local d

    # Los discos, lo primero: si otra ejecución los está creando a la vez, se
    # para aquí, sin tocar sus ficheros cloud-init (generar_cloudinit los rehace)
    reservar_disco "$disco"
    for d in ${extras[@]+"${extras[@]}"}; do
        reservar_disco "$d"
    done
    generar_cloudinit "$vm" "$host" "$ip" "$modo"
    construir_comando "$vm" "$RAM_MB" "$VCPUS" "$disco" ${extras[@]+"${extras[@]}"}

    echo "→ Creando el disco $(basename "$disco") ($(origen_disco_principal "$base"), $TAM_DISCO)…"
    crear_disco_principal "$disco" "$base" "$TAM_DISCO"
    if (( ${#extras[@]} > 0 )); then
        echo "→ Creando ${#extras[@]} discos extra de $TAM_DISCO_EXTRA ($(basename "${extras[0]}") … $(basename "${extras[-1]}"))…"
        for d in "${extras[@]}"; do
            crear_disco_vacio "$d" "$TAM_DISCO_EXTRA"
        done
    fi

    echo "→ Creando la máquina '$vm' con cloud-init…"
    crear_dominio "$vm"
    if [[ -n "$ip" ]]; then
        IP_ESPERADA[$vm]="$ip"
    fi
}

# Plan de --dry-run de una máquina suelta: genera los ficheros (en el
# directorio .dry-run) y enseña lo que se haría
mostrar_plan_maquina() {
    local modo="normal" disco
    if $GLUSTERFS; then
        modo="gluster"
    fi
    generar_cloudinit "$VM_NAME" "$HOST_NAME" "$IP" "$modo"
    construir_comando "$VM_NAME" "$RAM_MB" "$VCPUS" "$DISCO_MAIN" ${EXTRAS[@]+"${EXTRAS[@]}"}

    echo "→ MODO SIMULACIÓN (--dry-run): no se creará ninguna máquina."
    echo
    echo "✔ Validaciones superadas."
    echo "    Usuario : $USUARIO"
    if [[ -n "$PREFIJO_OPT" ]]; then
        echo "    Prefijo : $PREFIJO_OPT (sustituye al usuario en los dominios y en los discos)"
    fi
    echo "    Máquina : $VM_NAME  (hostname: $HOST_NAME)"
    echo "    Sistema : $(descripcion_imagen "$IMAGEN"); variante $OS_VARIANT"
    echo "    Red     : $NET_NAME (pasarela $NET_GATEWAY, prefijo /$NET_PREFIX)"
    if [[ -n "$IP" ]]; then
        echo "    IP      : $IP, disponible para asignación fija"
    else
        echo "    IP      : por DHCP"
    fi
    echo "    Recursos: ${RAM_MB} MB y ${VCPUS} vCPU"
    avisar_imagen_falta
    echo
    echo "✔ Ficheros cloud-init generados en $WORKDIR/"
    echo
    echo "Discos que se crearían en $SILO_DIR:"
    echo "    $(basename "$DISCO_MAIN")  ($(origen_disco_principal "$BASE_IMG"), $TAM_DISCO)"
    for disco in ${EXTRAS[@]+"${EXTRAS[@]}"}; do
        echo "    $(basename "$disco")  ($TAM_DISCO_EXTRA)"
    done
    echo
    echo "Comando que se ejecutaría:"
    echo
    imprimir_comando
    echo
    if $GLUSTERFS; then
        echo "Al terminar cloud-init, la máquina se apagaría y se eliminaría el dominio,"
        echo "dejando solo $(basename "$DISCO_MAIN") como imagen base."
        echo
    else
        echo "Al terminar cloud-init, se expulsaría su medio y la máquina se apagaría y se"
        echo "volvería a arrancar, para que se ejecute con su configuración definitiva."
        echo
    fi
    echo "No se ha creado ni modificado ninguna máquina, disco ni red."
}

ejecutar_maquina() {
    # Conflictos con lo que ya exista (y --limpiar, si se pidió)
    comprobar_conflictos

    if $DRY_RUN; then
        mostrar_plan_maquina
        return 0
    fi

    # Base GlusterFS: se construye, se apaga y se elimina el dominio
    if $GLUSTERFS; then
        crear_base_gluster "$VM_NAME" "$HOST_NAME" "$DISCO_MAIN"
        CREACION_COMPLETA=true
        print_summary_base
        return 0
    fi

    crear_maquina "$VM_NAME" "$HOST_NAME" "$IP" normal "$DISCO_MAIN" "$BASE_IMG" ${EXTRAS[@]+"${EXTRAS[@]}"}
    CREACION_COMPLETA=true
    echo "✔ Máquina creada y arrancada."
    echo "-------------------------------------------"

    if $NO_WAIT; then
        echo "Omitiendo la espera (--no-wait activo)."
        echo "NOTA: la máquina sigue configurándose por dentro. No se expulsa el medio de"
        echo "      cloud-init ni se reinicia en frío."
        aviso_on_reboot "$VM_NAME"
    else
        # Solo se expulsa el medio de cloud-init, y se reinicia, si consta que
        # la máquina ya terminó de configurarse: antes interrumpiría a cloud-init.
        if esperar_maquinas "$WAIT_TIMEOUT" "$VM_NAME"; then
            eject_cloudinit_media "$VM_NAME"
            reiniciar_en_frio "$VM_NAME"
        else
            aviso_on_reboot "$VM_NAME"
        fi
    fi

    print_summary
    avisar_known_hosts "${IP:-${IPS_DETECTADAS[$VM_NAME]:-}}"
}

########################################
# MAIN
########################################
main() {
    # Sin argumentos y desde una terminal: el asistente con menús
    if (( $# == 0 )) && [[ -t 0 && -t 1 ]] && command -v whiptail >/dev/null 2>&1; then
        set -- --menu
    fi

    ORDEN_EJECUTADA="$0${*:+ $*}"
    parse_args "$@"
    validar_opciones
    calcular_derivados
    validar_entorno

    if $MENU; then
        if ! command -v whiptail >/dev/null 2>&1; then
            error 38 "El asistente (--menu) necesita el programa 'whiptail', que no está en este equipo
(en los servidores de la asignatura sí está). Usa las opciones de la línea de comandos: $0 -h"
        fi
        asistente
    elif $LISTAR; then
        listar_maquinas
    elif $ELIMINAR; then
        eliminar_maquinas "${NOMBRES[@]}"
    elif $ELIMINAR_TODO; then
        eliminar_todo
    elif $CLUSTER; then
        ejecutar_cluster
    else
        ejecutar_maquina
    fi
}

main "$@"
