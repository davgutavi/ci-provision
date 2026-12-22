########################################
# Conflictos con lo que ya existe, y --limpiar
#
# El script siempre crea dominios y discos nuevos. Si alguno de los que va a
# crear ya existe, se detiene y lo dice; con --limpiar los elimina, pero solo
# exactamente esos: nunca otro dominio ni otro fichero del silo. Si la orden
# construye una imagen base GlusterFS, lo que no estorba para construirla se
# elimina cuando está lista (crear_base_gluster): si falla, se conserva.
#
# Aquí están también las comprobaciones que comparten --limpiar, --eliminar y
# --eliminar-todo para no borrar nunca lo que no se debe:
#   - un disco que use cualquier máquina del servidor que no se vaya a eliminar;
#   - una imagen de la que dependa (directa o indirectamente) una copia que se
#     conserva;
#   - las imágenes cloud de partida;
#   - un dominio cuyos discos no están en el silo (no lo ha creado el alumno
#     con este script, aunque su nombre lo parezca: p.ej. con --prefijo).
########################################

# Los rellena quien llama: qué dominios y qué ficheros va a crear (o eliminar)
OBJ_DOMINIOS=()
OBJ_FICHEROS=()

# ¿Está VALOR entre los demás argumentos?
en_lista() {   # VALOR [ELEMENTO...]
    local x="$1" e
    shift
    for e in "$@"; do
        if [[ "$e" == "$x" ]]; then return 0; fi
    done
    return 1
}

# Pregunta sí/no por teclado. Con --si se da por contestada que sí. Sin
# terminal y sin --si no se puede preguntar, y eliminar sin confirmación sería
# peligroso (p.ej. desde un ssh sin sesión): se detiene con el error 23.
confirmar() {   # PREGUNTA
    if $SI; then
        echo "$1 [s/N] s   (--si)"
        return 0
    fi
    if [[ ! -t 0 ]]; then
        error 23 "Hace falta confirmar («$1») y no hay terminal para preguntarte.
No se ha eliminado nada. Si de verdad quieres hacerlo sin preguntas (p.ej. desde
otro script), repite el comando añadiendo --si."
    fi
    local respuesta
    read -r -p "$1 [s/N] " respuesta || { respuesta=""; echo; }
    case "$respuesta" in
        s|S|si|sí|Si|Sí|SI|SÍ) return 0 ;;
        *) return 1 ;;
    esac
}

########################################
# Quién usa cada disco
########################################

# Dominios "vecinos": TODOS los del servidor que no son objetivo de esta
# ejecución. Cualquiera de ellos podría estar usando un fichero de este silo
# (una máquina hecha a mano con otro nombre, otro prefijo, otro usuario...).
# De cada uno se anotan sus discos, para saber quién usa cada fichero. Si
# libvirt no contesta, se para con el error 38: sin el mapa, cualquier disco
# parecería libre.
declare -A DISCO_USADO_POR=()   # fichero → dominio vecino que lo usa
cargar_dominios_vecinos() {
    local lista d f salida
    DISCO_USADO_POR=()
    if ! lista="$(virsh list --all --name 2>/dev/null)"; then
        error_libvirt "qué máquinas hay en el servidor" "Sin eso no se sabe qué discos están en uso." \
            virsh list --all --name
    fi
    while IFS= read -r d; do
        if [[ -z "$d" ]]; then continue; fi
        if en_lista "$d" ${OBJ_DOMINIOS[@]+"${OBJ_DOMINIOS[@]}"}; then continue; fi
        if ! salida="$(discos_de_libvirt "$d")"; then
            # Puede que la haya eliminado alguien entre las dos consultas: solo
            # se salta si ya no está en la lista (un fallo de libvirt no vale)
            if ! lista="$(virsh list --all --name 2>/dev/null)"; then
                error_libvirt "qué máquinas hay en el servidor" "Sin eso no se sabe qué discos están en uso." \
                    virsh list --all --name
            fi
            if ! grep -qxF -- "$d" <<< "$lista"; then continue; fi
            error_libvirt "qué discos usa la máquina '$d'" "Sin eso no se sabe si usa alguno de tus discos." \
                discos_de_libvirt_error "$d"
        fi
        while IFS= read -r f; do
            if [[ "$f" == /* && -z "${DISCO_USADO_POR[$f]:-}" ]]; then
                DISCO_USADO_POR[$f]="$d"
            fi
        done <<< "$salida"
    done <<< "$lista"
}

# Discos de una máquina según libvirt, uno por línea, con la ruta completa
# (puede tener espacios). Une las dos definiciones: un disco conectado en
# caliente sin --persistent solo está en la activa, y uno conectado con
# --config, solo en la guardada. Con "sin-cdrom", sin las unidades de CD-ROM
# (una ISO metida en la máquina no es uno de sus discos). Falla si libvirt no
# contesta a alguna de las dos consultas.
discos_de_libvirt() {   # DOMINIO [sin-cdrom]
    local activa guardada
    activa="$(virsh domblklist "$1" --details 2>/dev/null)" || return 1
    guardada="$(virsh domblklist "$1" --inactive --details 2>/dev/null)" || return 1
    # La tabla: "Type   Device   Target   Source"; la ruta es todo lo que sigue
    # a la tercera columna. Sin la cabecera ni las unidades vacías ("-"). El
    # espacio del final se quita por si virsh rellena la columna.
    printf '%s\n%s\n' "$activa" "$guardada" | awk -v sin_cdrom="${2:-}" '
        /^[ \t]*Type[ \t]+Device[ \t]+Target[ \t]+Source[ \t]*$/ || /^-+[ \t]*$/ { next }
        NF >= 4 {
            if (sin_cdrom == "sin-cdrom" && $2 == "cdrom") next
            s = $0
            sub(/^[ \t]*[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+/, "", s)
            sub(/[ \t]+$/, "", s)
            if (s != "-" && !(s in visto)) { visto[s] = 1; print s }
        }'
}

# Para el mensaje del error 38: el error de la consulta de discos que falla
discos_de_libvirt_error() {   # DOMINIO
    virsh domblklist "$1" --details >/dev/null && virsh domblklist "$1" --inactive --details >/dev/null
}

# Error 38 cuando una consulta a libvirt falla: con el error que da libvirt,
# para poder diagnosticarlo
error_libvirt() {   # QUE_SE_CONSULTA POR_QUE ORDEN...
    local que="$1" porque="$2" err
    shift 2
    err="$("$@" 2>&1 >/dev/null)" || true
    error 38 "No se ha podido consultar a libvirt $que.
$porque No se ha tocado nada.${err:+
Error de libvirt: ${err%%$'\n'*}}
Vuelve a intentarlo dentro de un momento; si sigue fallando, avisa a tu profesor."
}

# Elimina la definición de una máquina con todo lo que libvirt guarda de ella:
# sus instantáneas, su estado guardado (virsh managedsave) y sus puntos de
# control. Sin las dos últimas opciones, libvirt se niega a eliminarla.
undefine_dominio() {   # DOMINIO
    virsh undefine "$1" --snapshots-metadata --managed-save --checkpoints-metadata
}

# La misma orden, para escribirla en un mensaje
orden_undefine() {   # DOMINIO
    echo "virsh undefine $1 --snapshots-metadata --managed-save --checkpoints-metadata"
}

# ¿Usa este fichero como disco alguna máquina vecina? Devuelve su nombre.
dominio_que_usa_disco() {   # FICHERO
    local d="${DISCO_USADO_POR[$1]:-}"
    if [[ -z "$d" ]]; then return 1; fi
    echo "$d"
}

# ¿Es el dominio de este silo? Todos sus discos tienen que estar en el silo, y
# al menos uno. Los CD-ROM no cuentan (el de cloud-init que deja virt-install,
# o una ISO que haya metido el alumno). Un dominio con discos en otro sitio no
# lo ha creado el script para este alumno, aunque se llame como si lo fuera.
dominio_en_silo() {   # DOMINIO
    local salida f n=0
    salida="$(discos_de_libvirt "$1" sin-cdrom)" || return 1
    while IFS= read -r f; do
        if [[ "$f" == "$SILO_DIR"/* ]]; then
            n=$(( n + 1 ))
        elif [[ -n "$f" ]]; then
            return 1
        fi
    done <<< "$salida"
    (( n > 0 ))
}

########################################
# Quién depende de cada imagen
#
# Se lee una sola vez la imagen base de cada qcow2 del silo (con un qemu-img
# por fichero), y todo lo demás se calcula sobre ese mapa.
########################################
declare -A RESPALDO=()     # fichero del silo → ruta de su imagen base
declare -A ILEGIBLE=()     # fichero del silo que qemu-img no ha podido leer → su error
RESPALDOS_CARGADOS=false

cargar_respaldos() {
    if $RESPALDOS_CARGADOS; then return 0; fi
    local f b
    RESPALDO=()
    ILEGIBLE=()
    for f in "$SILO_DIR"/*.qcow2 "$SILO_DIR"/*.img; do
        [[ -f "$f" ]] || continue
        if b="$(leer_respaldo "$f")"; then
            RESPALDO[$f]="$b"
        elif [[ -f "$f" ]]; then
            # (si ya no existe, lo ha eliminado otra ejecución: no cuenta)
            RESPALDO[$f]=""
            b="$(qemu-img info -U "$f" 2>&1 >/dev/null)" || true
            ILEGIBLE[$f]="${b%%$'\n'*}"
        fi
    done
    if (( ${#ILEGIBLE[@]} > 0 )); then
        respaldos_desde_libvirt
    fi
    RESPALDOS_CARGADOS=true
}

# Mientras una máquina está encendida, libvirt se queda con sus discos (y con
# los permisos que tuvieran: si eran 0600, el alumno ya no puede leerlos). Pero
# libvirt sabe de qué es copia cada uno: en 'virsh dumpxml' de una máquina
# encendida, cada disco lleva su cadena (<source file> y, dentro de cada
# <backingStore>, la imagen de la que es copia). Con eso se completan los
# ilegibles. Si algo falla, se quedan como ilegibles (y filtrar_borrables para).
respaldos_desde_libvirt() {
    local lista d xml f b
    lista="$(virsh list --name 2>/dev/null)" || return 0
    while IFS= read -r d; do
        [[ -n "$d" ]] || continue
        xml="$(virsh dumpxml "$d" 2>/dev/null)" || continue
        while IFS=$'\t' read -r f b; do
            if [[ -n "$f" && -n "${ILEGIBLE[$f]+x}" ]]; then
                RESPALDO[$f]="$b"
                unset 'ILEGIBLE[$f]'
            fi
        done < <(cadenas_de_dumpxml <<< "$xml")
    done <<< "$lista"
}

# De un 'virsh dumpxml', "FICHERO<TAB>IMAGEN_BASE" por cada fichero de la cadena
# de cada disco. Que el último de la cadena no es copia de nada solo se sabe si
# libvirt la cierra con un <backingStore/> vacío: sin él (una máquina apagada,
# o que se apaga mientras se consulta, no da la cadena), el último no sale y
# sigue sin saberse de qué es copia. Lo que hay dentro de <mirror> (una copia
# de bloque en curso) no es de la cadena. Las rutas vienen escritas en XML
# (&amp; por &, &apos; por ', etc.).
cadenas_de_dumpxml() {
    awk '
        function texto(s) {
            gsub(/&lt;/, "<", s); gsub(/&gt;/, ">", s)
            gsub(/&quot;/, "\"", s); gsub(/&apos;/, "\047", s)
            gsub(/&amp;/, "\\&", s)
            return s
        }
        /<disk / { en = ($0 ~ /device=.disk./); n = 0; cerrada = 0; espejo = 0; next }
        /<\/disk>/ {
            for (i = 1; i < n; i++) printf "%s\t%s\n", c[i], c[i + 1]
            if (n > 0 && cerrada) printf "%s\t\n", c[n]
            en = 0; n = 0; next
        }
        !en { next }
        /<mirror[ >]/ { if ($0 !~ /\/>[[:space:]]*$/) espejo = 1; next }
        /<\/mirror>/ { espejo = 0; next }
        espejo { next }
        /<backingStore\/>/ { cerrada = 1; next }
        match($0, /<source file=.[^"\047]*/) {
            c[++n] = texto(substr($0, RSTART + 14, RLENGTH - 14))
        }
    '
}

# Imagen base de un fichero (ruta completa), o nada. Las rutas relativas son
# relativas al directorio del propio fichero, como las interpreta qemu. Falla
# si qemu-img no puede leer el fichero: entonces no se sabe de qué es copia.
leer_respaldo() {   # FICHERO
    local info b
    info="$(qemu-img info -U --output=json "$1" 2>/dev/null)" || return 1
    b="$(jq -r '."backing-filename" // empty' <<< "$info" 2>/dev/null)" || return 1
    if [[ -z "$b" ]]; then return 0; fi
    if [[ "$b" != /* ]]; then
        b="$(dirname "$1")/$b"
    fi
    printf '%s' "$b"
}

# Copias del silo cuya imagen base es este fichero, una por línea
copias_directas() {   # FICHERO
    local c
    cargar_respaldos
    for c in "${!RESPALDO[@]}"; do
        if [[ "${RESPALDO[$c]}" == "$1" ]]; then echo "$c"; fi
    done
}

# Decide cuáles de estos ficheros se pueden eliminar. Se conservan:
#   - las imágenes cloud de partida;
#   - los que use una máquina que no se va a eliminar;
#   - aquellos de los que dependa una copia que se conserva, aunque sea a
#     través de otra (si una copia se queda, se queda toda su cadena).
# Deja el resultado en BORRABLES y en CONSERVADOS ("nombre: motivo").
# Antes hay que llamar a cargar_dominios_vecinos.
# Si se va a borrar algo y se conserva un fichero cuya imagen base no se ha
# podido leer (podría ser copia de lo que se borra), para con el error 38.
# Quien solo quiere saber qué se conservaría, sin borrar, la llama con
# SOLO_CONSULTA=true delante.
BORRABLES=()
CONSERVADOS=()
filtrar_borrables() {   # FICHERO...
    local -A cand=()
    local f c otro cambio=true
    BORRABLES=()
    CONSERVADOS=()
    cargar_respaldos

    for f in "$@"; do
        if imagen_protegida "$f"; then
            CONSERVADOS+=( "$(basename "$f"): es una imagen cloud de partida (nunca se borra)" )
        elif otro="$(dominio_que_usa_disco "$f")"; then
            CONSERVADOS+=( "$(basename "$f"): lo usa la máquina '$otro'" )
        else
            cand[$f]=1
        fi
    done

    # Lo que se conserva por depender de ello una copia que se queda. Se repite
    # hasta que no cambia nada, para recorrer cadenas de cualquier longitud.
    while $cambio; do
        cambio=false
        for f in "${!cand[@]}"; do
            for c in "${!RESPALDO[@]}"; do
                if [[ "${RESPALDO[$c]}" == "$f" && -z "${cand[$c]:-}" ]]; then
                    unset 'cand[$f]'
                    CONSERVADOS+=( "$(basename "$f"): es la imagen base de $(basename "$c"), que se conserva" )
                    cambio=true
                    break
                fi
            done
        done
    done

    # Un fichero que se conserva y cuya imagen base no se ha podido leer podría
    # ser copia de alguno de los que se van a eliminar
    if ! ${SOLO_CONSULTA:-false} && (( ${#cand[@]} > 0 && ${#ILEGIBLE[@]} > 0 )); then
        for f in "${!ILEGIBLE[@]}"; do
            if [[ -z "${cand[$f]:-}" ]]; then
                error 38 "No se ha podido leer el disco '$f' (qemu-img info${ILEGIBLE[$f]:+: ${ILEGIBLE[$f]}}).
Sin eso no se sabe de qué imagen es copia, y podría serlo de alguna de las que
se iban a eliminar. No se ha eliminado nada.
Mira sus permisos con: ls -l $f
$(remedio_ilegible "$f")"
            fi
        done
    fi

    for f in "$@"; do
        if [[ -n "${cand[$f]:-}" ]]; then BORRABLES+=( "$f" ); fi
    done
}

# Cómo salir de un disco ilegible: si está dañado y es del alumno, eliminarlo
remedio_ilegible() {   # FICHERO
    local nombre
    nombre="$(basename "$1" .qcow2)"
    if [[ "$1" == *.nueva.qcow2 ]]; then
        # --eliminar no admite nombres con puntos
        printf '%s' "Es una imagen base que no llegó a su nombre definitivo. Si no la usas, elimínala con: rm $1
Si no sabes arreglarlo, avisa a tu profesor."
    elif [[ "$1" == *.qcow2 && "$(basename "$1")" == "${PREFIJO_FICHERO}"* && "$nombre" != *-vd? ]]; then
        printf '%s' "Si está dañado y no lo necesitas, elimínalo primero con:
  $0 ${PREFIJO_OPT:+--prefijo $PREFIJO_OPT }--eliminar ${nombre#"$PREFIJO_FICHERO"}
Si no sabes arreglarlo, avisa a tu profesor."
    else
        printf '%s' "Si no sabes arreglarlo, avisa a tu profesor."
    fi
}

########################################
# Conflictos con lo que el script va a crear
########################################

# Donde se construye una imagen base GlusterFS hasta que está lista
# (gluster-base.qcow2 → gluster-base.nueva.qcow2): mientras, la anterior y lo
# que sale de ella siguen como estaban
disco_provisional() {   # DISCO
    local dir="${1%/*}" nombre="${1##*/}"
    if [[ "$dir" == "$1" ]]; then dir="."; fi
    if [[ "$nombre" == ?*.* ]]; then
        echo "$dir/${nombre%.*}.nueva.${nombre##*.}"
    else
        echo "$dir/$nombre.nueva"
    fi
}

# "DOMINIO DISCO" de la imagen base GlusterFS que va a construir esta orden;
# falla si no construye ninguna
base_que_se_construye() {
    if $CLUSTER && [[ -z "$BASE_OPT" ]]; then
        echo "${PREFIJO_DOMINIO}-${CLUSTER_BASE} $(disco_base_cluster)"
    elif $GLUSTERFS; then
        echo "$VM_NAME $DISCO_MAIN"
    else
        return 1
    fi
}

# Elimina lo que ya ha aceptado eliminar comprobar_conflictos. Anota cada
# elemento en cuanto está eliminado (en ELIMINADOS_ANTES o RESTOS_ELIMINADOS) y
# lo quita de lo que queda para cuando la base esté lista (LUEGO_*): el deshacer
# dice qué se ha eliminado y qué sigue como estaba.
#   eliminar_elementos LISTA_DOMINIOS LISTA_FICHEROS LISTA_DONDE_SE_ANOTA
#   (las tres, por su nombre)
eliminar_elementos() {
    local -n _dominios="$1" _ficheros="$2" _anotados="$3"
    local -a ds=( ${_dominios[@]+"${_dominios[@]}"} ) fs=( ${_ficheros[@]+"${_ficheros[@]}"} )
    local d f
    for d in ${ds[@]+"${ds[@]}"}; do
        SIN_ELIMINAR="$d"
        SIN_ELIMINAR_EN="$3"
        virsh destroy "$d" >/dev/null 2>&1 || true
        if ! undefine_dominio "$d" >/dev/null; then
            error 21 "No se ha podido eliminar el dominio '$d'. Inténtalo a mano:
  virsh destroy $d; $(orden_undefine "$d")"
        fi
        SIN_ELIMINAR=""
        _anotados+=( "dominio $d" )
        quitar_de_lista LUEGO_DOMINIOS "$d"
        echo "  ✔ dominio $d eliminado"
    done
    for f in ${fs[@]+"${fs[@]}"}; do
        rm -f "$f"
        _anotados+=( "disco $f" )
        quitar_de_lista LUEGO_FICHEROS "$f"
        echo "  ✔ disco $f eliminado"
    done
}

# Antes de eliminar lo que se dejó para cuando la base estuviera lista, se
# vuelve a comprobar que se puede: han pasado minutos desde la confirmación.
# Si algo ya no se puede eliminar, no se elimina nada de ello. También se vuelve
# a leer de qué es copia cada disco: puede haber copias nuevas de la base.
# Una máquina que ya no existe (la ha eliminado el alumno) sale de la lista.
comprobar_luego() {   # DISCO_DE_LA_BASE_NUEVA
    local x msg lista
    local -a ajenas=()
    cargar_dominios_vecinos
    if ! lista="$(virsh list --all --name 2>/dev/null)"; then
        error_libvirt "qué máquinas hay en el servidor" "Sin eso no se sabe qué se puede eliminar." \
            virsh list --all --name
    fi
    for x in ${LUEGO_DOMINIOS[@]+"${LUEGO_DOMINIOS[@]}"}; do
        if ! grep -qxF -- "$x" <<< "$lista"; then
            quitar_de_lista LUEGO_DOMINIOS "$x"
        elif ! dominio_en_silo "$x"; then
            ajenas+=( "máquina $x: sus discos no están en tu silo, o no se ha podido comprobar" )
        fi
    done
    RESPALDOS_CARGADOS=false
    filtrar_borrables ${LUEGO_FICHEROS[@]+"${LUEGO_FICHEROS[@]}"}
    CONSERVADOS+=( ${ajenas[@]+"${ajenas[@]}"} )
    if (( ${#CONSERVADOS[@]} > 0 )); then
        msg="La imagen base nueva está lista, pero ya no se puede eliminar todo lo que había antes:"
        for x in "${CONSERVADOS[@]}"; do msg+=$'\n'"  $x"; done
        msg+=$'\n'"No se ha eliminado nada de ello: tus máquinas y tus discos siguen como estaban."
        msg+=$'\n'"La imagen base nueva se conserva como $1."
        msg+=$'\n'"Mira qué ha cambiado con: $0 ${PREFIJO_OPT:+--prefijo $PREFIJO_OPT }--listar"
        msg+=$'\n'"Cuando lo resuelvas, repite la orden."
        error 21 "$msg"
    fi
}

# Cómo seguir cuando de un disco que hay que eliminar dependen otros y no vale
# cambiar de nombre (con --examen-glusterfs son fijos). Suele pasar con los nodos del
# boletín hechos a mano: si sus discos se llaman de otra forma, --limpiar no
# los elimina y siguen dependiendo de la imagen base. --eliminar sí, porque
# borra los discos conectados.
remedio_copias() {
    local orden="$0 ${PREFIJO_OPT:+--prefijo $PREFIJO_OPT }"
    printf '%s' "Mira qué máquinas tienes y elimina antes, con sus discos, las que usan esos ficheros o sus copias:
  ${orden}--listar
  ${orden}--eliminar MAQUINA [MAQUINA...]
y después repite la orden. Si las creaste con otro --prefijo (o sin él), cámbialo en esas dos órdenes.
Si no sabes de qué máquina es algún disco, no lo borres: avisa a tu profesor."
}

comprobar_conflictos() {   # [solo-detectar]
    local modo="${1:-}"
    local -a dominios=() ficheros=()
    local d f

    for d in ${OBJ_DOMINIOS[@]+"${OBJ_DOMINIOS[@]}"}; do
        if virsh dominfo "$d" >/dev/null 2>&1; then
            # Un dominio que se llama como los que crea el script pero tiene
            # sus discos fuera del silo es de otra persona (o hecho a mano):
            # ni se elimina ni se aconseja eliminarlo
            if ! dominio_en_silo "$d"; then
                local remedio="Elige otro nombre de máquina, u otro --prefijo."
                if $EXAMEN; then
                    remedio="Si la hiciste tú a mano y no la necesitas, elimínala tú y repite la orden:
  virsh destroy $d; $(orden_undefine "$d")
Si no es tuya o no estás seguro, avisa a tu profesor."
                fi
                error 21 "Ya existe una máquina llamada '$d', pero sus discos no están en tu silo:
no la ha creado este script para ti (puede ser de otro usuario del servidor), así que no se toca.
$remedio"
            fi
            dominios+=( "$d" )
        fi
    done

    for f in ${OBJ_FICHEROS[@]+"${OBJ_FICHEROS[@]}"}; do
        if [[ -e "$f" ]]; then
            ficheros+=( "$f" )
        fi
    done

    if (( ${#dominios[@]} == 0 && ${#ficheros[@]} == 0 )); then
        return 0
    fi

    # Un fichero que ya existe puede ser el disco de otra máquina (hecha a mano
    # con otro nombre, o de otro prefijo) o el respaldo de otras copias.
    # Entonces ni se elimina ni se aconseja eliminarlo.
    if (( ${#ficheros[@]} > 0 )); then
        local msg x
        cargar_dominios_vecinos
        # Sin --limpiar no se va a borrar nada: solo se mira qué se conserva
        SOLO_CONSULTA="$(if $LIMPIAR; then echo false; else echo true; fi)" filtrar_borrables "${ficheros[@]}"
        if (( ${#CONSERVADOS[@]} > 0 )); then
            msg="Algunos de los discos que este script tendría que crear ya existen y no se pueden eliminar:"
            for x in "${CONSERVADOS[@]}"; do msg+=$'\n'"  $x"; done
            if $EXAMEN; then
                msg+=$'\n'"$(remedio_copias)"
            else
                msg+=$'\n'"Elige otro nombre de máquina (o de disco, con --disco), u otro --prefijo."
            fi
            error 21 "$msg"
        fi
    fi

    # En la pasada previa a la descarga solo se avisa; con --limpiar, la
    # eliminación se hace en la pasada definitiva
    if [[ "$modo" == solo-detectar ]] && $LIMPIAR; then
        return 0
    fi

    if ! $LIMPIAR; then
        local msg="Ya existen elementos que este script tendría que crear:"
        for d in ${dominios[@]+"${dominios[@]}"}; do msg+=$'\n'"  dominio  $d"; done
        for f in ${ficheros[@]+"${ficheros[@]}"}; do msg+=$'\n'"  disco    $f"; done
        msg+=$'\n\n'"El script siempre crea máquinas y discos nuevos. Tienes estas opciones:"
        msg+=$'\n'"  a) Eliminarlos tú:"
        for d in ${dominios[@]+"${dominios[@]}"}; do
            msg+=$'\n'"       virsh destroy $d; $(orden_undefine "$d")"
        done
        if (( ${#dominios[@]} > 0 )); then
            msg+=$'\n'"       (si la máquina ya está apagada, 'virsh destroy' dará un error; es normal)"
        fi
        for f in ${ficheros[@]+"${ficheros[@]}"}; do
            msg+=$'\n'"       rm $f"
        done
        msg+=$'\n'"  b) Repetir el comando añadiendo --limpiar, que elimina exactamente eso y nada más."
        if $CLUSTER && [[ -z "$BASE_OPT" ]] && en_lista "$(disco_base_cluster)" ${ficheros[@]+"${ficheros[@]}"}; then
            msg+=$'\n'"  c) Reutilizar la imagen base que ya tienes, sin volver a construirla:"
            msg+=$'\n'"       $0 ${PREFIJO_OPT:+--prefijo $PREFIJO_OPT }--gluster-cluster --base $(basename "$(disco_base_cluster)")"
            msg+=$'\n'"     (añade --limpiar si además existen los nodos)"
        fi
        error 21 "$msg"
    fi

    # Si la orden construye una imagen base, al empezar solo se elimina lo que
    # estorba para construirla (el dominio con su nombre y el disco
    # provisional, restos de una construcción anterior); lo demás, cuando esté
    # lista (crear_base_gluster): si no llega a estarlo, se conserva
    local -a ahora_d=() ahora_f=()
    local base="" base_d="" base_f=""
    LUEGO_DOMINIOS=()
    LUEGO_FICHEROS=()
    if base="$(base_que_se_construye)"; then
        base_d="${base%% *}"
        base_f="$(disco_provisional "${base#* }")"
    fi
    for d in ${dominios[@]+"${dominios[@]}"}; do
        # shellcheck disable=SC2034  # eliminar_elementos la recibe por su nombre
        if [[ -z "$base" || "$d" == "$base_d" ]]; then ahora_d+=( "$d" ); else LUEGO_DOMINIOS+=( "$d" ); fi
    done
    for f in ${ficheros[@]+"${ficheros[@]}"}; do
        if [[ -z "$base" || "$f" == "$base_f" ]]; then ahora_f+=( "$f" ); else LUEGO_FICHEROS+=( "$f" ); fi
    done

    # La máquina de la base se elimina al empezar. Si su disco tiene ya el nombre
    # definitivo, es una base que no se terminó: se elimina con ella, para que no
    # quede como si fuera una base buena. Salvo que haya copias suyas (la máquina
    # de una base en uso, que sigue definida): entonces espera, como lo demás.
    if [[ -n "$base" ]] && en_lista "$base_d" ${ahora_d[@]+"${ahora_d[@]}"} &&
       en_lista "${base#* }" ${LUEGO_FICHEROS[@]+"${LUEGO_FICHEROS[@]}"} &&
       grep -qxF -- "${base#* }" <<< "$(discos_de_libvirt "$base_d")"; then
        SOLO_CONSULTA=true filtrar_borrables "${base#* }"
        local dudoso=false
        for f in "${LUEGO_FICHEROS[@]}"; do
            # De un disco ilegible no se sabe si es copia suya
            if [[ "$f" != "${base#* }" && -n "${ILEGIBLE[$f]+x}" ]]; then dudoso=true; fi
        done
        if (( ${#BORRABLES[@]} > 0 )) && ! $dudoso; then
            ahora_f+=( "${base#* }" )
            quitar_de_lista LUEGO_FICHEROS "${base#* }"
        fi
    fi

    # Lo que se elimina al empezar no puede ser la imagen base de lo que se deja
    # para después (nodos hechos con --base a partir del disco provisional): si
    # la base nueva no llegara a estar lista, se quedarían sin ella. Tampoco si
    # algo de lo que se deja no se puede leer: podría ser copia suya. Los demás
    # ilegibles del silo ya los ha mirado la comprobación de arriba.
    if [[ -n "$base" ]] && (( ${#ahora_f[@]} > 0 )); then
        SOLO_CONSULTA=true filtrar_borrables "${ahora_f[@]}"
        for f in ${LUEGO_FICHEROS[@]+"${LUEGO_FICHEROS[@]}"}; do
            # (el disco de la base anterior no es copia del provisional)
            [[ "$f" != "${base#* }" ]] || continue
            if [[ -n "${ILEGIBLE[$f]+x}" ]]; then
                CONSERVADOS+=( "$(basename "$f"): no se puede leer, y podría ser copia de $(basename "$base_f")" )
            fi
        done
        if (( ${#CONSERVADOS[@]} > 0 )); then
            local msg="Para construir la imagen base hay que eliminar antes un disco del que dependen, o pueden depender, otros:"
            for x in "${CONSERVADOS[@]}"; do msg+=$'\n'"  $x"; done
            error 21 "$msg
No se ha eliminado nada: tus máquinas y tus discos siguen como estaban.
$(remedio_copias)"
        fi
    fi

    if $EXAMEN; then
        echo "$OPCION_EXAMEN: se van a eliminar estos elementos (y solo estos):"
    else
        echo "--limpiar: se van a eliminar estos elementos (y solo estos):"
    fi
    for d in ${dominios[@]+"${dominios[@]}"}; do echo "  dominio  $d"; done
    for f in ${ficheros[@]+"${ficheros[@]}"}; do echo "  disco    $f"; done
    if (( ${#LUEGO_DOMINIOS[@]} + ${#LUEGO_FICHEROS[@]} > 0 )); then
        echo "  (se eliminan cuando la base nueva esté lista: si no llega a estarlo, se conservan)"
        if (( ${#ahora_d[@]} + ${#ahora_f[@]} > 0 )); then
            local -a primero=( ${ahora_d[@]+"${ahora_d[@]}"} ${ahora_f[@]+"${ahora_f[@]##*/}"} )
            echo "  (menos estos, que se eliminan al empezar: ${primero[*]})"
        fi
    fi
    if $EXAMEN && (( ${#dominios[@]} > 0 )); then
        echo "OJO: se pierde todo lo que hayas hecho en esas máquinas (p.ej., el boletín 2)."
    fi

    if $DRY_RUN; then
        echo "  (--dry-run: no se elimina nada)"
        echo
        LUEGO_DOMINIOS=()
        LUEGO_FICHEROS=()
        return 0
    fi

    if ! confirmar "¿Eliminar estos elementos?"; then
        echo "Cancelado: no se ha eliminado nada."
        if $EXAMEN; then
            echo "No se ha creado nada: tus máquinas siguen como estaban."
        else
            echo "No se ha creado nada. Usa otro nombre de máquina (o --prefijo) para no pisar lo que ya tienes."
        fi
        SALIDA_CONTROLADA=true
        exit 0
    fi

    if [[ -n "$base" ]]; then
        eliminar_elementos ahora_d ahora_f RESTOS_ELIMINADOS
    else
        eliminar_elementos ahora_d ahora_f ELIMINADOS_ANTES
    fi
    echo
}
