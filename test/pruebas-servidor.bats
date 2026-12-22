#!/usr/bin/env bats
# Tests de la batería del servidor (tools/pruebas-servidor.sh): qué elimina al
# salir y qué no toca. La batería ejecuta el ci-provision.sh de verdad contra el
# virsh simulado; el ssh simulado se queda esperando, para poder interrumpirla
# con las máquinas ya creadas.

setup_file() {
    load 'helpers'
    comprobar_requisitos
}

setup() {
    load 'helpers'
    load '../test_helper/bats-support/load'
    load '../test_helper/bats-assert/load'
    preparar_entorno
    BATERIA="$REPO_DIR/tools/pruebas-servidor.sh"
    mkdir -p "$BATS_TEST_TMPDIR/bin"
    cat > "$BATS_TEST_TMPDIR/bin/ssh" <<'FIN'
#!/bin/bash
echo "ssh $*" >> "$MOCK_STATE/log"
exec sleep 60
FIN
    chmod +x "$BATS_TEST_TMPDIR/bin/ssh"
    export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

# Lanza una fase y, cuando el registro de los simuladores contiene PATRON, manda
# la señal a todo su grupo de procesos, como el terminal. Con VECES mayor que 1,
# la repite cada 0,2 s: quien insiste con Ctrl+C mientras la batería limpia
interrumpir() {   # FASE PATRON SEÑAL [VECES]
    python3 - "$BATERIA" "$MOCK_STATE/log" "$@" <<'PY'
import os, re, signal, subprocess, sys, time
bateria, log, fase, patron, senal = sys.argv[1:6]
veces = int(sys.argv[6]) if len(sys.argv) > 6 else 1
cerrar = senal == 'TUBERIA'     # en vez de una señal, se deja de leer su salida
senal = None if cerrar else getattr(signal, 'SIG' + senal)
antes = len(open(log).read()) if os.path.exists(log) else 0
# bats deja SIGINT ignorada en lo que lanza, y bash no puede capturar una señal
# que ya recibe ignorada
def normales():
    for s in (signal.SIGINT, signal.SIGHUP, signal.SIGPIPE):
        signal.signal(s, signal.SIG_DFL)
p = subprocess.Popen(["bash", bateria, fase], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                     stderr=subprocess.STDOUT, start_new_session=True, preexec_fn=normales)
inicio = time.time()
visto = False
while not visto and p.poll() is None and time.time() - inicio < 60:
    time.sleep(0.1)
    visto = os.path.exists(log) and re.search(patron, open(log, errors='replace').read()[antes:], re.M)
if not visto:
    if p.poll() is None:
        os.killpg(p.pid, signal.SIGKILL)
    print(p.communicate()[0].decode())
    print("no se ha visto lo que se esperaba para interrumpir la batería")
    sys.exit(99)
if cerrar:
    p.stdout.close()
    try:
        sys.exit(p.wait(timeout=60))
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        sys.exit(98)
for _ in range(veces):
    try:
        os.killpg(p.pid, senal)
    except (ProcessLookupError, PermissionError):
        break
    time.sleep(0.2)
try:
    salida, _ = p.communicate(timeout=60)
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL)
    print("la batería no ha terminado")
    sys.exit(98)
print(salida.decode())
sys.exit(p.returncode)
PY
}

# No queda nada de lo que crean las fases: ni máquinas, ni discos, ni la clave
nada_en_marcha() {
    [ -z "$(ls "$MOCK_STATE/dominios" 2>/dev/null)" ] || return 1
    [ -z "$(compgen -G "$SILO/pruebas*.qcow2")$(compgen -G "$SILO/*server*.qcow2")$(compgen -G "$SILO/*gluster-base*")" ] || return 1
    [ -z "$(compgen -G "$SILO/cloudinit-*")$(compgen -G "$HOME/.ci-provision-pruebas.*")" ]
}

@test "batería: la fase b interrumpida elimina las máquinas que había creado" {
    local s
    for s in INT HUP TERM; do
        run interrumpir b '^ssh ' "$s"
        assert_failure 130
        assert_output --partial "se elimina lo que había creado"
        nada_en_marcha
        [ -e "$SILO/noble-server-cloudimg-amd64.img" ]
    done
}

@test "batería: la fase c interrumpida elimina los nodos y la imagen base" {
    local s
    for s in INT HUP; do
        run interrumpir c '^ssh ' "$s"
        assert_failure 130
        nada_en_marcha
    done
}

@test "batería: la fase d interrumpida elimina los nodos y la imagen base, también con PREFIJO" {
    PREFIJO=cip run interrumpir d '^virsh start cip-server4' INT
    assert_failure 130
    nada_en_marcha
}

@test "batería: insistir con Ctrl+C mientras limpia no deja la limpieza a medias" {
    run interrumpir c '^ssh ' INT 25
    assert_failure 130
    nada_en_marcha
}

@test "batería: interrumpida con CONSERVAR=1, no elimina nada y da la orden" {
    CONSERVAR=1 run interrumpir b '^ssh ' INT
    assert_failure 130
    dominio_existe "${USUARIO}-pruebas1"
    [ -e "$SILO/pruebas1.qcow2" ]
    assert_output --partial "--eliminar pruebas1"
}

@test "batería: con LIMPIAR=1, lo que ya tenías sigue si se interrumpe antes de eliminarlo" {
    local n fase
    for n in 1 2 3 4; do
        qemu-img create -f qcow2 "$SILO/server$n.qcow2" 1G >/dev/null
        definir_dominio "${USUARIO}-server$n" "running" "$SILO/server$n.qcow2"
    done
    qemu-img create -f qcow2 "$SILO/gluster-base.qcow2" 1G >/dev/null
    for fase in c d; do
        MOCK_CI_RUNNING=1000 LIMPIAR=1 run interrumpir "$fase" '^virt-install .*gluster-base' INT
        assert_failure 130
        for n in 1 2 3 4; do
            dominio_existe "${USUARIO}-server$n"
            [ -e "$SILO/server$n.qcow2" ]
        done
        [ -e "$SILO/gluster-base.qcow2" ]
        [ ! -e "$SILO/gluster-base.nueva.qcow2" ]
        refute dominio_existe "${USUARIO}-gluster-base"
    done
}

@test "batería: con LIMPIAR=1, los nodos nuevos se eliminan aunque se llamen como los que tenías" {
    local n
    for n in 1 2 3 4; do
        qemu-img create -f qcow2 "$SILO/server$n.qcow2" 1G >/dev/null
        definir_dominio "${USUARIO}-server$n" "running" "$SILO/server$n.qcow2"
    done
    qemu-img create -f qcow2 "$SILO/gluster-base.qcow2" 1G >/dev/null
    LIMPIAR=1 run interrumpir c '^ssh ' INT
    assert_failure 130
    nada_en_marcha
}

@test "batería: si queda una imagen base provisional, dice cómo eliminarla" {
    # La base nueva está lista, pero el nodo que ya había no se puede eliminar
    qemu-img create -f qcow2 "$SILO/server1.qcow2" 1G >/dev/null
    definir_dominio "${USUARIO}-server1" "running" "$SILO/server1.qcow2"
    qemu-img create -f qcow2 "$SILO/gluster-base.qcow2" 1G >/dev/null
    MOCK_UNDEFINE_FALLA_DE="${USUARIO}-server1" LIMPIAR=1 run fase_entera c
    assert_failure 1
    dominio_existe "${USUARIO}-server1"
    [ -e "$SILO/gluster-base.nueva.qcow2" ]
    assert_output --partial "rm $SILO/gluster-base.nueva.qcow2"
}

@test "batería: con CONSERVAR=1 también dice cómo eliminar una imagen base provisional" {
    qemu-img create -f qcow2 "$SILO/server1.qcow2" 1G >/dev/null
    definir_dominio "${USUARIO}-server1" "running" "$SILO/server1.qcow2"
    qemu-img create -f qcow2 "$SILO/gluster-base.qcow2" 1G >/dev/null
    CONSERVAR=1 MOCK_UNDEFINE_FALLA_DE="${USUARIO}-server1" LIMPIAR=1 run fase_entera c
    assert_failure 1
    [ -e "$SILO/gluster-base.nueva.qcow2" ]
    assert_output --partial "rm $SILO/gluster-base.nueva.qcow2"
}

@test "batería: sin terminal, si se corta la conexión también limpia" {
    # Nadie lee ya la salida: lo siguiente que escribe la batería recibe SIGPIPE
    printf '#!/bin/bash\necho "ssh $*" >> "$MOCK_STATE/log"\nexit 255\n' > "$BATS_TEST_TMPDIR/bin/ssh"
    run interrumpir b '^ssh ' TUBERIA
    assert_failure 130
    nada_en_marcha
}

@test "batería: si al limpiar queda algo, lo dice con la orden para eliminarlo" {
    MOCK_UNDEFINE_FALLA=1 run interrumpir b '^ssh ' INT
    assert_failure 130
    dominio_existe "${USUARIO}-pruebas1"
    assert_output --partial "✘ OJO: ha quedado sin eliminar: pruebas1"
    assert_output --partial "--eliminar pruebas1"
}

@test "batería: la fase b no elimina un disco del que depende otra máquina, y se detiene" {
    qemu-img create -f qcow2 "$SILO/pruebasgluster.qcow2" 1G >/dev/null
    qemu-img create -f qcow2 -b "$SILO/pruebasgluster.qcow2" -F qcow2 "$SILO/mia.qcow2" >/dev/null
    definir_dominio "${USUARIO}-mia" "running" "$SILO/mia.qcow2"
    run fase_entera b
    assert_failure 1
    assert_output --partial "pruebasgluster"
    [ -e "$SILO/pruebasgluster.qcow2" ]
    [ "$(llamadas '^virt-install')" = 0 ]
}

@test "batería: la fase b se detiene si no puede eliminar un disco extra con el nombre de las pruebas" {
    qemu-img create -f qcow2 "$SILO/pruebas1-vdb.qcow2" 1G >/dev/null
    definir_dominio "${USUARIO}-mia" "running" "$SILO/pruebas1-vdb.qcow2"
    run fase_entera b
    assert_failure 1
    [ -e "$SILO/pruebas1-vdb.qcow2" ]
    [ "$(llamadas '^virt-install')" = 0 ]
}

@test "batería: solo elimina los directorios .dry-run que ha creado" {
    mkdir "$SILO/cloudinit-${USUARIO}-mia.dry-run" "$SILO/cloudinit-demo-mia.dry-run"
    run interrumpir b '^ssh ' INT
    assert_failure 130
    [ -d "$SILO/cloudinit-${USUARIO}-mia.dry-run" ]
    [ -d "$SILO/cloudinit-demo-mia.dry-run" ]
    [ ! -e "$SILO/cloudinit-${USUARIO}-pruebas1.dry-run" ]
    run fase_entera a
    [ -d "$SILO/cloudinit-${USUARIO}-mia.dry-run" ]
    [ -d "$SILO/cloudinit-demo-mia.dry-run" ]
    [ ! -e "$SILO/cloudinit-${USUARIO}-pruebas1.dry-run" ]
    [ ! -e "$SILO/cloudinit-demo-server1.dry-run" ]
}

# Un clúster hecho antes de lanzar la batería: cuatro nodos encendidos y su base
cluster_anterior() {
    local n
    for n in 1 2 3 4; do
        qemu-img create -f qcow2 "$SILO/server$n.qcow2" 1G >/dev/null
        definir_dominio "${USUARIO}-server$n" "running" "$SILO/server$n.qcow2"
    done
    qemu-img create -f qcow2 "$SILO/gluster-base.qcow2" 1G >/dev/null
}

sigue_el_cluster_anterior() {
    local n
    for n in 1 2 3 4; do
        dominio_existe "${USUARIO}-server$n" && [ -e "$SILO/server$n.qcow2" ] || return 1
    done
    [ -e "$SILO/gluster-base.qcow2" ]
}

@test "batería: con LIMPIAR=1, si la base nueva falla, la fase se detiene y lo que ya tenías sigue" {
    local fase
    cluster_anterior
    for fase in c d; do
        MOCK_VIRT_INSTALL_FALLA=1 LIMPIAR=1 SIN_MYSQL=1 run fase_entera "$fase"
        assert_failure 1
        assert_output --partial "no se ha sustituido"
        sigue_el_cluster_anterior
        # No ha seguido probando con las máquinas de antes
        refute_output --partial "Nodo server1"
        refute_output --partial "D2:"
    done
}

@test "batería: con LIMPIAR=1, los discos extra sueltos que ya tenías siguen si se interrumpe antes" {
    local fase
    qemu-img create -f qcow2 "$SILO/server1-vdb.qcow2" 1G >/dev/null
    for fase in c d; do
        MOCK_CI_RUNNING=1000 LIMPIAR=1 run interrumpir "$fase" '^virt-install .*gluster-base' INT
        assert_failure 130
        [ -e "$SILO/server1-vdb.qcow2" ]
        [ ! -e "$SILO/gluster-base.nueva.qcow2" ]
    done
}

@test "batería: con LIMPIAR=1, la base que ya tenías sigue aunque quede a medias la máquina de la nueva" {
    cluster_anterior
    # El deshacer de ci-provision.sh se corta antes de eliminar la máquina de la base
    MOCK_CORTA="destroy:INT" MOCK_CI_RUNNING=1000 LIMPIAR=1 \
        run interrumpir c '^virsh qemu-agent-command .*-gluster-base' INT
    assert_failure 130
    dominio_existe "${USUARIO}-gluster-base"
    sigue_el_cluster_anterior
    assert_output --partial "✘ OJO: ha quedado la máquina ${USUARIO}-gluster-base"
    assert_output --partial "virsh undefine ${USUARIO}-gluster-base"
}

@test "batería: si al salir no se sabe si una máquina es de antes, no la elimina y lo dice" {
    cluster_anterior
    MOCK_FALLA_TRAS="domuuid:^virt-install" MOCK_CI_RUNNING=1000 LIMPIAR=1 \
        run interrumpir c '^virt-install .*gluster-base' INT
    assert_failure 130
    sigue_el_cluster_anterior
    assert_output --partial "✘ OJO: libvirt no responde"
    assert_output --partial "server1 server2 server3 server4"
    assert_output --partial "--listar"
}

@test "batería: si no puede anotar lo que ya había, se detiene antes de crear nada" {
    cluster_anterior
    MOCK_FALLA_TRAS="domuuid:." LIMPIAR=1 SIN_MYSQL=1 run fase_entera c
    assert_failure 1
    sigue_el_cluster_anterior
    [ "$(llamadas '^virt-install')" = 0 ]
}

@test "batería: si libvirt no responde al salir, lo dice en vez de dar por hecho que no queda nada" {
    MOCK_FALLA_TRAS="list:^ssh " run interrumpir b '^ssh ' INT
    assert_failure 130
    assert_output --partial "✘ OJO: libvirt no responde"
    assert_output --partial "--listar"
}

@test "batería: con PREFIJO, la orden para eliminar lo que queda lleva --prefijo" {
    PREFIJO=cip MOCK_UNDEFINE_FALLA_DE=cip-server1 run interrumpir c '^ssh ' INT
    assert_failure 130
    dominio_existe cip-server1
    assert_output --partial "--prefijo cip --eliminar server1"
}

# Una fase entera, sin interrumpirla, con el ssh simulado respondiendo que no
fase_entera() {
    printf '#!/bin/bash\nexit 255\n' > "$BATS_TEST_TMPDIR/bin/ssh"
    bash "$BATERIA" "$1" </dev/null
}
