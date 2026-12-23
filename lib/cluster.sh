########################################
# Infraestructura GlusterFS completa (boletín 2, epígrafe 2.4)
#
# Dos fases, las mismas que describe el boletín, pero todo con cloud-init:
#
#   Fase 1  Base gluster-base.qcow2: por defecto, una copia COW de la imagen
#           cloud de Ubuntu (la misma que SERVER1); con --imagen ubuntu-base,
#           una copia de ubuntu-base.qcow2, como en la construcción manual
#           (apartado 2.4 b). Se arranca con glusterfs-server
#           instalado, glusterd habilitado y el machine-id vacío; se espera a
#           que termine, se apaga y se elimina su dominio conservando el disco.
#   Fase 2  Cada nodo es una copia COW de ese disco con sus discos extra
#           conectados desde el primer arranque. Un instance-id nuevo hace
#           que cloud-init lo personalice: IP fija, /etc/hosts, discos xfs
#           montados. Los nodos arrancan en paralelo y se espera a todos.
#
# Frente a crea-entorno.sh no hace falta virt-customize (el error 'supermin'
# desaparece), ni virt-format, ni xmllint; cada nodo tiene sus propias claves
# SSH de host, y las IPs se validan contra el DHCP real.
########################################

# Quita un dominio del registro de creados (cuando se elimina a propósito)
quitar_dominio_creado() {
    quitar_de_lista DOMINIOS_CREADOS "$1"
}

# Discos extra de un nodo
discos_extra_nodo() {
    discos_extra "$1" "${UNIDADES_CLUSTER[@]}"
}

# Disco de la imagen base del clúster: la que se construye en la fase 1 o,
# con --base, una que ya existe en el silo
disco_base_cluster() {
    if [[ -n "$BASE_OPT" ]]; then
        echo "${SILO_DIR}/${BASE_OPT}"
    else
        echo "${SILO_DIR}/$(disco_de "$CLUSTER_BASE")"
    fi
}

# "vdb, vdc y vdd en xfs, montados en /gluster1 /gluster2 /gluster3"
texto_discos_montados() {
    local n=${#CLUSTER_MONTAJES[@]}
    local -a u=( "${UNIDADES_CLUSTER[@]:0:$n}" )
    printf '%s y %s en xfs, montados en %s' "$(IFS=,; echo "${u[*]:0:n-1}" | sed 's/,/, /g')" "${u[-1]}" "${CLUSTER_MONTAJES[*]}"
}

# "; vde..vdh sin formatear" (nada si solo están los que se montan)
texto_discos_sin_formatear() {
    local n=${#CLUSTER_MONTAJES[@]}
    if (( ${#UNIDADES_CLUSTER[@]} == n + 1 )); then
        printf '; %s sin formatear' "${UNIDADES_CLUSTER[$n]}"
    elif (( ${#UNIDADES_CLUSTER[@]} > n + 1 )); then
        printf '; %s..%s sin formatear' "${UNIDADES_CLUSTER[$n]}" "${UNIDADES_CLUSTER[-1]}"
    fi
}

# Rellena OBJ_DOMINIOS y OBJ_FICHEROS con todo lo que crea el clúster
objetivos_cluster() {
    local host d
    OBJ_DOMINIOS=()
    OBJ_FICHEROS=()
    if [[ -z "$BASE_OPT" ]]; then
        OBJ_DOMINIOS+=( "${PREFIJO_DOMINIO}-${CLUSTER_BASE}" )
        OBJ_FICHEROS+=( "${SILO_DIR}/$(disco_de "$CLUSTER_BASE")" )
        # El de una construcción anterior que no llegó a terminar
        OBJ_FICHEROS+=( "$(disco_provisional "${SILO_DIR}/$(disco_de "$CLUSTER_BASE")")" )
    fi
    for host in "${CLUSTER_NODOS[@]}"; do
        OBJ_DOMINIOS+=( "${PREFIJO_DOMINIO}-${host}" )
        OBJ_FICHEROS+=( "${SILO_DIR}/$(disco_de "$host")" )
        while IFS= read -r d; do
            OBJ_FICHEROS+=( "$d" )
        done < <(discos_extra_nodo "$host")
    done
}

########################################
# Base GlusterFS: crea la máquina, espera a que cloud-init termine, la apaga
# y elimina el dominio. Queda solo el disco, listo para hacer copias COW.
# Es lo que describen los apartados 2.4 a) y b) del boletín 2, y lo usan
# tanto --glusterfs como la fase 1 de --gluster-cluster.
# Si ya hay una base con ese nombre (--limpiar la eliminará cuando esta esté
# lista), se construye en un disco provisional; con ella lista, se elimina lo
# que --limpiar dejó para ese momento y el disco pasa a su nombre.
#   crear_base_gluster DOMINIO HOSTNAME DISCO
########################################
crear_base_gluster() {
    local vm="$1" host="$2" disco="$3"
    # Lo decide lo que --limpiar dejó para después, no si el disco existe ahora:
    # todo lo que está en esa lista se elimina con la base lista, y la nueva no
    # puede llamarse igual que algo de ella
    local nueva="$disco"
    if en_lista "$disco" ${LUEGO_FICHEROS[@]+"${LUEGO_FICHEROS[@]}"}; then
        nueva="$(disco_provisional "$disco")"
    fi

    crear_maquina "$vm" "$host" "" gluster "$nueva" "$BASE_IMG"

    # Para una base no vale "se da por terminada": si no se puede consultar
    # cloud-init, se sigue esperando hasta agotar el tiempo
    local lista=true acceso
    EXIGIR_ESTADO_CI=true
    esperar_maquinas "$WAIT_TIMEOUT_BASE" "$vm" || lista=false
    EXIGIR_ESTADO_CI=false
    if ! $lista; then
        error 70 "No se ha podido confirmar que cloud-init haya terminado en '$vm' en ${WAIT_TIMEOUT_BASE}s.
Sin esa confirmación no puede servir de base.
$(consejo_carga)"
    fi

    if [[ "${ESTADO_CI[$vm]}" != "done" ]]; then
        # Se conserva la máquina para poder examinarla
        CREACION_COMPLETA=true
        local repetir="repite el comando añadiendo --limpiar"
        if $EXAMEN; then
            repetir="repite el comando"
        fi
        if $NO_ROOT; then
            acceso="ssh administrador@${IPS_DETECTADAS[$vm]:-IP}    (con tu clave)"
        else
            acceso="virsh console $vm    (root, contraseña ${PASS_CONSOLA})"
        fi
        error 71 "cloud-init ha terminado con errores en '$vm' (probablemente al instalar
glusterfs-server). Las copias heredarían el problema, así que se detiene aquí.
La máquina se conserva para que puedas examinarla:
  $acceso
  y dentro: cloud-init status --long
Cuando termines, ${repetir}, o elimínala tú:
  virsh destroy $vm; $(orden_undefine "$vm"); rm $nueva"
    fi

    echo "→ Apagando '$vm'…"
    if ! apagar_maquina "$vm"; then
        error 70 "La máquina '$vm' no se ha apagado en ${SHUTDOWN_TIMEOUT}s.
Se deshace lo creado en esta ejecución.
$(consejo_carga)
Si el dominio siguiera ahí: virsh destroy $vm; $(orden_undefine "$vm")"
    fi

    # El dominio sobra: el disco se queda como respaldo de las copias
    undefine_dominio "$vm" >/dev/null
    quitar_dominio_creado "$vm"
    # A partir de aquí la base ya vale: si falla lo siguiente (también al
    # eliminar lo anterior), se conserva
    quitar_disco_creado "$nueva"
    BASE_CONSERVADA="$nueva"

    # Con la base lista, lo que había antes (--limpiar) ya se puede eliminar
    if (( ${#LUEGO_DOMINIOS[@]} + ${#LUEGO_FICHEROS[@]} > 0 )); then
        comprobar_luego "$nueva"
        echo "→ Base lista; se elimina lo que había antes:"
        eliminar_elementos LUEGO_DOMINIOS LUEGO_FICHEROS ELIMINADOS_ANTES
    fi
    if [[ "$nueva" != "$disco" ]]; then
        # mv -n no pisa un disco que haya creado otra ejecución entretanto
        if [[ -e "$disco" ]] || ! mv -n "$nueva" "$disco" || [[ -e "$nueva" ]]; then
            error 21 "El disco $disco ya existe: lo ha creado otra orden mientras se ejecutaba esta.
No se ha tocado. La imagen base nueva se conserva como $nueva.
Compruébalo con: $0 ${PREFIJO_OPT:+--prefijo $PREFIJO_OPT }--listar"
        fi
        BASE_CONSERVADA="$disco"
    fi
    echo "✔ Base lista: $(basename "$disco") (el dominio '$vm' se ha eliminado; el disco se conserva)."
}

mostrar_plan_cluster() {
    local base_vm="${PREFIJO_DOMINIO}-${CLUSTER_BASE}"
    local base_disco i host vm d comando_primero=""
    local -a extras=()
    base_disco="$(disco_base_cluster)"

    echo "→ MODO SIMULACIÓN (--dry-run): no se creará nada."
    echo
    echo "✔ Validaciones superadas."
    echo "    Usuario : $USUARIO"
    if [[ -n "$PREFIJO_OPT" ]]; then
        echo "    Prefijo : $PREFIJO_OPT (sustituye al usuario en los dominios y en los discos)"
    fi
    echo "    Red     : $NET_NAME (pasarela $NET_GATEWAY, prefijo /$NET_PREFIX)"
    echo "    Nodos   :"
    for i in "${!CLUSTER_NODOS[@]}"; do
        echo "      ${PREFIJO_DOMINIO}-${CLUSTER_NODOS[$i]}  →  ${CLUSTER_IPS[$i]}"
    done
    echo "    Sistema : $(descripcion_imagen "$IMAGEN"); variante $OS_VARIANT"
    echo "    Recursos: ${RAM_MB} MB y ${VCPUS} vCPU por máquina"
    avisar_imagen_falta
    echo

    if [[ -n "$BASE_OPT" ]]; then
        echo "Fase 1: se omite. Los nodos partirán de la imagen que ya existe: $(basename "$base_disco")"
    else
        echo "Fase 1: base GlusterFS"
        echo "    Máquina $base_vm con disco $(basename "$base_disco") ($(origen_disco_principal "$BASE_IMG"), $TAM_DISCO)."
        echo "    Instala glusterfs-server (y las herramientas para formatear en xfs), habilita glusterd, vacía el machine-id."
        echo "    Al terminar se apaga y se elimina el dominio; el disco se conserva como respaldo."
        generar_cloudinit "$base_vm" "$CLUSTER_BASE" "" gluster
        construir_comando "$base_vm" "$RAM_MB" "$VCPUS" "$base_disco"
        echo "    Ficheros cloud-init en $WORKDIR/"
        echo "    Comando:"
        imprimir_comando | sed 's/^/    /'
    fi
    echo

    echo "Fase 2: ${#CLUSTER_NODOS[@]} nodos, cada uno con ${#UNIDADES_CLUSTER[@]} discos extra de ${TAM_DISCO_EXTRA}"
    echo "    $(texto_discos_montados)$(texto_discos_sin_formatear)."
    if $EXAMEN; then
        echo "    ${NODO_PODMAN}, además, instala Podman al crearse (apt install ${PAQUETE_PODMAN})."
    fi
    for i in "${!CLUSTER_NODOS[@]}"; do
        host="${CLUSTER_NODOS[$i]}"
        vm="${PREFIJO_DOMINIO}-${host}"
        generar_cloudinit "$vm" "$host" "${CLUSTER_IPS[$i]}" nodo
        echo "    $vm: disco $(disco_de "$host") (COW de $(basename "$base_disco")), IP ${CLUSTER_IPS[$i]}, cloud-init en $WORKDIR/"
        if (( i == 0 )); then
            extras=()
            while IFS= read -r d; do extras+=( "$d" ); done < <(discos_extra_nodo "$host")
            construir_comando "$vm" "$RAM_MB" "$VCPUS" "${SILO_DIR}/$(disco_de "$host")" "${extras[@]}"
            comando_primero="$(imprimir_comando)"
        fi
    done
    echo
    echo "    Comando del primer nodo (los demás son iguales, con su nombre, IP y discos):"
    sed 's/^/    /' <<< "$comando_primero"
    echo
    echo "Al terminar cloud-init en los nodos, se expulsaría su medio y se apagarían y se"
    echo "volverían a arrancar, para que se ejecuten con su configuración definitiva."
    if $EXAMEN; then
        echo "Después se apagarían y se tomaría de cada uno la instantánea ${INSTANTANEA_INICIAL}; se"
        echo "quedarían apagados."
    fi
    echo
    echo "No se ha creado ni modificado ninguna máquina, disco ni red."
}

########################################
# --examen-glusterfs: lo que añade al resumen del clúster
########################################

# Por qué no tiene la instantánea cada nodo que no pasó por
# apagar_con_instantanea (espera agotada, no volvió a responder, no se pudo
# reiniciar...). Lo que importa es cómo ha quedado: encendido o apagado.
anotar_sin_instantanea() {   # DOMINIO...
    local vm estado
    for vm in "$@"; do
        if en_lista "$vm" ${CON_INSTANTANEA[@]+"${CON_INSTANTANEA[@]}"} || [[ -n "${NOTA_ENTREGA[$vm]:-}" ]]; then
            continue
        fi
        estado="$(virsh domstate "$vm" 2>/dev/null || true)"
        if [[ "$estado" == "shut off" ]]; then
            NOTA_ENTREGA[$vm]="apagada y sin la instantánea ${INSTANTANEA_INICIAL}"
        else
            NOTA_ENTREGA[$vm]="encendida y sin la instantánea ${INSTANTANEA_INICIAL}"
        fi
    done
}

# ¿Tiene la instantánea un nodo en el que cloud-init informó de errores? La
# instantánea guarda el nodo tal como quedó: revertirla no lo arregla.
instantanea_con_errores() {   # DOMINIO
    en_lista "$1" ${CON_INSTANTANEA[@]+"${CON_INSTANTANEA[@]}"} && [[ "${ESTADO_CI[$1]:-}" == "error" ]]
}

# Lo que se dice de un nodo en el resumen: nada si todo ha ido bien
nota_nodo() {   # DOMINIO
    if ! $EXAMEN; then
        return 0
    fi
    if instantanea_con_errores "$1"; then
        printf '  OJO: %s' "cloud-init informó de errores, y la instantánea lo guarda así"
    elif ! en_lista "$1" ${CON_INSTANTANEA[@]+"${CON_INSTANTANEA[@]}"}; then
        printf '  OJO: %s' "${NOTA_ENTREGA[$1]:-sin la instantánea ${INSTANTANEA_INICIAL}}"
    fi
}

# La línea del resumen sobre Podman. Solo se da por instalado si consta que
# cloud-init terminó bien en ese nodo (si falla apt, informa de errores; si no
# se pudo consultar o no terminó a tiempo, no consta).
linea_podman() {
    local vm="${PREFIJO_DOMINIO}-${NODO_PODMAN}"
    if [[ "${ESTADO_CI[$vm]:-}" == "done" ]]; then
        echo "Podman       : instalado en ${NODO_PODMAN}"
    else
        echo "Podman       : en ${NODO_PODMAN}, sin confirmar (no consta que cloud-init haya terminado"
        echo "               bien en él); compruébalo dentro con: podman --version"
    fi
}

# Cómo quedan los nodos, cómo arrancarlos y cómo volver a dejarlos como recién
# creados
resumen_entrega_examen() {
    local host errores=0
    local -a con=()
    for host in "${CLUSTER_NODOS[@]}"; do
        if en_lista "${PREFIJO_DOMINIO}-${host}" ${CON_INSTANTANEA[@]+"${CON_INSTANTANEA[@]}"}; then
            con+=( "$host" )
        fi
        if instantanea_con_errores "${PREFIJO_DOMINIO}-${host}"; then
            errores=$(( errores + 1 ))
        fi
    done
    if (( ${#con[@]} == ${#CLUSTER_NODOS[@]} && errores > 0 )); then
        echo "Estado       : apagados, cada uno con la instantánea ${INSTANTANEA_INICIAL}; en ${errores} de ellos,"
        echo "               cloud-init informó de errores (mira su nota)"
    elif (( ${#con[@]} == ${#CLUSTER_NODOS[@]} )); then
        echo "Estado       : apagados, cada uno con la instantánea ${INSTANTANEA_INICIAL} (recién creado)"
    elif (( ${#con[@]} > 0 )); then
        echo "Estado       : ${#con[@]} de los ${#CLUSTER_NODOS[@]} nodos, apagados y con la instantánea ${INSTANTANEA_INICIAL}; los"
        echo "               demás, sin ella (mira su nota)"
    else
        echo "Estado       : ningún nodo tiene la instantánea ${INSTANTANEA_INICIAL} (mira la nota de cada uno)"
    fi
    echo
    echo "Para arrancarlos:"
    echo "  for n in ${CLUSTER_NODOS[*]}; do virsh start ${PREFIJO_DOMINIO}-\$n; done"
    if (( ${#con[@]} > 0 )); then
        echo
        echo "Para volver a dejarlos como recién creados, sin construirlos de nuevo (se pierde"
        echo "lo que hayas hecho en ellos; si están encendidos, se apagan), y después"
        echo "arrancarlos como arriba:"
        echo "  for n in ${con[*]}; do virsh snapshot-revert ${PREFIJO_DOMINIO}-\$n ${INSTANTANEA_INICIAL}; done"
    fi
    if (( ${#con[@]} < ${#CLUSTER_NODOS[@]} )); then
        echo
        echo "Para tenerla en todos, lo más seguro es repetir la orden (elimina los ${#CLUSTER_NODOS[@]} nodos"
        echo "y los vuelve a crear):"
        echo "  $ORDEN_EJECUTADA"
    elif (( errores > 0 )); then
        echo
        echo "Para tenerlos todos bien, lo más seguro es repetir la orden (elimina los ${#CLUSTER_NODOS[@]} nodos"
        echo "y los vuelve a crear):"
        echo "  $ORDEN_EJECUTADA"
    else
        return 0
    fi
    # Con el servidor muy cargado, repetirla enseguida puede acabar igual
    if [[ -n "$(carga_alta)" ]]; then
        echo "Hazlo cuando el servidor esté menos cargado."
    fi
}

print_summary_cluster() {
    local i host vm ip base_disco
    base_disco="$(disco_base_cluster)"
    echo "-------------------------------------------"
    if $EXAMEN; then
        echo "Infraestructura GlusterFS creada (${OPCION_EXAMEN})"
    else
        echo "Infraestructura GlusterFS creada (boletín 2, epígrafe 2.4)"
    fi
    echo
    echo "Red          : $NET_NAME"
    echo "Nodos        :"
    for i in "${!CLUSTER_NODOS[@]}"; do
        host="${CLUSTER_NODOS[$i]}"
        vm="${PREFIJO_DOMINIO}-${host}"
        ip="${IPS_DETECTADAS[$vm]:-${CLUSTER_IPS[$i]}}"
        printf '  %-28s %-16s hostname %s%s\n' "$vm" "$ip" "$host" "$(nota_nodo "$vm")"
    done
    echo "RAM / vCPUs  : ${RAM_MB} MB / ${VCPUS} por nodo"
    echo "Sistema      : $(descripcion_imagen "$IMAGEN")"
    echo "Discos       : ${UNIDADES_CLUSTER[0]}..${UNIDADES_CLUSTER[-1]} (${#UNIDADES_CLUSTER[@]} × ${TAM_DISCO_EXTRA}) en cada nodo"
    echo "               $(texto_discos_montados)$(texto_discos_sin_formatear)"
    echo "GlusterFS    : glusterfs-server instalado y glusterd habilitado en todos"
    echo "/etc/hosts   : con los ${#CLUSTER_NODOS[@]} nombres, en todos"
    if $EXAMEN; then
        linea_podman
        resumen_entrega_examen
    fi
    echo
    echo "Acceso (igual en todos los nodos, con la IP de cada uno):"
    vm="${PREFIJO_DOMINIO}-${CLUSTER_NODOS[0]}"
    bloque_acceso "$vm" "${IPS_DETECTADAS[$vm]:-${CLUSTER_IPS[0]}}"
    echo
    echo "IMPORTANTE: no borres $base_disco."
    echo "            Los discos de los ${#CLUSTER_NODOS[@]} nodos dependen de él."
    echo
    # Con --base la imagen base no es de este clúster (puede haber otros
    # colgando de ella): solo se sugiere eliminar los nodos
    if [[ -n "$BASE_OPT" ]]; then
        echo "Para eliminar la infraestructura entera (nodos):"
        echo "  $0 ${PREFIJO_OPT:+--prefijo $PREFIJO_OPT }--eliminar ${CLUSTER_NODOS[*]}"
    else
        echo "Para eliminar la infraestructura entera (nodos e imagen base):"
        echo "  $0 ${PREFIJO_OPT:+--prefijo $PREFIJO_OPT }--eliminar ${CLUSTER_NODOS[*]} $CLUSTER_BASE"
    fi
    echo "-------------------------------------------"
}

ejecutar_cluster() {
    local base_vm="${PREFIJO_DOMINIO}-${CLUSTER_BASE}"
    local base_disco i host vm ip disco d
    local -a extras nodos_vm=()
    base_disco="$(disco_base_cluster)"

    comprobar_conflictos

    if $DRY_RUN; then
        mostrar_plan_cluster
        return 0
    fi

    ########################################
    # Fase 1: base
    ########################################
    if [[ -n "$BASE_OPT" ]]; then
        echo "═══ Fase 1 de 2: se omite; los nodos parten de $(basename "$base_disco") ═══"
    else
        echo "═══ Fase 1 de 2: base GlusterFS ($base_vm) ═══"
        crear_base_gluster "$base_vm" "$CLUSTER_BASE" "$base_disco"
    fi
    echo

    ########################################
    # Fase 2: nodos
    ########################################
    echo "═══ Fase 2 de 2: ${#CLUSTER_NODOS[@]} nodos ═══"
    for i in "${!CLUSTER_NODOS[@]}"; do
        host="${CLUSTER_NODOS[$i]}"
        vm="${PREFIJO_DOMINIO}-${host}"
        ip="${CLUSTER_IPS[$i]}"
        disco="${SILO_DIR}/$(disco_de "$host")"
        extras=()
        while IFS= read -r d; do extras+=( "$d" ); done < <(discos_extra_nodo "$host")

        echo "── $vm ($ip)"
        crear_maquina "$vm" "$host" "$ip" nodo "$disco" "$base_disco" "${extras[@]}"
        nodos_vm+=( "$vm" )
    done
    CREACION_COMPLETA=true
    echo "✔ Los ${#nodos_vm[@]} nodos están creados y arrancando."
    echo "-------------------------------------------"

    if $NO_WAIT; then
        echo "Omitiendo la espera (--no-wait activo)."
        echo "NOTA: los nodos siguen configurándose por dentro (discos xfs, /etc/hosts...)."
        echo "      No se expulsa el medio de cloud-init ni se reinician en frío."
        aviso_on_reboot "${nodos_vm[@]}"
    else
        local -a listos=() sin_terminar=()
        local limite="$WAIT_TIMEOUT"
        if $EXAMEN; then
            # Uno de los nodos instala Podman, y sin terminar se quedaría sin
            # su instantánea
            limite="$WAIT_TIMEOUT_BASE"
            # El nodo de Podman lo instala con apt: darlo por terminado sin
            # saberlo podría cortar la instalación con el reinicio en frío
            EXIGIR_ESTADO_CI_DE+=( "${PREFIJO_DOMINIO}-${NODO_PODMAN}" )
        fi
        esperar_maquinas "$limite" "${nodos_vm[@]}" || true
        for vm in "${nodos_vm[@]}"; do
            if [[ -n "${ESTADO_CI[$vm]:-}" ]]; then
                eject_cloudinit_media "$vm"
                listos+=( "$vm" )
            else
                sin_terminar+=( "$vm" )
            fi
        done
        if (( ${#listos[@]} > 0 )); then
            reiniciar_en_frio "${listos[@]}"
            if $EXAMEN; then
                apagar_con_instantanea ${REINICIADAS[@]+"${REINICIADAS[@]}"}
            fi
        fi
        if (( ${#sin_terminar[@]} > 0 )); then
            aviso_on_reboot "${sin_terminar[@]}"
        fi
        if $EXAMEN; then
            anotar_sin_instantanea "${nodos_vm[@]}"
        fi
    fi

    print_summary_cluster
    avisar_known_hosts "${CLUSTER_IPS[@]}"
}
