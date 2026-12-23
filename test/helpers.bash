# Preparación común de los tests locales: un HOME de mentira con su silo,
# un virsh y un virt-install simulados, y una red virtual del usuario.
#
# Los tests ejecutan el script distribuible (ci-provision.sh), que es lo que
# usa el alumnado, no los fuentes de src/ y lib/.

REPO_DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
SCRIPT="$REPO_DIR/ci-provision.sh"
USUARIO="$(id -un)"

# Lo que necesita la suite (ver DESARROLLO.md). Si falta algo, lo dice al
# empezar en vez de fallar a mitad con mensajes que no orientan.
comprobar_requisitos() {
    local falta=() p v
    # El bash que ejecuta el script es el primero del PATH; el de macOS es 3.2
    v="$(bash -c 'echo "$(( BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1] ))"')"
    if (( v < 403 )); then
        falta+=( "bash 4.3 o posterior (el primero del PATH es $(bash -c 'echo "$BASH_VERSION"'))" )
    fi
    for p in qemu-img jq python3 ssh-keygen; do
        command -v "$p" >/dev/null 2>&1 || falta+=( "$p" )
    done
    # shasum es un script de perl
    shasum -a 256 </dev/null >/dev/null 2>&1 || falta+=( "shasum (con perl)" )
    if (( ${#falta[@]} > 0 )); then
        printf 'Faltan requisitos para los tests: %s\n' "${falta[*]}" >&2
        echo "Cómo instalarlos, en DESARROLLO.md (\"Tests locales\")." >&2
        return 1
    fi
}

preparar_entorno() {
    export HOME="$BATS_TEST_TMPDIR/home"
    export MOCK_STATE="$BATS_TEST_TMPDIR/mock"
    export PATH="$REPO_DIR/test/mocks:$PATH"
    SILO="$HOME/imagenesMV"

    mkdir -p "$SILO" "$HOME/.ssh" "$MOCK_STATE"
    echo "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQC0falsa ${USUARIO}@test" > "$HOME/.ssh/id_rsa.pub"
    # Las dos imágenes cloud ya descargadas (la de Ubuntu es un .img en formato
    # qcow2, como la real) y la ubuntu-base "del servidor", de 64G como la real
    qemu-img create -f qcow2 "$SILO/noble-server-cloudimg-amd64.img" 3G >/dev/null
    qemu-img create -f qcow2 "$SILO/debian12.qcow2" 3G >/dev/null
    export CI_PROVISION_DIR_COMPARTIDO="$BATS_TEST_TMPDIR/ssoo-shared"
    UBUNTU_BASE_COMPARTIDA="$CI_PROVISION_DIR_COMPARTIDO/ubuntu-base.qcow2"
    mkdir -p "$CI_PROVISION_DIR_COMPARTIDO"
    qemu-img create -f qcow2 "$UBUNTU_BASE_COMPARTIDA" 64G >/dev/null

    # Esperas cortas para que los tests no tarden
    export CI_PROVISION_WAIT_TIMEOUT=15
    export CI_PROVISION_POLL_SECS=1
    export CI_PROVISION_GRACE_SECS=1
    export CI_PROVISION_SHUTDOWN_TIMEOUT=5

    # La carga del servidor, la que ponga cada test (ver poner_carga): sin estos
    # ficheros, el script no dice nada de ella
    export CI_PROVISION_LOADAVG="$MOCK_STATE/loadavg"
    export CI_PROVISION_PRESION_IO="$MOCK_STATE/presion-io"

    # Red del usuario, conforme al manual
    definir_red "${USUARIO}-red" 192.168.7.1 255.255.255.0 192.168.7.128 192.168.7.254
    echo "192.168.7" > "$MOCK_STATE/dhcp_base"
}

# La carga media de 5 minutos y, si se da, el % del último minuto con tareas
# esperando al disco. El nproc simulado dice que hay 40 núcleos.
poner_carga() {   # CARGA [ESPERA_AL_DISCO]
    echo "1.00 $1 1.00 3/900 12345" > "$CI_PROVISION_LOADAVG"
    if [[ -n "${2:-}" ]]; then
        printf 'some avg10=1.00 avg60=%s avg300=1.00 total=1\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=0\n' "$2" \
            > "$CI_PROVISION_PRESION_IO"
    fi
}

# definir_red NOMBRE PASARELA MASCARA DHCP_INICIO DHCP_FIN [RESERVA_IP...]
definir_red() {
    local nombre="$1" gw="$2" mask="$3" ini="$4" fin="$5"
    shift 5
    {
        echo "<network>"
        echo "  <name>$nombre</name>"
        echo "  <forward mode='nat'/>"
        echo "  <bridge name='virbr9' stp='on' delay='0'/>"
        echo "  <domain name='$nombre'/>"
        echo "  <ip address='$gw' netmask='$mask'>"
        echo "    <dhcp>"
        echo "      <range start='$ini' end='$fin'/>"
        local r
        for r in "$@"; do
            echo "      <host mac='52:54:00:00:00:01' name='reservada' ip='$r'/>"
        done
        echo "    </dhcp>"
        echo "  </ip>"
        echo "</network>"
    } > "$MOCK_STATE/red-$nombre.xml"
    echo "$nombre" >> "$MOCK_STATE/redes.txt"
}

# Un dominio que no ha creado el script (a mano, de otro usuario...)
# definir_dominio NOMBRE ESTADO DISCO...
definir_dominio() {
    local nombre="$1" estado="$2"
    shift 2
    mkdir -p "$MOCK_STATE/dominios/$nombre"
    echo "$estado" > "$MOCK_STATE/dominios/$nombre/estado"
    printf '%s\n' "$@" > "$MOCK_STATE/dominios/$nombre/discos"
    echo "192.168.7.99" > "$MOCK_STATE/dominios/$nombre/ip"
}

# Otro alumno del mismo servidor: su propio HOME con su silo, su clave y sus
# imágenes cloud, su red, y un 'id' simulado que devuelve su nombre de usuario.
# El virsh simulado es el mismo para todos, como el libvirt del servidor.
# Deja en $ALUMNO_HOME y $ALUMNO_PATH lo que hay que pasar al script:
#   HOME="$ALUMNO_HOME" PATH="$ALUMNO_PATH" bash "$SCRIPT" ...
preparar_alumno() {   # NOMBRE TERCER_OCTETO_DE_SU_RED
    local nombre="$1" red="192.168.$2"
    ALUMNO_HOME="$BATS_TEST_TMPDIR/home-$nombre"
    local bin="$BATS_TEST_TMPDIR/bin-$nombre" silo="$ALUMNO_HOME/imagenesMV"
    mkdir -p "$bin" "$silo" "$ALUMNO_HOME/.ssh"
    cat > "$bin/id" <<FIN
#!/bin/bash
if [[ "\$*" == "-un" ]]; then echo "$nombre"; else exec /usr/bin/id "\$@"; fi
FIN
    chmod +x "$bin/id"
    echo "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQC0falsa ${nombre}@test" > "$ALUMNO_HOME/.ssh/id_rsa.pub"
    qemu-img create -f qcow2 "$silo/noble-server-cloudimg-amd64.img" 3G >/dev/null
    definir_red "${nombre}-red" "$red.1" 255.255.255.0 "$red.128" "$red.254"
    ALUMNO_PATH="$bin:$PATH"
}

quitar_red() {
    rm -f "$MOCK_STATE/red-$1.xml"
    grep -vx "$1" "$MOCK_STATE/redes.txt" > "$MOCK_STATE/redes.tmp" || true
    mv "$MOCK_STATE/redes.tmp" "$MOCK_STATE/redes.txt"
}

# Número de veces que se ha invocado un comando del mock (por patrón)
llamadas() {
    grep -c -- "$1" "$MOCK_STATE/log" 2>/dev/null || true
}

dominio_existe() {
    [[ -d "$MOCK_STATE/dominios/$1" ]]
}

# Escribe RUTA (por defecto, el PATH actual) sin el programa PROGRAMA: cada
# directorio que lo contiene se sustituye por otro con enlaces a todo lo demás.
# Sirve para probar qué pasa cuando falta un programa que el sistema sí tiene
# instalado (por ejemplo, el whiptail de /usr/bin en Ubuntu).
path_sin() {   # PROGRAMA [RUTA]
    local prog="$1" ruta="${2:-$PATH}" resultado="" d f espejo n=0
    local -a dirs
    IFS=: read -ra dirs <<< "$ruta"
    for d in "${dirs[@]}"; do
        if [[ -e "$d/$prog" ]]; then
            n=$((n + 1))
            espejo="$BATS_TEST_TMPDIR/path-sin-$prog-$n"
            mkdir -p "$espejo"
            for f in "$d"/*; do
                if [[ "${f##*/}" != "$prog" ]]; then
                    ln -s "$f" "$espejo/"
                fi
            done
            d="$espejo"
        fi
        resultado+="${resultado:+:}$d"
    done
    printf '%s\n' "$resultado"
}

# Ejecuta un comando con una pseudoterminal y, cuando su salida contiene PATRON,
# le escribe RESPUESTA (para probar las confirmaciones por teclado)
con_terminal() {   # PATRON RESPUESTA COMANDO...
    python3 - "$@" <<'PY'
import os, pty, sys
patron = sys.argv[1].encode(); resp = sys.argv[2].encode(); cmd = sys.argv[3:]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)
out = b''; pendiente = True
while True:
    try:
        datos = os.read(fd, 4096)
    except OSError:
        break
    if not datos:
        break
    out += datos
    if pendiente and patron in out:
        os.write(fd, resp + b'\n'); pendiente = False
_, estado = os.waitpid(pid, 0)
sys.stdout.write(out.decode('utf-8', 'replace'))
sys.exit(os.WEXITSTATUS(estado) if os.WIFEXITED(estado) else 1)
PY
}
