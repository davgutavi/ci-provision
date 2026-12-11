########################################
# Creación de discos
#
# Todos los discos los crea el script, sobre un fichero que antes ha reservado
# (reservar_disco) y anotado en DISCOS_CREADOS, para que se eliminen si la
# ejecución falla a medias.
########################################

# Reserva el fichero de un disco: lo crea vacío solo si no existe ('set -C'
# abre con O_EXCL), así que dos ejecuciones a la vez nunca se quedan con el
# mismo, y el deshacer solo borra lo que ha reservado esta. Con los permisos
# que pondría qemu-img al crearlo (0644, menos lo que quite el umask): qemu-img
# y cp los conservan al escribir sobre él.
reservar_disco() {   # RUTA
    local mascara err
    mascara="$(printf '%04o' $(( 8#$(umask) | 8#022 )))"
    if ! err="$( ( umask "$mascara"; set -C; : > "$1" ) 2>&1 )"; then
        if [[ -e "$1" ]]; then
            error 21 "El disco '$1' acaba de aparecer: otra ejecución del script lo está creando a la vez.
No se ha tocado. Espera a que termine y comprueba lo que tienes con:
  $0 ${PREFIJO_OPT:+--prefijo $PREFIJO_OPT }--listar"
        fi
        # Otro fallo (permisos del silo, espacio): el del sistema, como lo
        # daría qemu-img
        echo "$err" >&2
        return 1
    fi
    DISCOS_CREADOS+=( "$1" )
}

# Copia COW de una imagen que está en el mismo directorio del silo.
# El respaldo se referencia con ruta relativa, como hace el manual, para que
# el silo se pueda mover sin romper la cadena.
#   crear_disco_cow RUTA IMAGEN_BASE TAMAÑO
crear_disco_cow() {
    local ruta="$1" base="$2" tam="$3"
    local dir
    dir="$(dirname "$ruta")"

    (
        cd "$dir" && \
        qemu-img create -f qcow2 -b "$(basename "$base")" -F qcow2 "$(basename "$ruta")" "$tam" >/dev/null
    )
}

# Copia completa de una imagen de fuera del silo (ubuntu-base, que está en un
# directorio compartido): una copia COW dependería de un fichero que no es del
# alumno y que puede cambiar. Si se pide un tamaño mayor, se amplía.
#   crear_disco_copia RUTA IMAGEN TAMAÑO
crear_disco_copia() {
    local ruta="$1" origen="$2" tam="$3" vs

    cp "$origen" "$ruta"
    chmod u+w "$ruta"

    vs="$(tam_virtual "$ruta")"
    if [[ "$vs" =~ ^[0-9]+$ ]] && (( $(tam_a_bytes "$tam") > vs )); then
        qemu-img resize -q "$ruta" "$tam"
    fi
}

# El disco principal de una máquina: copia COW de una imagen del silo, o copia
# completa si la imagen está fuera de él (ubuntu-base)
#   crear_disco_principal RUTA IMAGEN TAMAÑO
crear_disco_principal() {
    if [[ "$(dirname "$2")" == "$SILO_DIR" ]]; then
        crear_disco_cow "$@"
    else
        crear_disco_copia "$@"
    fi
}

# Cómo se hace el disco principal a partir de una imagen, para los mensajes
origen_disco_principal() {   # IMAGEN
    if [[ "$(dirname "$1")" == "$SILO_DIR" ]]; then
        echo "copia COW de $(basename "$1")"
    else
        echo "copia completa de $1"
    fi
}

# Disco vacío (sin respaldo)
#   crear_disco_vacio RUTA TAMAÑO
crear_disco_vacio() {
    local ruta="$1" tam="$2"

    qemu-img create -f qcow2 "$ruta" "$tam" >/dev/null
}

# Quita un fichero del registro de creados (cuando pasa a ser definitivo)
quitar_disco_creado() {
    quitar_de_lista DISCOS_CREADOS "$1"
}

# Quita VALOR del array cuyo nombre se indica (por referencia)
quitar_de_lista() {   # NOMBRE_ARRAY VALOR
    local -n lista_ref="$1"
    local quitar="$2" x
    local -a nuevos=()
    for x in ${lista_ref[@]+"${lista_ref[@]}"}; do
        if [[ "$x" != "$quitar" ]]; then
            nuevos+=( "$x" )
        fi
    done
    lista_ref=( ${nuevos[@]+"${nuevos[@]}"} )
}

# Rutas de los discos extra de una máquina, una por línea
#   discos_extra MAQUINA UNIDAD...
discos_extra() {
    local host="$1" u
    shift
    for u in "$@"; do
        echo "${SILO_DIR}/${PREFIJO_FICHERO}${host}-${u}.qcow2"
    done
}
