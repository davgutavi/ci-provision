#!/usr/bin/env bats
# Tests locales de ci-provision.sh. No necesitan libvirt: virsh y virt-install
# están simulados (test/mocks) y el HOME es de mentira. Sí usan qemu-img real.
#
# Ejecutar desde la raíz del repositorio:
#   test_helper/bats-core/bin/bats test/

setup_file() {
    load 'helpers'
    comprobar_requisitos
}

setup() {
    load 'helpers'
    load '../test_helper/bats-support/load'
    load '../test_helper/bats-assert/load'
    preparar_entorno
}

# Info JSON de un qcow2 (campo dado)
qinfo() {
    qemu-img info --output=json "$1" | jq -r "$2"
}

#############################################
# Sincronización del script distribuible
#############################################

@test "ci-provision.sh está al día respecto a src/ y lib/" {
    bash "$REPO_DIR/tools/build.sh" "$BATS_TEST_TMPDIR/build.sh" >/dev/null
    run diff -q "$BATS_TEST_TMPDIR/build.sh" "$SCRIPT"
    assert_success
}

#############################################
# Ayuda y parseo de opciones
#############################################

@test "muestra la ayuda con -h y con --help" {
    run bash "$SCRIPT" -h
    assert_success
    assert_output --partial "Uso:"
    run bash "$SCRIPT" --help
    assert_success
    assert_output --partial "--gluster-cluster"
}

@test "sin parámetros: error 10 con la sintaxis" {
    run bash "$SCRIPT"
    assert_failure 10
    assert_output --partial "MAQUINA [IP]"
}

@test "la sintaxis antigua (4 posicionales) da error 10 y lo explica" {
    run bash "$SCRIPT" usuario-server1 server1.qcow2 server1 usuario-red
    assert_failure 10
    assert_output --partial "versión anterior"
}

@test "las opciones antiguas dan error 12 y explican el cambio" {
    run bash "$SCRIPT" --enable-root server1
    assert_failure 12
    assert_output --partial "--no-root"

    run bash "$SCRIPT" --virt-viewer server1
    assert_failure 12

    run bash "$SCRIPT" --user-pass x server1
    assert_failure 12
    assert_output --partial "--ssh-pass"
}

@test "opción desconocida: error 12" {
    run bash "$SCRIPT" --noexiste server1
    assert_failure 12
}

@test "opción sin valor: error 11" {
    run bash "$SCRIPT" server1 --ram
    assert_failure 11
}

@test "nombre de máquina inválido: error 20" {
    run bash "$SCRIPT" "a b"
    assert_failure 20
    run bash "$SCRIPT" "server_1"
    assert_failure 20
    run bash "$SCRIPT" "-server1"
    assert_failure 12
}

@test "RAM y vCPUs no válidas: error 13" {
    run bash "$SCRIPT" --dry-run --ram abc server1
    assert_failure 13
    run bash "$SCRIPT" --dry-run --ram 128 server1
    assert_failure 13
    run bash "$SCRIPT" --dry-run --vcpus 0 server1
    assert_failure 13
}

@test "tamaño de disco no válido: error 15" {
    run bash "$SCRIPT" --dry-run --tam 40 server1
    assert_failure 15
}

@test "nombre de disco con ruta: error 16" {
    run bash "$SCRIPT" --dry-run --disco ../fuera.qcow2 server1
    assert_failure 16
}

@test "contraseña con caracteres no ASCII: error 14" {
    run bash "$SCRIPT" --dry-run --ssh-pass "contraseñá" server1
    assert_failure 14
}

@test "--gluster-cluster no admite MAQUINA ni --disco" {
    run bash "$SCRIPT" --dry-run --gluster-cluster server1
    assert_failure 10
    run bash "$SCRIPT" --dry-run --gluster-cluster --disco x.qcow2
    assert_failure 10
}

#############################################
# Entorno
#############################################

@test "sin conexión con libvirt: error 38" {
    MOCK_SIN_LIBVIRT=1 run bash "$SCRIPT" --dry-run server1
    assert_failure 38
}

@test "sin silo: error 30" {
    rm -rf "$SILO"
    run bash "$SCRIPT" --dry-run server1
    assert_failure 30
}

@test "sin imagen base: la descarga y continúa" {
    rm -f "$SILO/noble-server-cloudimg-amd64.img"
    run bash "$SCRIPT" --no-wait server1
    assert_success
    assert_output --partial "Se descarga de:"
    assert_output --partial "Imagen base lista"
    assert_output --partial "Suma SHA-256 comprobada"
    [ "$(llamadas '^wget .*cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img$')" -eq 1 ]
    [ "$(llamadas '^wget .*cloud-images.ubuntu.com/noble/current/SHA256SUMS')" -eq 1 ]
    [ "$(qinfo "$SILO/noble-server-cloudimg-amd64.img" '.format')" = "qcow2" ]
    [ ! -e "$SILO/noble-server-cloudimg-amd64.img.descargando" ]
    [ "$(qinfo "$SILO/server1.qcow2" '."backing-filename"')" = "noble-server-cloudimg-amd64.img" ]
    [ "$(qinfo "$SILO/server1.qcow2" '."backing-filename-format"')" = "qcow2" ]
}

@test "--imagen debian12: descarga la imagen de Debian si falta y declara la variante debian12" {
    rm -f "$SILO/debian12.qcow2"
    run bash "$SCRIPT" --no-wait --imagen debian12 server1
    assert_success
    assert_output --partial "Debian 12"
    [ "$(llamadas '^wget .*debian-12-generic-amd64.qcow2')" -eq 1 ]
    [ "$(qinfo "$SILO/server1.qcow2" '."backing-filename"')" = "debian12.qcow2" ]
    grep -q -- '--os-variant debian12' "$MOCK_STATE/log"
}

@test "sin imagen base y --dry-run: avisa de que la descargaría, sin descargar" {
    rm -f "$SILO/noble-server-cloudimg-amd64.img"
    run bash "$SCRIPT" --dry-run server1
    assert_success
    assert_output --partial "se descargará de"
    [ "$(llamadas '^wget')" -eq 0 ]
    [ ! -e "$SILO/noble-server-cloudimg-amd64.img" ]
}

@test "la descarga se hace después de las demás validaciones" {
    rm -f "$SILO/noble-server-cloudimg-amd64.img"
    run bash "$SCRIPT" server1 192.168.7.200
    assert_failure 42
    [ "$(llamadas '^wget')" -eq 0 ]
}

@test "descarga fallida: error 37 con el comando manual y sin restos" {
    rm -f "$SILO/noble-server-cloudimg-amd64.img"
    MOCK_WGET_FALLA=1 run bash "$SCRIPT" server1
    assert_failure 37
    assert_output --partial "wget https://cloud-images.ubuntu.com"
    [ ! -e "$SILO/noble-server-cloudimg-amd64.img" ]
    [ ! -e "$SILO/noble-server-cloudimg-amd64.img.descargando" ]
    refute_output --partial "Deshaciendo"
}

@test "descarga corrupta (portal cautivo): error 37 y se elimina lo descargado" {
    rm -f "$SILO/noble-server-cloudimg-amd64.img"
    MOCK_WGET_CORRUPTO=1 run bash "$SCRIPT" server1
    assert_failure 37
    assert_output --partial "se ha eliminado"
    [ ! -e "$SILO/noble-server-cloudimg-amd64.img" ]
}

@test "imagen base existente que no es un qcow2: error 37 y NO se toca" {
    echo "<html>404</html>" > "$SILO/noble-server-cloudimg-amd64.img"
    run bash "$SCRIPT" --dry-run server1
    assert_failure 37
    assert_output --partial "rm $SILO/noble-server-cloudimg-amd64.img"
    [ -e "$SILO/noble-server-cloudimg-amd64.img" ]
}

@test "sin clave pública: error 31" {
    rm -f "$HOME/.ssh/id_rsa.pub"
    run bash "$SCRIPT" --dry-run server1
    assert_failure 31
}

#############################################
# Elección de la red virtual
#############################################

@test "elige USUARIO-red por defecto" {
    run bash "$SCRIPT" --dry-run server1
    assert_success
    assert_output --partial "Red     : ${USUARIO}-red"
}

@test "si la única red del usuario tiene otro sufijo, la usa" {
    quitar_red "${USUARIO}-red"
    definir_red "${USUARIO}-net" 192.168.8.1 255.255.255.0 192.168.8.128 192.168.8.254
    run bash "$SCRIPT" --dry-run server1
    assert_success
    assert_output --partial "Red     : ${USUARIO}-net"
}

@test "una red llamada exactamente como el usuario también vale" {
    quitar_red "${USUARIO}-red"
    definir_red "${USUARIO}" 192.168.8.1 255.255.255.0 192.168.8.128 192.168.8.254
    run bash "$SCRIPT" --dry-run server1
    assert_success
    assert_output --partial "Red     : ${USUARIO}"
}

@test "la búsqueda no distingue mayúsculas" {
    quitar_red "${USUARIO}-red"
    definir_red "${USUARIO^^}-network" 192.168.8.1 255.255.255.0 192.168.8.128 192.168.8.254
    run bash "$SCRIPT" --dry-run server1
    assert_success
    assert_output --partial "Red     : ${USUARIO^^}-network"
}

@test "con varias redes del usuario, prefiere USUARIO-red" {
    definir_red "${USUARIO}" 192.168.8.1 255.255.255.0 192.168.8.128 192.168.8.254
    run bash "$SCRIPT" --dry-run server1
    assert_success
    assert_output --partial "Red     : ${USUARIO}-red"
}

@test "con varias redes del usuario y ninguna llamada USUARIO-red: error 44" {
    quitar_red "${USUARIO}-red"
    definir_red "${USUARIO}-net" 192.168.8.1 255.255.255.0 192.168.8.128 192.168.8.254
    definir_red "${USUARIO}-network" 192.168.9.1 255.255.255.0 192.168.9.128 192.168.9.254
    run bash "$SCRIPT" --dry-run server1
    assert_failure 44
    assert_output --partial "--red NOMBRE"
}

@test "las redes de otros usuarios no cuentan" {
    quitar_red "${USUARIO}-red"
    definir_red "otro-red" 192.168.8.1 255.255.255.0 192.168.8.128 192.168.8.254
    definir_red "${USUARIO}x-red" 192.168.9.1 255.255.255.0 192.168.9.128 192.168.9.254
    run bash "$SCRIPT" --dry-run server1
    assert_failure 40
    assert_output --partial "${USUARIO}-red"
    assert_output --partial "--red NOMBRE"
}

@test "--red con una red inexistente: error 40" {
    run bash "$SCRIPT" --dry-run --red no-existe server1
    assert_failure 40
}

@test "--red permite usar cualquier red existente" {
    definir_red "red-boletin" 192.168.113.1 255.255.255.0 192.168.113.100 192.168.113.200
    run bash "$SCRIPT" --dry-run --red red-boletin server1 192.168.113.50
    assert_success
    assert_output --partial "Red     : red-boletin"
}

@test "red inactiva: error 45 con el comando para activarla" {
    touch "$MOCK_STATE/red-${USUARIO}-red.inactiva"
    run bash "$SCRIPT" --dry-run server1
    assert_failure 45
    assert_output --partial "virsh net-start ${USUARIO}-red"
}

#############################################
# Validación de la IP fija contra la red real
#############################################

@test "IP libre: aceptada" {
    run bash "$SCRIPT" --dry-run server1 192.168.7.2
    assert_success
    assert_output --partial "IP      : 192.168.7.2"
}

@test "IP dentro del rango DHCP: error 42 con las IPs libres" {
    run bash "$SCRIPT" --dry-run server1 192.168.7.200
    assert_failure 42
    assert_output --partial "192.168.7.2 - 192.168.7.127"
}

@test "IP que es la pasarela, de red, de difusión o de otra subred: error 41" {
    run bash "$SCRIPT" --dry-run server1 192.168.7.1
    assert_failure 41
    run bash "$SCRIPT" --dry-run server1 192.168.7.0
    assert_failure 41
    run bash "$SCRIPT" --dry-run server1 192.168.7.255
    assert_failure 41
    run bash "$SCRIPT" --dry-run server1 192.168.9.2
    assert_failure 41
}

@test "IP mal formada: error 41" {
    run bash "$SCRIPT" --dry-run server1 192.168.7.999
    assert_failure 41
    run bash "$SCRIPT" --dry-run server1 hola
    assert_failure 41
}

@test "IP reservada por MAC fuera del rango DHCP: error 42" {
    quitar_red "${USUARIO}-red"
    definir_red "${USUARIO}-red" 192.168.7.1 255.255.255.0 192.168.7.128 192.168.7.254 192.168.7.10
    run bash "$SCRIPT" --dry-run server1 192.168.7.10
    assert_failure 42
    assert_output --partial "reservada"
}

@test "red con pasarela en .254 y DHCP en .1-.253 (topología de un profesor)" {
    definir_red "corchu-nat" 192.168.200.254 255.255.255.0 192.168.200.1 192.168.200.253
    run bash "$SCRIPT" --dry-run --red corchu-nat server1 192.168.200.2
    assert_failure 42
    assert_output --partial "Pasarela : 192.168.200.254"
    assert_output --partial "(ninguna)"
}

#############################################
# --dry-run
#############################################

@test "--dry-run no crea nada y muestra el comando" {
    run bash "$SCRIPT" --dry-run --extra-disks server1 192.168.7.2
    assert_success
    assert_output --partial "MODO SIMULACIÓN"
    assert_output --partial "virt-install"
    assert_output --partial "--graphics spice"
    assert_output --partial "server1-vdg.qcow2"
    [ "$(llamadas '^virt-install')" -eq 0 ]
    [ ! -e "$SILO/server1.qcow2" ]
    [ ! -e "$SILO/server1-vdb.qcow2" ]
    [ -d "$SILO/cloudinit-${USUARIO}-server1.dry-run" ]
    [ ! -d "$SILO/cloudinit-${USUARIO}-server1" ]
}

@test "--dry-run con --limpiar solo enumera lo que se eliminaría" {
    touch "$SILO/server1.qcow2"
    run bash "$SCRIPT" --si --dry-run --limpiar server1 </dev/null
    assert_success
    assert_output --partial "no se elimina nada"
    [ -e "$SILO/server1.qcow2" ]
}

#############################################
# Creación de una máquina
#############################################

@test "máquina básica con DHCP" {
    run bash "$SCRIPT" server1
    assert_success

    # Disco COW de la imagen de Ubuntu, del tamaño por defecto
    [ "$(qinfo "$SILO/server1.qcow2" '."backing-filename"')" = "noble-server-cloudimg-amd64.img" ]
    [ "$(qinfo "$SILO/server1.qcow2" '."virtual-size"')" = "42949672960" ]
    [ "$(llamadas '--os-variant ubuntu24.04')" -eq 1 ]

    # Dominio creado con los parámetros por defecto
    dominio_existe "${USUARIO}-server1"
    [ "$(llamadas '--ram 2048 --vcpus 2')" -eq 1 ]
    [ "$(llamadas "--network network=${USUARIO}-red")" -eq 1 ]
    [ "$(llamadas '--graphics spice')" -eq 1 ]
    [ "$(llamadas '--disk path=')" -eq 1 ]

    # Ficheros cloud-init protegidos y sin red estática
    local d="$SILO/cloudinit-${USUARIO}-server1"
    # Primero el stat de GNU: con su opción -f, el de GNU describe el sistema
    # de ficheros en vez de fallar, y el de macOS no tiene la opción -c
    [ "$(stat -c %a "$d" 2>/dev/null || stat -f %Lp "$d")" = "700" ]
    [ "$(stat -c %a "$d/cip-user.yaml" 2>/dev/null || stat -f %Lp "$d/cip-user.yaml")" = "600" ]
    [ ! -e "$d/cip-net.yaml" ]

    # Espera, expulsión del medio y resumen con la IP
    assert_output --partial "operativa tras"
    assert_output --partial "Medio de cloud-init expulsado"
    [ ! -e "$MOCK_STATE/dominios/${USUARIO}-server1/iso" ]
    assert_output --partial "IP           : 192.168.7.201 (DHCP)"
    assert_output --partial "Sistema      : Ubuntu 24.04 (imagen cloud)"
    assert_output --partial "virsh console ${USUARIO}-server1"
}

@test "user-data por defecto: root con contraseña de consola, administrador sin ella, SSH solo por clave" {
    run bash "$SCRIPT" server1
    assert_success
    local u="$SILO/cloudinit-${USUARIO}-server1/cip-user.yaml"
    grep -q "^#cloud-config" "$u"
    # Sintaxis vigente de chpasswd (la de 'list:' deja cloud-init en 'degraded done')
    [ "$(sed -n '/^chpasswd:/,/^[a-z]/p' "$u" | tr -s ' \n' ' ')" = "chpasswd: expire: false users: - name: root password: s1st3mas type: text ssh_pwauth: false " ]
    refute grep -q "list:" "$u"
    refute grep -q "ssh-authorized-keys" "$u"
    grep -q "sudo: \['ALL=(ALL) NOPASSWD:ALL'\]" "$u"
    grep -q "^ssh_pwauth: false" "$u"
    grep -A1 "ssh_authorized_keys:" "$u" | grep -q "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQC0falsa"
    grep -q "qemu-guest-agent" "$u"
    refute grep -q "glusterfs-server" "$u"
    grep -q "instance-id: ${USUARIO}-server1" "$SILO/cloudinit-${USUARIO}-server1/cip-meta.yaml"
    grep -q "local-hostname: server1" "$SILO/cloudinit-${USUARIO}-server1/cip-meta.yaml"
}

@test "--no-root: root sin contraseña; sin --ssh-pass no hay chpasswd" {
    run bash "$SCRIPT" --no-root server1
    assert_success
    local u="$SILO/cloudinit-${USUARIO}-server1/cip-user.yaml"
    refute grep -q "name: root" "$u"
    refute grep -q "chpasswd" "$u"
    assert_output --partial "nadie entra por consola"
}

@test "--no-virt-viewer: sin consola gráfica, y no se sugiere virt-viewer" {
    run bash "$SCRIPT" --no-virt-viewer server1
    assert_success
    [ "$(llamadas '--graphics none')" -eq 1 ]
    [ "$(llamadas '--graphics spice')" -eq 0 ]
    refute_output --partial "virt-viewer --connect"
}

@test "--no-root con --ssh-pass: solo administrador tiene contraseña" {
    run bash "$SCRIPT" --no-root --ssh-pass MiPass1 server1
    assert_success
    local u="$SILO/cloudinit-${USUARIO}-server1/cip-user.yaml"
    grep -A1 "^    - name: administrador" "$u" | grep -q "password: 'MiPass1'"
    refute grep -q "name: root" "$u"
}

@test "--base en una máquina suelta: copia COW de esa imagen, sin descargar nada" {
    qemu-img create -f qcow2 -b noble-server-cloudimg-amd64.img -F qcow2 "$SILO/mibase.qcow2" 3G >/dev/null
    rm -f "$SILO/debian12.qcow2"
    run bash "$SCRIPT" --base mibase.qcow2 server1 192.168.7.10
    assert_success
    [ "$(qinfo "$SILO/server1.qcow2" '."backing-filename"')" = "mibase.qcow2" ]
    [ "$(llamadas '^wget')" -eq 0 ]
    assert_output --partial "copia COW de mibase.qcow2"
    # Copia de la imagen de Ubuntu: variante ubuntu24.04 y administrador como en ella
    [ "$(llamadas '--os-variant ubuntu24.04')" -eq 1 ]
    grep -q "NOPASSWD" "$SILO/cloudinit-${USUARIO}-server1/cip-user.yaml"
}

@test "--ssh-pass activa el SSH por contraseña con la contraseña elegida" {
    run bash "$SCRIPT" --ssh-pass MiPass1 server1
    assert_success
    local u="$SILO/cloudinit-${USUARIO}-server1/cip-user.yaml"
    grep -q "^ssh_pwauth: true" "$u"
    grep -A1 "^    - name: administrador" "$u" | grep -q "password: 'MiPass1'"
    grep -A1 "^    - name: root" "$u" | grep -q "password: s1st3mas"
    assert_output --partial "contraseña: MiPass1"
}

@test "cada disco se conecta con discard=unmap y detect_zeroes=unmap (máquina con discos extra, clúster y --dry-run)" {
    # Cuenta los --disk de las órdenes de virt-install registradas y cuántos
    # llevan las dos opciones
    discos_con_opciones() {
        local todos con
        todos="$(grep '^virt-install' "$MOCK_STATE/log" | grep -o -- '--disk [^ ]*' | wc -l | tr -d ' ')"
        con="$(grep '^virt-install' "$MOCK_STATE/log" | grep -o -- '--disk [^ ]*' \
            | grep -c ',bus=virtio,discard=unmap,detect_zeroes=unmap$' || true)"
        echo "$todos $con"
    }

    # (otro nombre que server1, que es el primer nodo del clúster)
    run bash "$SCRIPT" --extra-disks web 192.168.7.2
    assert_success
    [ "$(discos_con_opciones)" = "7 7" ]

    : > "$MOCK_STATE/log"
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    # La base (1 disco) y los cuatro nodos (1 + 3 discos cada uno)
    [ "$(discos_con_opciones)" = "17 17" ]

    # Lo que ve el alumno en la simulación
    run bash "$SCRIPT" --dry-run db
    assert_success
    assert_output --partial "db.qcow2,format=qcow2,bus=virtio,discard=unmap,detect_zeroes=unmap"
}

@test "IP fija y --extra-disks: 7 discos en orden y network-config con routes" {
    run bash "$SCRIPT" --extra-disks server1 192.168.7.2
    assert_success

    # Los siete discos se pasan a virt-install en orden: primero el principal
    local linea
    linea="$(grep '^virt-install' "$MOCK_STATE/log")"
    [ "$(grep -o -- '--disk path=' <<< "$linea" | wc -l | tr -d ' ')" -eq 7 ]
    [[ "$linea" == *"path=$SILO/server1.qcow2,"*"path=$SILO/server1-vdb.qcow2,"*"path=$SILO/server1-vdg.qcow2,"* ]]
    local u
    for u in vdb vdc vdd vde vdf vdg; do
        [ "$(qinfo "$SILO/server1-$u.qcow2" '."virtual-size"')" = "42949672960" ]
    done

    local n="$SILO/cloudinit-${USUARIO}-server1/cip-net.yaml"
    grep -q -- "- 192.168.7.2/24" "$n"
    grep -q "routes:" "$n"
    grep -q "via: 192.168.7.1" "$n"
    refute grep -q "gateway4" "$n"
    grep -q "150.214.186.69" "$n"

    assert_output --partial "IP           : 192.168.7.2 (fija)"
    assert_output --partial "Discos extra : vdb..vdg"
}

@test "--glusterfs: paquetes, orden de runcmd, y al final solo queda el disco" {
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    local u="$SILO/cloudinit-${USUARIO}-gluster-base/cip-user.yaml"
    grep -q "glusterfs-server" "$u"
    grep -q "xfsprogs" "$u"
    # enable glusterd antes de arrancar el agente; truncate del machine-id después
    local runcmd
    runcmd="$(sed -n '/^runcmd:/,$p' "$u" | tr '\n' ' ')"
    [[ "$runcmd" == *"systemctl enable glusterd"*"systemctl start qemu-guest-agent"*"truncate -s 0 /etc/machine-id"* ]]

    # Se espera, se apaga y se elimina el dominio; el disco se conserva
    [ "$(llamadas 'domifaddr')" -ge 1 ]
    [ "$(llamadas "shutdown ${USUARIO}-gluster-base")" -eq 1 ]
    [ "$(llamadas "undefine ${USUARIO}-gluster-base")" -eq 1 ]
    refute dominio_existe "${USUARIO}-gluster-base"
    [ "$(qinfo "$SILO/gluster-base.qcow2" '."backing-filename"')" = "noble-server-cloudimg-amd64.img" ]
    assert_output --partial "Imagen base GlusterFS lista"
    assert_output --partial "qemu-img create -f qcow2 -b gluster-base.qcow2"
}

@test "--glusterfs --imagen ubuntu-base: copia completa de ubuntu-base, administrador como en ella" {
    run bash "$SCRIPT" --imagen ubuntu-base --glusterfs gluster-base
    assert_success
    # Copia completa (sin respaldo), con el tamaño de ubuntu-base (64G) y sin
    # tocar el original
    [ "$(qinfo "$SILO/gluster-base.qcow2" '."backing-filename" // "ninguno"')" = "ninguno" ]
    [ "$(qinfo "$SILO/gluster-base.qcow2" '."virtual-size"')" = "68719476736" ]
    [ -e "$UBUNTU_BASE_COMPARTIDA" ]
    [ "$(llamadas '--os-variant ubuntu24.04')" -eq 1 ]
    assert_output --partial "copia completa de $UBUNTU_BASE_COMPARTIDA"
    assert_output --partial "Ubuntu 24.04 (ubuntu-base.qcow2 del boletín 1)"
    # administrador: solo se le añade la clave; su contraseña y su sudo, intactos
    local u="$SILO/cloudinit-${USUARIO}-gluster-base/cip-user.yaml"
    [ "$(sed -n '/^users:/,/^[a-z]/p' "$u" | tr -s ' \n' ' ')" = "users: - name: administrador lock_passwd: false ssh_authorized_keys: - 'ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQC0falsa ${USUARIO}@test' chpasswd: " ]
    refute grep -q "ssh_pwauth" "$u"
    grep -A1 "^    - name: root" "$u" | grep -q "password: s1st3mas"
}

@test "--glusterfs --no-root con ubuntu-base: se bloquea la contraseña que trae root" {
    run bash "$SCRIPT" --no-root --imagen ubuntu-base --glusterfs gluster-base
    assert_success
    grep -q "^  - passwd -l root" "$SILO/cloudinit-${USUARIO}-gluster-base/cip-user.yaml"
    refute grep -q "chpasswd" "$SILO/cloudinit-${USUARIO}-gluster-base/cip-user.yaml"
}

# Comprueba en un user-data que la máquina no se actualiza sola y que glusterd,
# si se instala, no tiene límite de reinicios: los dos ficheros en la única
# lista write_files y, como primeras órdenes de runcmd, los temporizadores
# desactivados y daemon-reload
comprobar_sin_actualizaciones() {   # USER_DATA
    local u="$1"
    [ "$(grep -c '^write_files:' "$u")" -eq 1 ]
    [ "$(grep -x -A4 -F '  - path: /etc/apt/apt.conf.d/99ci-provision-sin-actualizaciones' "$u")" = '  - path: /etc/apt/apt.conf.d/99ci-provision-sin-actualizaciones
    content: |
      APT::Periodic::Enable "0";
      APT::Periodic::Update-Package-Lists "0";
      APT::Periodic::Unattended-Upgrade "0";' ]
    [ "$(grep -x -A3 -F '  - path: /etc/systemd/system/glusterd.service.d/ci-provision-sin-limite.conf' "$u")" = '  - path: /etc/systemd/system/glusterd.service.d/ci-provision-sin-limite.conf
    content: |
      [Unit]
      StartLimitIntervalSec=0' ]
    [ "$(sed -n '/^runcmd:/{n;p;q;}' "$u")" = "  - systemctl disable --now apt-daily.timer apt-daily-upgrade.timer" ]
    [ "$(sed -n '/^runcmd:/{n;n;p;q;}' "$u")" = "  - systemctl daemon-reload" ]
    [ "$(grep -c 'apt-daily' "$u")" -eq 1 ]
    # No se desinstala ni se enmascara nada
    refute grep -q -E 'purge|remove|mask' "$u"
}

@test "máquina suelta (Ubuntu, Debian, --dry-run y --base de una base GlusterFS): no se actualiza sola y glusterd no tendría límite" {
    run bash "$SCRIPT" server1
    assert_success
    comprobar_sin_actualizaciones "$SILO/cloudinit-${USUARIO}-server1/cip-user.yaml"
    run bash "$SCRIPT" --imagen debian12 server2
    assert_success
    comprobar_sin_actualizaciones "$SILO/cloudinit-${USUARIO}-server2/cip-user.yaml"
    run bash "$SCRIPT" --dry-run server3
    assert_success
    comprobar_sin_actualizaciones "$SILO/cloudinit-${USUARIO}-server3.dry-run/cip-user.yaml"
    # La forma de hacer un nodo a mano: una máquina suelta desde la base GlusterFS
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    run bash "$SCRIPT" --base gluster-base.qcow2 server4
    assert_success
    comprobar_sin_actualizaciones "$SILO/cloudinit-${USUARIO}-server4/cip-user.yaml"
}

@test "--glusterfs: la imagen no se actualiza sola y glusterd no tiene límite de reinicios" {
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    comprobar_sin_actualizaciones "$SILO/cloudinit-${USUARIO}-gluster-base/cip-user.yaml"
}

@test "clúster: la base y los nodos no se actualizan solos y glusterd no tiene límite; /etc/hosts sigue en write_files" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    local n u
    for n in gluster-base server1 server2 server3 server4; do
        comprobar_sin_actualizaciones "$SILO/cloudinit-${USUARIO}-$n/cip-user.yaml"
    done
    # En los nodos, /etc/hosts y los dos ficheros nuevos van en la misma lista
    u="$SILO/cloudinit-${USUARIO}-server2/cip-user.yaml"
    [ "$(sed -n '/^write_files:/,/^[a-z]/p' "$u" | grep -c '^  - path: ')" -eq 3 ]
    sed -n '/^write_files:/,/^[a-z]/p' "$u" | grep -qx '  - path: /etc/hosts'
    sed -n '/^write_files:/,/^[a-z]/p' "$u" | grep -qx '      192.168.7.11 server2'
}

@test "--examen-glusterfs: los cuatro nodos, también el de Podman, no se actualizan solos y glusterd no tiene límite" {
    run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_success
    local n
    for n in gluster-base server1 server2 server3 server4; do
        comprobar_sin_actualizaciones "$SILO/cloudinit-${USUARIO}-$n/cip-user.yaml"
    done
}

@test "ubuntu-base: no se admite en una máquina suelta, y si no está, error 39" {
    run bash "$SCRIPT" --dry-run --imagen ubuntu-base server1
    assert_failure 10
    assert_output --partial "solo sirve para la imagen base GlusterFS"
    run bash "$SCRIPT" --dry-run --imagen fedora server1
    assert_failure 10
    rm -f "$UBUNTU_BASE_COMPARTIDA"
    run bash "$SCRIPT" --dry-run --gluster-cluster --imagen ubuntu-base
    assert_failure 39
    assert_output --partial "--imagen noble"
    [ "$(llamadas '^wget')" -eq 0 ]
}

@test "--glusterfs no admite --no-wait" {
    run bash "$SCRIPT" --no-wait --glusterfs gluster-base
    assert_failure 10
}

@test "--glusterfs: si cloud-init falla, error 71 y la máquina se conserva para examinarla" {
    MOCK_CI_RESULT=error run bash "$SCRIPT" --glusterfs gluster-base
    assert_failure 71
    assert_output --partial "se conserva"
    assert_output --partial "virsh console ${USUARIO}-gluster-base"
    assert_output --partial "virsh destroy ${USUARIO}-gluster-base; virsh undefine ${USUARIO}-gluster-base --snapshots-metadata --managed-save --checkpoints-metadata; rm "
    dominio_existe "${USUARIO}-gluster-base"
    [ -e "$SILO/gluster-base.qcow2" ]
    refute_output --partial "Deshaciendo"
}

@test "--glusterfs: si no se puede consultar cloud-init, no se asume; error 70 y rollback" {
    MOCK_EXEC_UNSUPPORTED=1 run bash "$SCRIPT" --glusterfs gluster-base
    assert_failure 70
    assert_output --partial "No se ha podido confirmar"
    refute dominio_existe "${USUARIO}-gluster-base"
    [ ! -e "$SILO/gluster-base.qcow2" ]
    [ -e "$UBUNTU_BASE_COMPARTIDA" ]
}

@test "--disco y --tam cambian el nombre y el tamaño del disco principal" {
    run bash "$SCRIPT" --disco mio.qcow2 --tam 20G server1
    assert_success
    [ -e "$SILO/mio.qcow2" ]
    [ ! -e "$SILO/server1.qcow2" ]
    [ "$(qinfo "$SILO/mio.qcow2" '."virtual-size"')" = "21474836480" ]
    assert_output --partial "mio.qcow2 (20G, copia COW de noble-server-cloudimg-amd64.img)"
}

@test "--prefijo: dominio y discos con prefijo; lo de tu usuario no se toca ni con --limpiar" {
    run bash "$SCRIPT" server1
    assert_success
    run bash "$SCRIPT" --si --limpiar --prefijo demo --extra-disks server1 </dev/null
    assert_success
    [ "$(llamadas '--name demo-server1')" -eq 1 ]
    [ -e "$SILO/demo-server1.qcow2" ]
    [ -e "$SILO/demo-server1-vdb.qcow2" ] && [ -e "$SILO/demo-server1-vdg.qcow2" ]
    grep -q -r '^local-hostname: server1$' "$SILO/cloudinit-demo-server1/"
    assert_output --partial "demo-server1"
    dominio_existe "${USUARIO}-server1"
    [ -e "$SILO/server1.qcow2" ]
    [ ! -e "$SILO/server1-vdb.qcow2" ]
    refute_output --partial "eliminado"
}

@test "--prefijo con --gluster-cluster: base y nodos con prefijo, hostnames intactos" {
    touch "$SILO/gluster-base.qcow2" "$SILO/server1.qcow2"
    run bash "$SCRIPT" --prefijo demo --gluster-cluster
    assert_success
    [ "$(llamadas '--name demo-gluster-base')" -eq 1 ]
    [ "$(llamadas '--name demo-server')" -eq 4 ]
    [ -e "$SILO/demo-gluster-base.qcow2" ]
    [ "$(qinfo "$SILO/demo-server3.qcow2" '."backing-filename"')" = "demo-gluster-base.qcow2" ]
    [ -e "$SILO/demo-server4-vdd.qcow2" ] && [ ! -e "$SILO/demo-server4-vde.qcow2" ]
    grep -q -r '^local-hostname: server2$' "$SILO/cloudinit-demo-server2/"
    assert_output --partial "no borres $SILO/demo-gluster-base.qcow2"
    [ -e "$SILO/gluster-base.qcow2" ] && [ -e "$SILO/server1.qcow2" ]
}

@test "--prefijo no válido: error 20; sin valor: error 11" {
    run bash "$SCRIPT" --prefijo 'demo/x' server1
    assert_failure 20
    run bash "$SCRIPT" server1 --prefijo
    assert_failure 11
}

@test "si virt-install falla después de definir el dominio, el rollback también lo elimina" {
    MOCK_VIRT_INSTALL_FALLA_TARDE=1 run bash "$SCRIPT" --extra-disks server1
    assert_failure
    assert_output --partial "dominio '${USUARIO}-server1' eliminado"
    refute dominio_existe "${USUARIO}-server1"
    [ ! -e "$SILO/server1.qcow2" ] && [ ! -e "$SILO/server1-vdg.qcow2" ]
}

@test "lo creado con la 3.0.4 sigue funcionando: se lista, se rehace y se elimina" {
    # test/fixtures/ci-provision-3.0.4.sh es el ci-provision.sh de la 3.0.4, la
    # versión con la que empezaron el curso los alumnos
    local viejo="$REPO_DIR/test/fixtures/ci-provision-3.0.4.sh" n
    run bash "$viejo" --version
    assert_output --partial "3.0.4"
    run bash "$viejo" --extra-disks web 192.168.7.2
    assert_success
    run bash "$viejo" --imagen debian12 db
    assert_success
    run bash "$viejo" --gluster-cluster
    assert_success

    run bash "$SCRIPT" --listar
    assert_success
    assert_output --partial "web.qcow2 (copia de noble-server-cloudimg-amd64.img) + 6 discos extra"
    assert_output --partial "db.qcow2 (copia de debian12.qcow2)"
    for n in 1 2 3 4; do
        assert_output --partial "server$n.qcow2 (copia de gluster-base.qcow2) + 3 discos extra"
    done
    assert_output --partial "imagen base de: server1.qcow2, server2.qcow2, server3.qcow2, server4.qcow2"

    # Se rehacen la máquina con IP fija y discos extra, y el clúster
    run bash "$SCRIPT" --limpiar --si --extra-disks web 192.168.7.2
    assert_success
    assert_output --partial "--limpiar: se van a eliminar"
    dominio_existe "${USUARIO}-web"
    [ "$(wc -l < "$MOCK_STATE/dominios/${USUARIO}-web/discos" | tr -d ' ')" -eq 7 ]
    run bash "$SCRIPT" --limpiar --si --gluster-cluster
    assert_success
    assert_output --partial "--limpiar: se van a eliminar"
    dominio_existe "${USUARIO}-server1" && dominio_existe "${USUARIO}-server4"

    # Y se elimina lo de la 3.0.4 que quedaba, con su disco y su cloud-init
    run bash "$SCRIPT" --eliminar --si db
    assert_success
    [[ ! -d "$MOCK_STATE/dominios/${USUARIO}-db" ]]
    [ ! -e "$SILO/db.qcow2" ] && [ ! -d "$SILO/cloudinit-${USUARIO}-db" ]
    [ -e "$SILO/debian12.qcow2" ]
}

@test "el mismo alumno lanza dos máquinas a la vez: las dos terminan bien, cada una con lo suyo" {
    local o1="$BATS_TEST_TMPDIR/web.out" o2="$BATS_TEST_TMPDIR/db.out" p1 p2 rc1=0 rc2=0
    # Sin la imagen en el silo: las dos ejecuciones la descargan a la vez
    rm "$SILO/noble-server-cloudimg-amd64.img"
    bash "$SCRIPT" --extra-disks web >"$o1" 2>&1 & p1=$!
    bash "$SCRIPT" --extra-disks db  >"$o2" 2>&1 & p2=$!
    wait "$p1" || rc1=$?
    wait "$p2" || rc2=$?
    [ "$rc1" -eq 0 ] || { cat "$o1"; false; }
    [ "$rc2" -eq 0 ] || { cat "$o2"; false; }
    dominio_existe "${USUARIO}-web"
    dominio_existe "${USUARIO}-db"
    # Cada máquina con sus siete discos, y nada a medias en el silo
    [ "$(sort "$MOCK_STATE/dominios/${USUARIO}-web/discos" | tr '\n' ' ')" = \
      "$(printf '%s\n' "$SILO"/web.qcow2 "$SILO"/web-vd{b..g}.qcow2 | sort | tr '\n' ' ')" ]
    [ "$(sort "$MOCK_STATE/dominios/${USUARIO}-db/discos" | tr '\n' ' ')" = \
      "$(printf '%s\n' "$SILO"/db.qcow2 "$SILO"/db-vd{b..g}.qcow2 | sort | tr '\n' ' ')" ]
    [ -z "$(compgen -G "$SILO/*.descargando*")" ]
    [ "$(qemu-img info --output=json "$SILO/noble-server-cloudimg-amd64.img" | jq -r .format)" = qcow2 ]
    grep -qx 'local-hostname: web' "$SILO/cloudinit-${USUARIO}-web/cip-meta.yaml"
    grep -qx 'local-hostname: db'  "$SILO/cloudinit-${USUARIO}-db/cip-meta.yaml"
}

@test "dos alumnos crean a la vez una máquina con el mismo nombre: cada uno la suya, y eliminar una no toca la otra" {
    local a1 a2 h1 h2 r1 r2 o1="$BATS_TEST_TMPDIR/a1.out" o2="$BATS_TEST_TMPDIR/a2.out" p1 p2 rc1=0 rc2=0
    preparar_alumno alumno1 21; h1="$ALUMNO_HOME"; a1="$ALUMNO_PATH"
    preparar_alumno alumno2 22; h2="$ALUMNO_HOME"; a2="$ALUMNO_PATH"

    HOME="$h1" PATH="$a1" bash "$SCRIPT" --extra-disks server1 >"$o1" 2>&1 & p1=$!
    HOME="$h2" PATH="$a2" bash "$SCRIPT" --extra-disks server1 >"$o2" 2>&1 & p2=$!
    wait "$p1" || rc1=$?
    wait "$p2" || rc2=$?
    [ "$rc1" -eq 0 ] || { cat "$o1"; false; }
    [ "$rc2" -eq 0 ] || { cat "$o2"; false; }

    # Cada uno, su dominio con su prefijo, sus discos en su silo y su red
    grep -qx "$h1/imagenesMV/server1.qcow2" "$MOCK_STATE/dominios/alumno1-server1/discos"
    grep -qx "$h2/imagenesMV/server1.qcow2" "$MOCK_STATE/dominios/alumno2-server1/discos"
    grep -q -- "--name alumno1-server1 .*--network network=alumno1-red " "$MOCK_STATE/log"
    grep -q -- "--name alumno2-server1 .*--network network=alumno2-red " "$MOCK_STATE/log"
    run grep -q "$h2" "$MOCK_STATE/dominios/alumno1-server1/discos"
    assert_failure

    # --listar de uno no enseña la máquina del otro
    HOME="$h1" PATH="$a1" run bash "$SCRIPT" --listar
    assert_success
    assert_output --partial "alumno1-server1"
    refute_output --partial "alumno2-server1"

    # Eliminar la del primero deja intacta la del segundo
    HOME="$h1" PATH="$a1" run bash "$SCRIPT" --eliminar --si server1
    assert_success
    [[ ! -d "$MOCK_STATE/dominios/alumno1-server1" ]]
    [ ! -e "$h1/imagenesMV/server1.qcow2" ]
    dominio_existe alumno2-server1
    [ -e "$h2/imagenesMV/server1.qcow2" ] && [ -e "$h2/imagenesMV/server1-vdg.qcow2" ]
    [ -d "$h2/imagenesMV/cloudinit-alumno2-server1" ]
}

@test "Ctrl+C, TERM o HUP durante la creación: código 130 y se deshace todo" {
    local s
    for s in INT TERM HUP; do
        MOCK_VIRT_INSTALL_SENAL="$s" run bash "$SCRIPT" --extra-disks server1
        assert_failure 130
        assert_output --partial "Interrumpido por el usuario."
        assert_output --partial "dominio '${USUARIO}-server1' eliminado"
        [[ ! -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]]
        [ -z "$(compgen -G "$SILO/server1*")" ]
        [ ! -d "$SILO/cloudinit-${USUARIO}-server1" ]
    done
}

@test "una segunda señal mientras se deshace lo creado no corta el deshacer" {
    local s
    for s in INT TERM HUP; do
        MOCK_VIRT_INSTALL_CTRL_C=1 MOCK_UNDEFINE_SENAL="$s" run bash "$SCRIPT" --extra-disks server1
        assert_failure 130
        assert_output --partial "Interrumpido por el usuario."
        assert_output --partial "disco '$SILO/server1-vdg.qcow2' eliminado"
        assert_output --partial "(nada que existiera antes de ejecutar el script se ha tocado)"
        [[ ! -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]]
        [ -z "$(compgen -G "$SILO/server1*")" ]
        [ ! -d "$SILO/cloudinit-${USUARIO}-server1" ]
        rm -f "$MOCK_STATE/undefine_senal_enviada"
    done
}

# en_tuberia SIGPIPE N: lanza --extra-disks server1 con la salida pasada a un
# 'head -N' y los errores en $BATS_TEST_TMPDIR/errores, y deja el código del
# script en $BATS_TEST_TMPDIR/codigo. SIGPIPE ('normal' o 'ignorada') se fija
# aquí y no se hereda de quien lanza los tests: en un terminal llega con su
# efecto normal, pero hay entornos (como el de GitHub Actions) que la ignoran,
# y bash no puede atrapar una señal que ya le llega ignorada.
en_tuberia() {
    python3 - "$1" "$2" "$SCRIPT" "$BATS_TEST_TMPDIR/codigo" "$BATS_TEST_TMPDIR/errores" <<'PY'
import signal, subprocess, sys
modo, n, script, codigo, errores = sys.argv[1:]
signal.signal(signal.SIGPIPE, signal.SIG_DFL if modo == "normal" else signal.SIG_IGN)
orden = 'bash "$1" --extra-disks server1 2>"$3" | head -"$4" >/dev/null; echo "${PIPESTATUS[0]}" > "$2"'
subprocess.run(["bash", "-c", orden, "_", script, codigo, errores, n], restore_signals=False)
PY
}

@test "con la salida en una tubería que se cierra, se deshace igual (con Ctrl+C o sin él)" {
    # head se va tras leer N líneas, como un tee al que mata el mismo Ctrl+C
    local r="$BATS_TEST_TMPDIR/codigo" e="$BATS_TEST_TMPDIR/errores" senal
    for senal in normal ignorada; do
        MOCK_VIRT_INSTALL_CTRL_C=1 en_tuberia "$senal" 3
        [ "$(cat "$r")" = 130 ]
        grep -q "disco '$SILO/server1-vdg.qcow2' eliminado" "$e"
        [[ ! -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]]
        [ -z "$(compgen -G "$SILO/server1*")" ]
        [[ ! -d "$SILO/cloudinit-${USUARIO}-server1" ]]
    done

    # Sin Ctrl+C: la tubería de la salida se cierra a mitad de la creación (los
    # errores siguen en el terminal, aquí en un fichero)
    en_tuberia normal 1
    [ "$(cat "$r")" = 141 ]
    grep -q "Interrumpido: se ha cerrado la orden que recibía la salida del script" "$e"
    grep -q "disco '$SILO/server1.qcow2' eliminado" "$e"
    [[ ! -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]]
    [ -z "$(compgen -G "$SILO/server1*")" ]

    # Con SIGPIPE ignorada, la escritura falla sin señal: el script termina con
    # error y deshace lo creado igual
    en_tuberia ignorada 1
    [ "$(cat "$r")" = 1 ]
    grep -q "Deshaciendo lo que se había creado" "$e"
    grep -q "disco '$SILO/server1.qcow2' eliminado" "$e"
    [[ ! -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]]
    [ -z "$(compgen -G "$SILO/server1*")" ]
    [[ ! -d "$SILO/cloudinit-${USUARIO}-server1" ]]
}

@test "si un Ctrl+C corta la comprobación o el apagado de la máquina al deshacer, se avisa y se conservan sus discos" {
    local orden
    for orden in dominfo destroy; do
        MOCK_VIRT_INSTALL_CTRL_C=1 MOCK_CORTA="$orden:INT" run bash "$SCRIPT" --extra-disks server1
        assert_failure 130
        assert_output --partial "dominio '${USUARIO}-server1': interrumpido antes de eliminarlo"
        assert_output --partial "$SCRIPT --eliminar server1"
        refute_output --partial "dominio '${USUARIO}-server1' eliminado"
        # La máquina sigue ahí, y sus discos y su cloud-init también
        [[ -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]]
        [ -e "$SILO/server1.qcow2" ] && [ -e "$SILO/server1-vdg.qcow2" ]
        [[ -d "$SILO/cloudinit-${USUARIO}-server1" ]]
        # Y la orden que se propone lo elimina todo
        run bash "$SCRIPT" --eliminar --si server1
        assert_success
        [[ ! -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]]
        [ -z "$(compgen -G "$SILO/server1*")" ]
        rm -f "$MOCK_STATE/corta_enviada"
    done
}

@test "un virsh colgado mientras se deshace se puede cortar con Ctrl+C, y el deshacer sigue" {
    # El Ctrl+C del terminal llega a todo el grupo de procesos: al script, que
    # lo ignora mientras deshace, y al virsh colgado, que tiene que poder morir
    MOCK_VIRT_INSTALL_CTRL_C=1 MOCK_CUELGA=undefine run python3 - "$SCRIPT" "$MOCK_STATE/colgado" <<'PY'
import os, signal, subprocess, sys, time
script, marca = sys.argv[1], sys.argv[2]
p = subprocess.Popen(["bash", script, "--extra-disks", "server1"], stdin=subprocess.DEVNULL,
                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
inicio = time.time()
while not os.path.exists(marca) and time.time() - inicio < 10:
    time.sleep(0.1)
os.killpg(p.pid, signal.SIGINT)
try:
    salida, _ = p.communicate(timeout=10)
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL)
    print("el script no ha terminado: el virsh colgado no se ha podido cortar")
    sys.exit(1)
print(salida.decode())
sys.exit(p.returncode)
PY
    assert_failure 130
    assert_output --partial "dominio '${USUARIO}-server1': no se ha podido eliminar. Hazlo tú: virsh undefine ${USUARIO}-server1"
    # El deshacer llega al final; la máquina puede seguir definida, así que sus
    # discos se conservan
    assert_output --partial "Se conservan los discos y los ficheros cloud-init de esta ejecución"
    assert_output --partial "$SCRIPT --eliminar server1"
    [ -e "$SILO/server1-vdg.qcow2" ]
}

@test "combinaciones incompatibles: error 10 (y --disco igual a un disco extra: 16)" {
    run bash "$SCRIPT" --dry-run --glusterfs --extra-disks gluster-base
    assert_failure 10
    run bash "$SCRIPT" --dry-run --glusterfs gluster-base 192.168.7.5
    assert_failure 10
    run bash "$SCRIPT" --dry-run --imagen fedora --base debian12.qcow2 server1
    assert_failure 10
    run bash "$SCRIPT" --dry-run --discos-nodo 7 server1
    assert_failure 10
    run bash "$SCRIPT" --dry-run --gluster-cluster --glusterfs
    assert_failure 10
    run bash "$SCRIPT" --dry-run --gluster-cluster --extra-disks
    assert_failure 10
    run bash "$SCRIPT" --dry-run --extra-disks --disco server1-vdb.qcow2 server1
    assert_failure 16
}

@test "opciones con valor: sin valor, con valor vacío o con '=' se explican (11/12)" {
    run bash "$SCRIPT" --ssh-pass --extra-disks server1
    assert_failure 11
    run bash "$SCRIPT" --ram "" server1
    assert_failure 11
    run bash "$SCRIPT" --ram=4096 server1
    assert_failure 12
    assert_output --partial "--ram 4096"
}

@test "el nombre de máquina no debe llevar el usuario delante: error 20" {
    run bash "$SCRIPT" --dry-run "${USUARIO}-server1"
    assert_failure 20
    assert_output --partial "'server1'"
    run bash "$SCRIPT" --dry-run --prefijo demo demo-server1
    assert_failure 20
}

@test "--limpiar se niega a borrar un disco que usa otra máquina o que es respaldo de otra copia" {
    run bash "$SCRIPT" --disco server1.qcow2 otra
    assert_success
    run bash "$SCRIPT" --si --limpiar server1 </dev/null
    assert_failure 21
    assert_output --partial "lo usa la máquina '${USUARIO}-otra'"
    dominio_existe "${USUARIO}-otra"
    [ -e "$SILO/server1.qcow2" ]

    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    (cd "$SILO" && qemu-img create -f qcow2 -b gluster-base.qcow2 -F qcow2 nodo1.qcow2 64G >/dev/null)
    run bash "$SCRIPT" --si --limpiar --glusterfs gluster-base </dev/null
    assert_failure 21
    assert_output --partial "imagen base de nodo1.qcow2"
    [ -e "$SILO/gluster-base.qcow2" ]
}

@test "clave pública con dos claves, vacía o que no lo es: error 31" {
    printf 'ssh-rsa AAAA a@b\nssh-ed25519 BBBB c@d\n' > "$HOME/.ssh/id_rsa.pub"
    run bash "$SCRIPT" --dry-run server1
    assert_failure 31
    : > "$HOME/.ssh/id_rsa.pub"
    run bash "$SCRIPT" --dry-run server1
    assert_failure 31
    echo "esto no es una clave" > "$HOME/.ssh/id_rsa.pub"
    run bash "$SCRIPT" --dry-run server1
    assert_failure 31
}

@test "--tam menor que la imagen de partida: error 15" {
    run bash "$SCRIPT" --dry-run --tam 1G server1
    assert_failure 15
    qemu-img create -f qcow2 "$SILO/mibase.qcow2" 40G >/dev/null
    run bash "$SCRIPT" --dry-run --tam 20G --base mibase.qcow2 server1
    assert_failure 15
    run bash "$SCRIPT" --dry-run --tam 40G --base mibase.qcow2 server1
    assert_success
}

@test "sin --tam, el disco toma el tamaño de la imagen de partida si es mayor que 40G" {
    qemu-img create -f qcow2 "$SILO/grande.qcow2" 50G >/dev/null
    run bash "$SCRIPT" --no-wait --base grande.qcow2 server1
    assert_success
    [ "$(qinfo "$SILO/server1.qcow2" '."virtual-size"')" = "53687091200" ]
    assert_output --partial "(50G, copia COW de grande.qcow2)"
}

@test "--base: la variante de SO y el estilo de administrador se deducen de la imagen" {
    # Copia de la imagen de Debian (aunque sea de segunda generación)
    (cd "$SILO" && qemu-img create -f qcow2 -b debian12.qcow2 -F qcow2 deb-base.qcow2 >/dev/null \
                && qemu-img create -f qcow2 -b deb-base.qcow2 -F qcow2 deb-nieta.qcow2 >/dev/null)
    run bash "$SCRIPT" --dry-run --base deb-nieta.qcow2 server1
    assert_success
    assert_output --partial "Debian 12 (imagen cloud); variante debian12"
    grep -q "NOPASSWD" "$SILO/cloudinit-${USUARIO}-server1.dry-run/cip-user.yaml"
    # Imagen sin respaldo: la base del boletín (copia de ubuntu-base)
    cp "$UBUNTU_BASE_COMPARTIDA" "$SILO/gluster-base.qcow2"
    run bash "$SCRIPT" --dry-run --gluster-cluster --base gluster-base.qcow2
    assert_success
    assert_output --partial "ubuntu-base.qcow2 del boletín 1); variante ubuntu24.04"
    refute grep -q "NOPASSWD" "$SILO/cloudinit-${USUARIO}-server1.dry-run/cip-user.yaml"
    grep -q "lock_passwd: false" "$SILO/cloudinit-${USUARIO}-server1.dry-run/cip-user.yaml"
}

@test "una máquina llamada como una imagen cloud: error 10 sin hablar de --base, ni con --limpiar" {
    run bash "$SCRIPT" --dry-run debian12
    assert_failure 10
    refute_output --partial "--base"
    run bash "$SCRIPT" --si --limpiar debian12 </dev/null
    assert_failure 10
    [ -e "$SILO/debian12.qcow2" ]
    run bash "$SCRIPT" --si --limpiar --disco noble-server-cloudimg-amd64.img server1 </dev/null
    assert_failure 10
    [ -e "$SILO/noble-server-cloudimg-amd64.img" ]
}

@test "--version muestra la versión" {
    run bash "$SCRIPT" --version
    assert_success
    assert_output --regexp '^ci-provision.sh [0-9]+\.[0-9]+\.[0-9]+$'
}

@test "--listar: máquinas con estado, IP y discos, y discos del silo sin máquina" {
    run bash "$SCRIPT" --extra-disks server1
    assert_success
    run bash "$SCRIPT" --imagen debian12 --glusterfs gluster-base
    assert_success
    run bash "$SCRIPT" --listar
    assert_success
    assert_output --partial "Máquinas ${USUARIO}-* (1):"
    assert_output --regexp "${USUARIO}-server1 +en ejecución +192\.168\.7\.[0-9]+ +server1\.qcow2 \(copia de noble-server-cloudimg-amd64\.img\) \+ 6 discos extra"
    assert_output --partial "Discos del silo sin máquina:"
    assert_output --regexp "gluster-base\.qcow2 +copia de debian12\.qcow2"
    assert_output --regexp "debian12\.qcow2 +imagen cloud de Debian 12"
    assert_output --regexp "noble-server-cloudimg-amd64\.img +imagen cloud de Ubuntu 24\.04"
    run bash "$SCRIPT" --listar server1
    assert_failure 10
    run bash "$SCRIPT" --listar --extra-disks
    assert_failure 10
}

@test "--eliminar MAQUINA: máquina, discos y cloud-init; lo demás intacto" {
    run bash "$SCRIPT" --extra-disks server1
    assert_success
    run bash "$SCRIPT" server2
    assert_success
    run bash "$SCRIPT" --si --dry-run --eliminar server1 </dev/null
    assert_success
    dominio_existe "${USUARIO}-server1"
    run bash "$SCRIPT" --si --eliminar server1 </dev/null
    assert_success
    assert_output --partial "máquina ${USUARIO}-server1 eliminada"
    refute dominio_existe "${USUARIO}-server1"
    [ ! -e "$SILO/server1.qcow2" ] && [ ! -e "$SILO/server1-vdb.qcow2" ] && [ ! -e "$SILO/server1-vdg.qcow2" ]
    [ ! -d "$SILO/cloudinit-${USUARIO}-server1" ]
    dominio_existe "${USUARIO}-server2"
    [ -e "$SILO/server2.qcow2" ] && [ -e "$SILO/debian12.qcow2" ]
    run bash "$SCRIPT" --si --eliminar debian12 </dev/null
    assert_failure 22
    assert_output --partial "debian12.qcow2: es una imagen cloud de partida (nunca se borra)"
    [ -e "$SILO/debian12.qcow2" ]
    run bash "$SCRIPT" --si --eliminar server9 </dev/null
    assert_failure 22
    run bash "$SCRIPT" --si --eliminar "${USUARIO}-server2"
    assert_failure 20
    run bash "$SCRIPT" --si --eliminar
    assert_failure 10
}

@test "--eliminar conserva un disco que usa otra máquina o del que dependen copias" {
    run bash "$SCRIPT" --disco server1.qcow2 otra
    assert_success
    run bash "$SCRIPT" --si --eliminar server1 </dev/null
    assert_failure 22
    assert_output --partial "lo usa la máquina '${USUARIO}-otra'"
    dominio_existe "${USUARIO}-otra"
    [ -e "$SILO/server1.qcow2" ]

    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    run bash "$SCRIPT" --base gluster-base.qcow2 nodo1
    assert_success
    # Solo quedan sus ficheros cloud-init por eliminar: el disco se conserva y se explica
    run bash "$SCRIPT" --si --eliminar gluster-base </dev/null
    assert_success
    assert_output --partial "gluster-base.qcow2: es la imagen base de nodo1.qcow2"
    [ -e "$SILO/gluster-base.qcow2" ]
    [ ! -d "$SILO/cloudinit-${USUARIO}-gluster-base" ]
    run bash "$SCRIPT" --si --eliminar nodo1 gluster-base </dev/null
    assert_success
    refute dominio_existe "${USUARIO}-nodo1"
    [ ! -e "$SILO/nodo1.qcow2" ] && [ ! -e "$SILO/gluster-base.qcow2" ]
}

@test "--eliminar-todo: todas las máquinas del usuario y los discos sin máquina; nunca las imágenes cloud ni otro prefijo" {
    run bash "$SCRIPT" server1
    assert_success
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    run bash "$SCRIPT" --prefijo demo server1
    assert_success
    run bash "$SCRIPT" --si --dry-run --eliminar-todo </dev/null
    assert_success
    dominio_existe "${USUARIO}-server1"
    run bash "$SCRIPT" --si --eliminar-todo </dev/null
    assert_success
    refute dominio_existe "${USUARIO}-server1"
    [ ! -e "$SILO/server1.qcow2" ] && [ ! -e "$SILO/gluster-base.qcow2" ]
    [ -e "$SILO/debian12.qcow2" ] && [ -e "$SILO/noble-server-cloudimg-amd64.img" ]
    [ -e "$UBUNTU_BASE_COMPARTIDA" ]
    dominio_existe "demo-server1"
    [ -e "$SILO/demo-server1.qcow2" ]
    assert_output --partial "demo-server1.qcow2: lo usa la máquina 'demo-server1'"
    run bash "$SCRIPT" --si --prefijo demo --eliminar-todo </dev/null
    assert_success
    refute dominio_existe "demo-server1"
    [ ! -e "$SILO/demo-server1.qcow2" ]
    run bash "$SCRIPT" --si --eliminar-todo </dev/null
    assert_failure 22
}

@test "--menu: el asistente construye el comando, lo ejecuta y vuelve al menú" {
    export MOCK_WHIPTAIL="$BATS_TEST_TMPDIR/respuestas"
    printf '%s\n' "0 basica" "0 server1" "0 " "0 debian12" "0 \"extra-disks\" \"no-root\"" "0" "0 salir" > "$MOCK_WHIPTAIL"
    run bash "$SCRIPT" --menu </dev/null
    assert_success
    # 3.0.4: la máquina básica propone la imagen por defecto (Ubuntu 24.04)
    grep -q -- '--radiolist .* noble Ubuntu 24.04 (boletín 2) on debian12 Debian 12 (boletín 1) off$' "$MOCK_STATE/log"
    # Botones en español
    grep -q -- '--ok-button Aceptar --cancel-button Cancelar --yes-button Sí --no-button No' "$MOCK_STATE/log"
    assert_output --partial "→ $SCRIPT --imagen debian12 --extra-disks --no-root server1"
    assert_output --partial "Sin cambios."
    dominio_existe "${USUARIO}-server1"
    [ -e "$SILO/server1-vdg.qcow2" ]
    [ "$(qinfo "$SILO/server1.qcow2" '."backing-filename"')" = "debian12.qcow2" ]
    [ "$(llamadas '^whiptail --title')" -eq 7 ]
}

@test "--menu: el clúster deja elegir la imagen de la base y los discos de crea-entorno.sh" {
    export MOCK_WHIPTAIL="$BATS_TEST_TMPDIR/respuestas"
    printf '%s\n' "0 cluster" "0 debian12" "0 \"discos-crea-entorno\"" "0" "1" > "$MOCK_WHIPTAIL"
    run bash "$SCRIPT" --menu </dev/null
    assert_success
    grep -q -- ' 13 78 3 noble Imagen cloud de Ubuntu 24.04, la misma que SERVER1 (recomendada) on ubuntu-base ' "$MOCK_STATE/log"
    assert_output --partial "→ $SCRIPT --gluster-cluster --imagen debian12 --discos-nodo 7"
    [ "$(qinfo "$SILO/gluster-base.qcow2" '."backing-filename"')" = "debian12.qcow2" ]
    [ -e "$SILO/server4-vdh.qcow2" ]

    # Con la base ya hecha, ofrece reutilizarla y no pregunta la imagen
    printf '%s\n' "0 cluster" "0" "0 \"limpiar\"" "0" "1" > "$MOCK_WHIPTAIL"
    run bash "$SCRIPT" --menu </dev/null
    assert_success
    assert_output --partial "→ $SCRIPT --gluster-cluster --base gluster-base.qcow2 --limpiar"
}

@test "--menu: cancelar en el menú principal no hace nada" {
    export MOCK_WHIPTAIL="$BATS_TEST_TMPDIR/respuestas"
    printf '%s\n' "1" > "$MOCK_WHIPTAIL"
    run bash "$SCRIPT" --menu </dev/null
    assert_success
    assert_output --partial "Sin cambios."
    [ "$(llamadas '^virt-install')" -eq 0 ]
}

@test "--menu: almacenamiento extra pide el nombre, sugiere la IP .2 y marca los discos; eliminar elige de la lista" {
    export MOCK_WHIPTAIL="$BATS_TEST_TMPDIR/respuestas"
    printf '%s\n' "0 extra" "0 server1" "0 192.168.7.2" "0 noble" "0 \"extra-disks\"" "0" "0 eliminar" "0 \"server1\"" "0" "1" > "$MOCK_WHIPTAIL"
    run bash "$SCRIPT" --menu --si </dev/null
    assert_success
    grep -q -- ' 16 70 192.168.7.2$' "$MOCK_STATE/log"
    grep -q -- '--radiolist .* noble Ubuntu 24.04 (boletín 2) on debian12 Debian 12 (boletín 1) off$' "$MOCK_STATE/log"
    grep -q -- 'extra-disks Seis discos extra vdb..vdg de 40G on ' "$MOCK_STATE/log"
    assert_output --partial "→ $SCRIPT --si --extra-disks server1 192.168.7.2"
    assert_output --partial "→ $SCRIPT --si --eliminar server1"
    grep -q -- '--checklist .* server1 en ejecución off' "$MOCK_STATE/log"
    refute dominio_existe "${USUARIO}-server1"
    [ ! -e "$SILO/server1-vdb.qcow2" ]
}

@test "--menu: la lista gráfica muestra máquinas y discos sueltos, con ficha al elegir" {
    run bash "$SCRIPT" --extra-disks server1
    assert_success
    run bash "$SCRIPT" --imagen debian12 --glusterfs glusterbase
    assert_success
    export MOCK_WHIPTAIL="$BATS_TEST_TMPDIR/respuestas"
    printf '%s\n' "0 listar" "0 m:${USUARIO}-server1" "0" "0 d:$SILO/glusterbase.qcow2" "0" "1" "1" > "$MOCK_WHIPTAIL"
    run bash "$SCRIPT" --menu </dev/null
    assert_success
    grep -q -- '--notags --menu Mis máquinas virtuales' "$MOCK_STATE/log"
    grep -qE -- "m:${USUARIO}-server1 server1 +en ejecución +192\.168\.7\.[0-9]+ +7 disco\(s\)" "$MOCK_STATE/log"
    grep -q -- "d:$SILO/glusterbase.qcow2 glusterbase.qcow2 sin máquina  copia de debian12.qcow2" "$MOCK_STATE/log"
    grep -q -- "Máquina : ${USUARIO}-server1   (hostname: server1)" "$MOCK_STATE/log"
    grep -q -- "          server1-vdg.qcow2" "$MOCK_STATE/log"
    grep -q -- "Disco   : glusterbase.qcow2" "$MOCK_STATE/log"
    grep -q -- "Tamaño  : 40 GiB (virtual)" "$MOCK_STATE/log"
    assert_output --partial "Sin cambios."
}

@test "3.0.3: Ctrl+C en lo que lanza el asistente lo interrumpe y lo deshace" {
    export MOCK_WHIPTAIL="$BATS_TEST_TMPDIR/respuestas"
    export MOCK_VIRT_INSTALL_CTRL_C=1
    printf '%s\n' "0 basica" "0 server1" "0 " "0 debian12" "0 \"no-root\"" "0" "1" > "$MOCK_WHIPTAIL"
    run bash "$SCRIPT" --menu </dev/null
    assert_success
    assert_output --partial "Interrumpido por el usuario."
    assert_output --partial "(el comando ha terminado con el código 130)"
    refute dominio_existe "${USUARIO}-server1"
    [ ! -e "$SILO/server1.qcow2" ]
}

@test "3.0.3: la lista del asistente ve lo creado desde el propio menú" {
    run bash "$SCRIPT" --imagen debian12 --glusterfs glusterbase
    assert_success
    export MOCK_WHIPTAIL="$BATS_TEST_TMPDIR/respuestas"
    # Se lista (se carga el mapa), se crea server1 desde el menú y se vuelve a listar
    printf '%s\n' "0 listar" "1" "0 basica" "0 server1" "0 " "0 debian12" "0 \"no-root\"" "0" \
        "0 listar" "0 m:${USUARIO}-server1" "0" "1" "1" > "$MOCK_WHIPTAIL"
    run bash "$SCRIPT" --menu </dev/null
    assert_success
    dominio_existe "${USUARIO}-server1"
    grep -q -- "          server1.qcow2 (copia de debian12.qcow2)" "$MOCK_STATE/log"
}

@test "3.0.4: la lista del asistente cabe en el cuadro y no repite «imagen cloud»" {
    run bash "$SCRIPT" --imagen debian12 --glusterfs glusterbase
    assert_success
    run bash "$SCRIPT" --extra-disks un-nombre-de-maquina-bastante-largo
    assert_success
    export MOCK_WHIPTAIL="$BATS_TEST_TMPDIR/respuestas"
    printf '%s\n' "0 listar" "1" "1" > "$MOCK_WHIPTAIL"
    run bash "$SCRIPT" --menu </dev/null
    assert_success
    # El texto del menú lleva un salto de línea: las filas van en la siguiente
    linea="$(grep -A1 -- '--notags --menu Mis máquinas virtuales' "$MOCK_STATE/log" | tail -n1)"
    [[ "$linea" == *"noble-server-cloudimg-amd64.img imagen cloud Ubuntu 24.04"* ]]
    [[ "$linea" == *"debian12.qcow2 imagen cloud Debian 12"* ]]
    [[ "$linea" != *"imagen cloud imagen cloud"* ]]
    # Cada fila es lo que va entre su etiqueta y la siguiente: ninguna pasa
    # de 66 caracteres, y la de la máquina de nombre largo acaba en «…»
    python3 - "$linea" "m:${USUARIO}-un-nombre-de-maquina-bastante-largo" \
        "d:$SILO/debian12.qcow2" "d:$SILO/glusterbase.qcow2" "d:$SILO/noble-server-cloudimg-amd64.img" <<'PY'
import sys
linea, etiquetas = sys.argv[1], sys.argv[2:]
pos = sorted((linea.index(" " + e + " "), e) for e in etiquetas)
for k, (p, e) in enumerate(pos):
    ini = p + len(e) + 2
    fin = pos[k + 1][0] if k + 1 < len(pos) else len(linea)
    fila = linea[ini:fin]
    assert len(fila) <= 66, (e, len(fila), fila)
    if e.startswith("m:"):
        assert fila.endswith("…"), fila
PY
}

@test "--menu: la contraseña no se muestra en el comando; sin whiptail, error 38; sin más opciones" {
    export MOCK_WHIPTAIL="$BATS_TEST_TMPDIR/respuestas"
    printf '%s\n' "0 basica" "0 web" "0 " "0 noble" "0 \"ssh-pass\"" "0 Secreta1" "0" "1" > "$MOCK_WHIPTAIL"
    run bash "$SCRIPT" --menu </dev/null
    assert_success
    assert_output --partial "→ $SCRIPT --ssh-pass •••••• web"
    refute_output --partial "--ssh-pass Secreta1"
    grep -q "password: 'Secreta1'" "$SILO/cloudinit-${USUARIO}-web/cip-user.yaml"

    local bin="$BATS_TEST_TMPDIR/bin"
    mkdir -p "$bin"
    ln -s "$REPO_DIR/test/mocks/virsh" "$bin/virsh"
    ln -s "$REPO_DIR/test/mocks/virt-install" "$bin/virt-install"
    ln -s "$REPO_DIR/test/mocks/wget" "$bin/wget"
    # Sin el whiptail simulado y sin el del sistema, si lo hay
    PATH="$(path_sin whiptail "$bin:${PATH#"$REPO_DIR/test/mocks:"}")" run bash "$SCRIPT" --menu
    assert_failure 38
    assert_output --partial "whiptail"
    run bash "$SCRIPT" --menu server1
    assert_failure 10
    run bash "$SCRIPT" --menu --extra-disks
    assert_failure 10
}

@test "confirmación por teclado de --limpiar: 'n' cancela sin tocar nada; 's' elimina y sigue" {
    run bash "$SCRIPT" server1
    assert_success
    run con_terminal '[s/N]' n bash "$SCRIPT" --limpiar server1
    assert_success
    assert_output --partial "Cancelado: no se ha eliminado nada."
    dominio_existe "${USUARIO}-server1"
    [ "$(llamadas '^virt-install')" -eq 1 ]
    run con_terminal '[s/N]' s bash "$SCRIPT" --limpiar server1
    assert_success
    assert_output --partial "dominio ${USUARIO}-server1 eliminado"
    [ "$(llamadas '^virt-install')" -eq 2 ]
}

@test "--ssh-pass -: la contraseña se pide por teclado; sin terminal, error 11" {
    run con_terminal 'Contraseña' Secreta9 bash "$SCRIPT" --ssh-pass - server1
    assert_success
    grep -q "password: 'Secreta9'" "$SILO/cloudinit-${USUARIO}-server1/cip-user.yaml"
    run bash "$SCRIPT" --ssh-pass - server2 </dev/null
    assert_failure 11
}

@test "--tam admite minúsculas; cloud-init 'degraded done' cuenta como terminado con errores" {
    run bash "$SCRIPT" --dry-run --tam 20g server1
    assert_success
    assert_output --partial "20G"
    # Como cloud-init >= 23.4: escribe "done" pero sale con código 2
    MOCK_CI_RESULT=degraded run bash "$SCRIPT" server1
    assert_success
    assert_output --partial "informa de errores"
}

@test "red definida sin máscara ni prefijo: se asume la de su clase" {
    quitar_red "${USUARIO}-red"
    {
        echo "<network>"
        echo "  <name>${USUARIO}-red</name>"
        echo "  <forward mode='nat'/>"
        echo "  <ip address='192.168.7.1'>"
        echo "    <dhcp><range start='192.168.7.128' end='192.168.7.254'/></dhcp>"
        echo "  </ip>"
        echo "</network>"
    } > "$MOCK_STATE/red-${USUARIO}-red.xml"
    echo "${USUARIO}-red" >> "$MOCK_STATE/redes.txt"
    run bash "$SCRIPT" --dry-run server1 192.168.7.50
    assert_success
    assert_output --partial "prefijo /24"
}

@test "--red con un nombre inválido: error 40; una IP mal formada enseña las IPs libres" {
    run bash "$SCRIPT" --dry-run --red 'a,b' server1
    assert_failure 40
    run bash "$SCRIPT" --dry-run server1 192.168.7
    assert_failure 41
    assert_output --partial "IPs libres"
}

@test "un conflicto se detecta antes de descargar la imagen base" {
    rm "$SILO/noble-server-cloudimg-amd64.img"
    touch "$SILO/server1.qcow2"
    run bash "$SCRIPT" server1
    assert_failure 21
    [ "$(llamadas '^wget')" -eq 0 ]
}

@test "si falla un nodo del clúster, se deshacen los nodos pero la base recién construida se conserva" {
    MOCK_VIRT_INSTALL_FALLA_EN=4 run bash "$SCRIPT" --gluster-cluster
    assert_failure
    [ -e "$SILO/gluster-base.qcow2" ]
    assert_output --partial "--base gluster-base.qcow2"
    assert_output --partial "se conserva"
    refute dominio_existe "${USUARIO}-server1"
    [ ! -e "$SILO/server1.qcow2" ] && [ ! -e "$SILO/server3.qcow2" ]
}

@test "si falla un nodo del clúster y al deshacer no se elimina otro, la orden propuesta deja el silo limpio" {
    MOCK_VIRT_INSTALL_FALLA_EN=4 MOCK_UNDEFINE_FALLA_DE="${USUARIO}-server1" run bash "$SCRIPT" --gluster-cluster </dev/null
    assert_failure
    assert_output --partial "dominio '${USUARIO}-server1': no se ha podido eliminar"
    assert_output --partial "Se conservan los discos y los ficheros cloud-init de esta ejecución"
    assert_output --partial "$SCRIPT --eliminar server1 server2 server3"
    # server1 sigue definida con sus discos y su cloud-init
    [[ -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]]
    [[ -e "$SILO/server1.qcow2" && -d "$SILO/cloudinit-${USUARIO}-server1" ]]
    # La base se conserva; su cloud-init, que ya no usa nadie, no
    [ -e "$SILO/gluster-base.qcow2" ]
    [ -z "$(compgen -G "$SILO/cloudinit-*gluster-base*")" ]
    # La orden propuesta elimina el resto: solo queda la base
    run bash "$SCRIPT" --eliminar --si server1 server2 server3 </dev/null
    assert_success
    [[ ! -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]]
    [ -z "$(compgen -G "$SILO/server*")" ]
    [ -z "$(compgen -G "$SILO/cloudinit-*")" ]
}

@test "si cloud-init no termina pero el agente ya da la IP, el aviso y el resumen la muestran" {
    MOCK_CI_RUNNING=999 CI_PROVISION_WAIT_TIMEOUT=3 run bash "$SCRIPT" server1
    assert_success
    assert_output --partial "ya responde en 192.168.7."
    refute_output --partial "consúltala con"
    assert_output --regexp "IP           : 192\\.168\\.7\\.[0-9]+ \\(DHCP\\)"
}

@test "sin wget se descarga con curl" {
    # PATH sin el wget real: los mocks, qemu-img y jq, y solo /usr/bin y /bin
    local bin="$BATS_TEST_TMPDIR/bin"
    mkdir -p "$bin"
    ln -s "$REPO_DIR/test/mocks/virsh" "$bin/virsh"
    ln -s "$REPO_DIR/test/mocks/virt-install" "$bin/virt-install"
    ln -s "$REPO_DIR/test/mocks/curl" "$bin/curl"
    ln -s "$(command -v qemu-img)" "$bin/qemu-img"
    ln -s "$(command -v jq)" "$bin/jq"
    if PATH="$bin:/usr/bin:/bin" command -v wget >/dev/null 2>&1; then
        skip "hay un wget en /usr/bin: no se puede aislar la rama de curl"
    fi
    rm "$SILO/noble-server-cloudimg-amd64.img"
    # "$BASH": el bash con el que corre bats, no el /bin/bash del sistema (en macOS es 3.2)
    PATH="$bin:/usr/bin:/bin" run "$BASH" "$SCRIPT" server1
    assert_success
    [ "$(llamadas '^curl .*noble-server-cloudimg-amd64.img$')" -eq 1 ]
    [ "$(llamadas '^curl .*SHA256SUMS')" -eq 1 ]
    [ "$(qinfo "$SILO/noble-server-cloudimg-amd64.img" '.format')" = "qcow2" ]
}

@test "el agente puede tardar en devolver el resultado de cloud-init status" {
    MOCK_EXEC_PENDIENTE=3 run bash "$SCRIPT" server1
    assert_success
    assert_output --partial "operativa tras"
    refute_output --partial "se da por terminado"
}

@test "si --limpiar no consigue eliminar el dominio: error 21 con el comando" {
    run bash "$SCRIPT" server1
    assert_success
    MOCK_UNDEFINE_FALLA=1 run bash "$SCRIPT" --si --limpiar server1 </dev/null
    assert_failure 21
    assert_output --partial "No se ha podido eliminar el dominio"
    assert_output --partial "error: Requested operation is not valid: cannot delete inactive domain"
    assert_output --partial "virsh undefine ${USUARIO}-server1 --snapshots-metadata --managed-save --checkpoints-metadata"
}

@test "si al deshacer no se consigue eliminar la máquina, se dice por qué y la orden completa" {
    MOCK_VIRT_INSTALL_FALLA_TARDE=1 MOCK_UNDEFINE_FALLA=1 run bash "$SCRIPT" server1 </dev/null
    assert_failure
    assert_output --partial "error: Requested operation is not valid: cannot delete inactive domain"
    assert_output --partial "dominio '${USUARIO}-server1': no se ha podido eliminar. Hazlo tú:"
    assert_output --partial "Hazlo tú: virsh undefine ${USUARIO}-server1 --snapshots-metadata --managed-save --checkpoints-metadata"
}

@test "si al deshacer no se consigue eliminar la máquina, se conservan sus discos y su cloud-init" {
    MOCK_VIRT_INSTALL_FALLA_TARDE=1 MOCK_UNDEFINE_FALLA=1 run bash "$SCRIPT" --extra-disks server1 </dev/null
    assert_failure
    assert_output --partial "dominio '${USUARIO}-server1': no se ha podido eliminar"
    assert_output --partial "Se conservan los discos y los ficheros cloud-init de esta ejecución"
    assert_output --partial "$SCRIPT --eliminar server1"
    refute_output --partial "eliminado"
    # La máquina sigue definida, y lo que usa sigue ahí
    [[ -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]]
    [[ -e "$SILO/server1.qcow2" && -e "$SILO/server1-vdg.qcow2" ]]
    [[ -d "$SILO/cloudinit-${USUARIO}-server1" ]]
    # Y la orden que se propone lo elimina todo
    run bash "$SCRIPT" --eliminar --si server1 </dev/null
    assert_success
    [[ ! -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]]
    [ -z "$(compgen -G "$SILO/server1*")" ]
}

@test "--eliminar elimina una máquina con estado guardado (virsh managedsave) y sus discos" {
    run bash "$SCRIPT" --extra-disks server1
    assert_success
    run virsh managedsave "${USUARIO}-server1"
    assert_success
    run bash "$SCRIPT" --si --eliminar server1 </dev/null
    assert_success
    assert_output --partial "máquina ${USUARIO}-server1 eliminada"
    [ ! -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]
    [ ! -e "$SILO/server1.qcow2" ] && [ ! -e "$SILO/server1-vdb.qcow2" ]
}

@test "--eliminar-todo y --limpiar eliminan una máquina con estado guardado" {
    run bash "$SCRIPT" server1
    assert_success
    run virsh managedsave "${USUARIO}-server1"
    assert_success
    run bash "$SCRIPT" --si --limpiar server1 </dev/null
    assert_success
    assert_output --partial "dominio ${USUARIO}-server1 eliminado"
    [ ! -e "$MOCK_STATE/dominios/${USUARIO}-server1/estado_guardado" ]
    run virsh managedsave "${USUARIO}-server1"
    assert_success
    run bash "$SCRIPT" --si --eliminar-todo </dev/null
    assert_success
    [ ! -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]
    [ ! -e "$SILO/server1.qcow2" ]
}

@test "--eliminar elimina una máquina apagada con puntos de control" {
    run bash "$SCRIPT" server1
    assert_success
    run virsh destroy "${USUARIO}-server1"
    assert_success
    touch "$MOCK_STATE/dominios/${USUARIO}-server1/punto_control-c1"
    run bash "$SCRIPT" --si --eliminar server1 </dev/null
    assert_success
    [ ! -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]
}

@test "si --eliminar no consigue eliminar la máquina: error 22 con el error de virsh y la orden completa" {
    run bash "$SCRIPT" server1
    assert_success
    MOCK_UNDEFINE_FALLA=1 run bash "$SCRIPT" --si --eliminar server1 </dev/null
    assert_failure 22
    assert_output --partial "No se ha podido eliminar la máquina '${USUARIO}-server1'. Inténtalo a mano:"
    assert_output --partial "cannot delete inactive domain with ${USUARIO}-server1 snapshots"
    assert_output --partial "virsh undefine ${USUARIO}-server1 --snapshots-metadata --managed-save --checkpoints-metadata"
}

@test "si no se consigue expulsar el medio de cloud-init, se avisa y se termina bien" {
    MOCK_EJECT_NUNCA=1 run bash "$SCRIPT" server1
    assert_success
    assert_output --partial "no se ha podido expulsar el medio"
    assert_output --partial "Apaga la máquina antes de tomar instantáneas"
}

@test "domifaddr con varias interfaces: se toma la IPv4 que no es loopback" {
    MOCK_VARIAS_IFACES=1 run bash "$SCRIPT" server1
    assert_success
    assert_output --regexp "operativa tras [0-9]+s\\. IP: 192\\.168\\.7\\.[0-9]+"
}

@test "aviso de known_hosts cuando la IP ya figura con otra clave" {
    echo "192.168.7.2 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOldKeyOldKeyOldKeyOldKeyOldKeyOldKeyOldKey" > "$HOME/.ssh/known_hosts"
    run bash "$SCRIPT" server1 192.168.7.2
    assert_success
    assert_output --partial "ya figuran en tu known_hosts"
    assert_output --partial "ssh-keygen -f \"$HOME/.ssh/known_hosts\" -R \"192.168.7.2\""
}

@test "red definida con prefix= en vez de netmask=, y red sin bloque IPv4 (error 43)" {
    quitar_red "${USUARIO}-red"
    {
        echo "<network>"
        echo "  <name>${USUARIO}-red</name>"
        echo "  <ip address=\"192.168.7.1\" prefix=\"24\">"
        echo "    <dhcp><range start=\"192.168.7.128\" end=\"192.168.7.254\"/></dhcp>"
        echo "  </ip>"
        echo "</network>"
    } > "$MOCK_STATE/red-${USUARIO}-red.xml"
    echo "${USUARIO}-red" >> "$MOCK_STATE/redes.txt"
    run bash "$SCRIPT" --dry-run server1 192.168.7.50
    assert_success
    assert_output --partial "prefijo /24"
    {
        echo "<network>"
        echo "  <name>${USUARIO}-red</name>"
        echo "  <ip family='ipv6' address='fd00::1' prefix='64'/>"
        echo "</network>"
    } > "$MOCK_STATE/red-${USUARIO}-red.xml"
    run bash "$SCRIPT" --dry-run server1
    assert_failure 43
    assert_output --partial "virsh net-dumpxml ${USUARIO}-red"
}

@test "--tam se aplica a la base y a los nodos del clúster; las opciones de acceso llegan al resumen" {
    run bash "$SCRIPT" --gluster-cluster --tam 20G --no-root --ssh-pass Clave1 --no-virt-viewer
    assert_success
    [ "$(qinfo "$SILO/gluster-base.qcow2" '."virtual-size"')" -eq $(( 20 * 1024 * 1024 * 1024 )) ]
    [ "$(qinfo "$SILO/server4.qcow2" '."virtual-size"')" -eq $(( 20 * 1024 * 1024 * 1024 )) ]
    assert_output --partial "(o con la contraseña: Clave1)"
    assert_output --partial "administrador, contraseña: Clave1"
    refute_output --partial "virt-viewer --connect"
    grep -q "password: 'Clave1'" "$SILO/cloudinit-${USUARIO}-server3/cip-user.yaml"
    refute grep -q "name: root" "$SILO/cloudinit-${USUARIO}-server3/cip-user.yaml"
}

@test "clúster desde ubuntu-base: --tam menor que 64G no vale; uno mayor amplía la copia y los nodos" {
    run bash "$SCRIPT" --dry-run --gluster-cluster --imagen ubuntu-base --tam 40G
    assert_failure 15
    run bash "$SCRIPT" --gluster-cluster --imagen ubuntu-base --tam 80G
    assert_success
    [ "$(qinfo "$SILO/gluster-base.qcow2" '."virtual-size"')" -eq $(( 80 * 1024 * 1024 * 1024 )) ]
    [ "$(qinfo "$SILO/server2.qcow2" '."virtual-size"')" -eq $(( 80 * 1024 * 1024 * 1024 )) ]
    [ "$(qinfo "$UBUNTU_BASE_COMPARTIDA" '."virtual-size"')" -eq $(( 64 * 1024 * 1024 * 1024 )) ]
}

@test "nombre de máquina de más de 63 caracteres: error 20" {
    run bash "$SCRIPT" --dry-run "$(printf 'a%.0s' {1..64})"
    assert_failure 20
}

@test "--glusterfs a partir de otra base (--base) y clúster con --prefijo y --base" {
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    run bash "$SCRIPT" --glusterfs --base gluster-base.qcow2 gluster2
    assert_success
    [ "$(qinfo "$SILO/gluster2.qcow2" '."backing-filename"')" = "gluster-base.qcow2" ]
    run bash "$SCRIPT" --prefijo demo --gluster-cluster --base gluster2.qcow2
    assert_success
    assert_output --partial "Fase 1 de 2: se omite"
    # 3.0.2: el resumen no pega el nombre de la base a 'nodos' ni a server4
    assert_output --partial "Para eliminar la infraestructura entera (nodos):"
    assert_output --partial "--prefijo demo --eliminar server1 server2 server3 server4"$'\n'
    refute_output --partial "gluster2.qcow2):"
    refute_output --partial "server4gluster2"
    [ "$(qinfo "$SILO/demo-server1.qcow2" '."backing-filename"')" = "gluster2.qcow2" ]
    [ ! -e "$SILO/demo-gluster-base.qcow2" ]
    dominio_existe "demo-server4"
}

@test "--ram y --vcpus llegan a virt-install" {
    run bash "$SCRIPT" --ram 4096 --vcpus 4 server1
    assert_success
    [ "$(llamadas '--ram 4096 --vcpus 4')" -eq 1 ]
}

@test "--no-wait no consulta al agente ni expulsa el medio" {
    run bash "$SCRIPT" --no-wait server1
    assert_success
    assert_output --partial "--no-wait"
    [ "$(llamadas 'domifaddr')" -eq 0 ]
    [ "$(llamadas 'change-media')" -eq 0 ]
    [ -e "$MOCK_STATE/dominios/${USUARIO}-server1/iso" ]
}

#############################################
# Conflictos y --limpiar
#############################################

@test "si el disco ya existe: error 21 con instrucciones y sin crear nada" {
    touch "$SILO/server1.qcow2"
    run bash "$SCRIPT" server1
    assert_failure 21
    assert_output --partial "rm $SILO/server1.qcow2"
    assert_output --partial "--limpiar"
    [ "$(llamadas '^virt-install')" -eq 0 ]
    refute dominio_existe "${USUARIO}-server1"
}

@test "si el dominio ya existe: error 21 con el undefine" {
    bash "$SCRIPT" --no-wait server1 >/dev/null
    rm -f "$SILO/server1.qcow2"
    run bash "$SCRIPT" server1
    assert_failure 21
    assert_output --partial "virsh destroy ${USUARIO}-server1; virsh undefine ${USUARIO}-server1 --snapshots-metadata --managed-save --checkpoints-metadata"
}

@test "--limpiar elimina exactamente lo que va a crear y sigue" {
    bash "$SCRIPT" --no-wait --extra-disks server1 >/dev/null
    touch "$SILO/otro.qcow2" "$SILO/server2.qcow2"
    : > "$MOCK_STATE/log"

    run bash "$SCRIPT" --si --limpiar --extra-disks server1 </dev/null
    assert_success
    assert_output --partial "--limpiar: se van a eliminar"
    [ "$(llamadas "undefine ${USUARIO}-server1")" -eq 1 ]
    [ "$(llamadas '^virt-install')" -eq 1 ]
    dominio_existe "${USUARIO}-server1"
    # Lo que no era suyo sigue ahí
    [ -e "$SILO/otro.qcow2" ]
    [ -e "$SILO/server2.qcow2" ]
    [ -e "$SILO/debian12.qcow2" ]
}

#############################################
# Fallos a medias: aviso y rollback
#############################################

@test "si virt-install falla: lo dice, borra los discos que había creado y no deja dominio" {
    MOCK_VIRT_INSTALL_FALLA=1 run bash "$SCRIPT" --extra-disks server1
    assert_failure
    assert_output --partial "terminado de forma inesperada"
    assert_output --partial "Deshaciendo"
    refute_output --partial "no lo ha creado esta ejecución"
    refute_output --partial "no se ha podido comprobar si es de esta ejecución"
    [ ! -e "$SILO/server1.qcow2" ]
    [ ! -e "$SILO/server1-vdb.qcow2" ]
    [ ! -e "$SILO/server1-vdg.qcow2" ]
    [ -e "$SILO/debian12.qcow2" ]
    refute dominio_existe "${USUARIO}-server1"
}

@test "un error de validación no deja rastro" {
    run bash "$SCRIPT" server1 192.168.7.200
    assert_failure 42
    refute_output --partial "Deshaciendo"
    [ ! -e "$SILO/server1.qcow2" ]
}

#############################################
# Espera a cloud-init
#############################################

@test "espera aunque el agente tarde en responder" {
    MOCK_AGENT_DELAY=3 run bash "$SCRIPT" server1
    assert_success
    assert_output --partial "operativa tras"
    [ "$(llamadas 'domifaddr')" -ge 4 ]
}

@test "no da la máquina por lista mientras cloud-init siga en marcha" {
    MOCK_CI_RUNNING=3 run bash "$SCRIPT" server1
    assert_success
    assert_output --partial "operativa tras"
    [ "$(llamadas 'guest-exec-status')" -ge 4 ]
}

@test "si el agente no permite consultar cloud-init, se asume lista y se avisa" {
    MOCK_EXEC_UNSUPPORTED=1 run bash "$SCRIPT" server1
    assert_success
    assert_output --partial "no se ha podido consultar el estado de cloud-init"
    assert_output --partial "Medio de cloud-init expulsado"
}

@test "si cloud-init termina con error, lo dice pero no aborta" {
    MOCK_CI_RESULT=error run bash "$SCRIPT" server1
    assert_success
    assert_output --partial "informa de errores"
    assert_output --partial "cloud-init status --long"
}

@test "si se agota el tiempo: aviso, sin expulsar el medio, y el resumen igualmente" {
    MOCK_AGENT_DELAY=999 CI_PROVISION_WAIT_TIMEOUT=3 run bash "$SCRIPT" server1
    assert_success
    assert_output --partial "no ha(n) terminado en 3s"
    [ "$(llamadas 'change-media')" -eq 0 ]
    assert_output --partial "consúltala con"
}

#############################################
# Clúster GlusterFS
#############################################

@test "clúster en --dry-run: plan de dos fases y sin efectos" {
    run bash "$SCRIPT" --dry-run --gluster-cluster
    assert_success
    assert_output --partial "Fase 1"
    assert_output --partial "Fase 2"
    assert_output --partial "${USUARIO}-server1  →  192.168.7.10"
    assert_output --partial "${USUARIO}-server4  →  192.168.7.13"
    assert_output --partial "1024 MB y 1 vCPU"
    [ "$(llamadas '^virt-install')" -eq 0 ]
    assert_output --partial "copia COW de noble-server-cloudimg-amd64.img, 40G"
    assert_output --partial "vdb, vdc y vdd en xfs, montados en /gluster1 /gluster2 /gluster3."
    [ ! -e "$SILO/gluster-base.qcow2" ]
    [ ! -e "$SILO/server1.qcow2" ]
    [ -d "$SILO/cloudinit-${USUARIO}-gluster-base.dry-run" ]
    [ -d "$SILO/cloudinit-${USUARIO}-server4.dry-run" ]
}

@test "clúster completo: base, apagado, 4 nodos con IP fija, discos y cloud-init propio" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success

    # Fase 1: la base (copia COW de la imagen de Ubuntu, como SERVER1) se crea,
    # se espera, se apaga y se elimina su dominio; el disco queda
    [ "$(llamadas "shutdown ${USUARIO}-gluster-base")" -eq 1 ]
    [ "$(llamadas "undefine ${USUARIO}-gluster-base")" -eq 1 ]
    refute dominio_existe "${USUARIO}-gluster-base"
    [ "$(qinfo "$SILO/gluster-base.qcow2" '."backing-filename"')" = "noble-server-cloudimg-amd64.img" ]
    grep -q "glusterfs-server" "$SILO/cloudinit-${USUARIO}-gluster-base/cip-user.yaml"

    # Fase 2: cuatro nodos, COW de la base, con sus tres discos extra (los del boletín)
    [ "$(llamadas '^virt-install')" -eq 5 ]
    [ "$(llamadas '--os-variant ubuntu24.04')" -eq 5 ]
    local h u i
    for h in server1 server2 server3 server4; do
        dominio_existe "${USUARIO}-$h"
        [ "$(qinfo "$SILO/$h.qcow2" '."backing-filename"')" = "gluster-base.qcow2" ]
        [ "$(qinfo "$SILO/$h.qcow2" '."virtual-size"')" = "42949672960" ]
        for u in vdb vdc vdd; do
            [ -e "$SILO/$h-$u.qcow2" ]
        done
        [ ! -e "$SILO/$h-vde.qcow2" ]
    done
    local linea
    linea="$(grep "^virt-install.*--name ${USUARIO}-server2 " "$MOCK_STATE/log")"
    [ "$(grep -o -- '--disk path=' <<< "$linea" | wc -l | tr -d ' ')" -eq 4 ]
    [[ "$linea" == *"--ram 1024 --vcpus 1"* ]]

    # cloud-init de un nodo: sin apt, con /etc/hosts, xfs y montajes
    local un="$SILO/cloudinit-${USUARIO}-server2/cip-user.yaml"
    grep -q "^package_update: false" "$un"
    grep -q "^manage_etc_hosts: false" "$un"
    refute grep -q "glusterfs-server" "$un"
    grep -q "192.168.7.10 server1" "$un"
    grep -q "192.168.7.13 server4" "$un"
    grep -q "127.0.1.1 server2" "$un"
    grep -q "device: /dev/vdb" "$un"
    grep -q "device: /dev/vdd" "$un"
    refute grep -q "device: /dev/vde" "$un"
    grep -q "filesystem: xfs" "$un"
    # fstab con las mismas líneas que muestra el manual, y montaje en runcmd
    grep -q "/dev/vdc /gluster2 xfs auto,async,nofail 0 0' >> /etc/fstab" "$un"
    grep -q "mkdir -p /gluster1 /gluster2 /gluster3" "$un"
    grep -q -- "- mount -a" "$un"
    refute grep -q "^mounts:" "$un"
    # administrador como en SERVER1: tu clave y sudo sin contraseña
    grep -q "NOPASSWD" "$un"
    grep -q "^ssh_pwauth: false" "$un"
    refute grep -q "lock_passwd" "$un"
    grep -q "instance-id: ${USUARIO}-server2" "$SILO/cloudinit-${USUARIO}-server2/cip-meta.yaml"
    grep -q -- "- 192.168.7.11/24" "$SILO/cloudinit-${USUARIO}-server2/cip-net.yaml"

    # Espera a los cuatro, expulsa sus medios y resume
    for i in 1 2 3 4; do
        assert_output --partial "${USUARIO}-server$i operativa tras"
        [ ! -e "$MOCK_STATE/dominios/${USUARIO}-server$i/iso" ]
    done
    assert_output --regexp "${USUARIO}-server3 +192\.168\.7\.12 +hostname server3"
    assert_output --partial "Discos       : vdb..vdd (3 × 40G) en cada nodo"
    refute_output --partial "sudo la pide"
    assert_output --partial "no borres $SILO/gluster-base.qcow2"
    assert_output --partial "(nodos e imagen base)"
    assert_output --partial "--eliminar server1 server2 server3 server4 gluster-base"
}

@test "clúster con --discos-nodo 7: los siete discos de crea-entorno.sh, solo tres formateados" {
    run bash "$SCRIPT" --gluster-cluster --discos-nodo 7
    assert_success
    local u
    for u in vdb vdc vdd vde vdf vdg vdh; do
        [ -e "$SILO/server3-$u.qcow2" ]
    done
    local linea
    linea="$(grep "^virt-install.*--name ${USUARIO}-server3 " "$MOCK_STATE/log")"
    [ "$(grep -o -- '--disk path=' <<< "$linea" | wc -l | tr -d ' ')" -eq 8 ]
    refute grep -q "device: /dev/vde" "$SILO/cloudinit-${USUARIO}-server3/cip-user.yaml"
    assert_output --partial "vdb, vdc y vdd en xfs, montados en /gluster1 /gluster2 /gluster3; vde..vdh sin formatear"
    run bash "$SCRIPT" --dry-run --prefijo otro --gluster-cluster --discos-nodo 4 --ip-inicial 20
    assert_success
    assert_output --partial "; vde sin formatear."
    run bash "$SCRIPT" --dry-run --gluster-cluster --discos-nodo 2
    assert_failure 13
    run bash "$SCRIPT" --dry-run --gluster-cluster --discos-nodo 8
    assert_failure 13
    run bash "$SCRIPT" --dry-run --gluster-cluster --discos-nodo tres
    assert_failure 13
}

@test "clúster con --imagen debian12: la base es copia COW de Debian y administrador como en SERVER1" {
    run bash "$SCRIPT" --gluster-cluster --imagen debian12
    assert_success
    [ "$(qinfo "$SILO/gluster-base.qcow2" '."backing-filename"')" = "debian12.qcow2" ]
    [ "$(llamadas '--os-variant debian12')" -eq 5 ]
    grep -q "NOPASSWD" "$SILO/cloudinit-${USUARIO}-server1/cip-user.yaml"
    grep -q "^ssh_pwauth: false" "$SILO/cloudinit-${USUARIO}-server1/cip-user.yaml"
    refute_output --partial "sudo la pide"
}

@test "clúster: conflicto con un disco de un nodo, y --limpiar lo resuelve" {
    touch "$SILO/server3-vdd.qcow2"
    run bash "$SCRIPT" --gluster-cluster
    assert_failure 21
    assert_output --partial "server3-vdd.qcow2"
    [ "$(llamadas '^virt-install')" -eq 0 ]

    run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_success
    [ "$(llamadas '^virt-install')" -eq 5 ]
}

@test "clúster con --base: se omite la fase 1 y --limpiar no toca la imagen base" {
    qemu-img create -f qcow2 -b debian12.qcow2 -F qcow2 "$SILO/mibase.qcow2" 40G >/dev/null
    touch "$SILO/server2.qcow2"
    run bash "$SCRIPT" --si --limpiar --gluster-cluster --base mibase.qcow2 </dev/null
    assert_success
    assert_output --partial "Fase 1 de 2: se omite"
    refute_output --partial "Creando la máquina '${USUARIO}-gluster-base'"
    [ "$(llamadas '^virt-install')" -eq 4 ]
    [ "$(llamadas '--os-variant debian12')" -eq 4 ]
    [ -e "$SILO/mibase.qcow2" ]
    [ ! -e "$SILO/gluster-base.qcow2" ]
    local h
    for h in server1 server2 server3 server4; do
        [ "$(qinfo "$SILO/$h.qcow2" '."backing-filename"')" = "mibase.qcow2" ]
    done
    assert_output --partial "no borres $SILO/mibase.qcow2"
}

@test "clúster con --base inexistente o que no es qcow2: error 39" {
    run bash "$SCRIPT" --dry-run --gluster-cluster --base noexiste.qcow2
    assert_failure 39
    echo "hola" > "$SILO/rota.qcow2"
    run bash "$SCRIPT" --dry-run --gluster-cluster --base rota.qcow2
    assert_failure 39
}

@test "--base no puede ser uno de los discos que se van a crear" {
    qemu-img create -f qcow2 "$SILO/server1.qcow2" 1G >/dev/null
    run bash "$SCRIPT" --dry-run --gluster-cluster --base server1.qcow2
    assert_failure 10
    run bash "$SCRIPT" --dry-run --base server1.qcow2 server1
    assert_failure 10
}

@test "clúster: si las IPs .10-.13 caen en el DHCP de la red, error 42 antes de crear nada" {
    quitar_red "${USUARIO}-red"
    definir_red "${USUARIO}-red" 192.168.144.1 255.255.255.0 192.168.144.2 192.168.144.127
    run bash "$SCRIPT" --gluster-cluster
    assert_failure 42
    assert_output --partial "192.168.144.10"
    [ "$(llamadas '^virt-install')" -eq 0 ]
}

@test "clúster: si la base no se apaga, error 70 y rollback de la base" {
    MOCK_SHUTDOWN_NUNCA=1 run bash "$SCRIPT" --gluster-cluster
    assert_failure 70
    assert_output --partial "Si el dominio siguiera ahí: virsh destroy ${USUARIO}-gluster-base; virsh undefine ${USUARIO}-gluster-base --snapshots-metadata --managed-save --checkpoints-metadata"
    assert_output --partial "Deshaciendo"
    refute dominio_existe "${USUARIO}-gluster-base"
    [ ! -e "$SILO/gluster-base.qcow2" ]
    [ ! -e "$SILO/server1.qcow2" ]
}

@test "clúster: si cloud-init falla en la base, error 71, la base se conserva y no hay nodos" {
    MOCK_CI_RESULT=error run bash "$SCRIPT" --gluster-cluster
    assert_failure 71
    dominio_existe "${USUARIO}-gluster-base"
    [ -e "$SILO/gluster-base.qcow2" ]
    refute dominio_existe "${USUARIO}-server1"
    [ ! -e "$SILO/server1.qcow2" ]
}

# Con --limpiar, lo que ya existe se elimina cuando la imagen base nueva está
# lista: si no llega a estarlo, todo sigue como estaba
nodos_y_base_siguen() {
    local h
    for h in server1 server2 server3 server4; do
        dominio_existe "${USUARIO}-$h"
        [ -e "$SILO/$h.qcow2" ] && [ -e "$SILO/$h-vdb.qcow2" ]
        [ "$(qinfo "$SILO/$h.qcow2" '."backing-filename"')" = gluster-base.qcow2 ]
    done
    [ "$(qinfo "$SILO/gluster-base.qcow2" '."backing-filename"')" = noble-server-cloudimg-amd64.img ]
}

@test "--limpiar --gluster-cluster: si cloud-init falla en la base nueva, los nodos y la base de antes siguen; al repetir, se sustituyen" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    local inodo_antes
    inodo_antes="$(ls -i "$SILO/gluster-base.qcow2" | awk '{print $1}')"

    MOCK_CI_RESULT_DE="${USUARIO}-gluster-base:error" run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure 71
    assert_output --partial "(se eliminan cuando la base nueva esté lista: si no llega a estarlo, se conservan)"
    refute_output --partial "dominio ${USUARIO}-server1 eliminado"
    nodos_y_base_siguen
    # La base nueva, a medias, se conserva para examinarla con su nombre provisional
    dominio_existe "${USUARIO}-gluster-base"
    [ -e "$SILO/gluster-base.nueva.qcow2" ]
    assert_output --partial "; rm $SILO/gluster-base.nueva.qcow2"

    # Al repetir, lo que quedó de la base a medias se elimina al empezar, y lo
    # demás cuando la base nueva está lista
    run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_success
    assert_output --partial "disco    $SILO/gluster-base.nueva.qcow2"
    [[ "$output" == *"→ Base lista; se elimina lo que había antes:"*"✔ dominio ${USUARIO}-server1 eliminado"*"Fase 2 de 2"* ]]
    [ ! -e "$SILO/gluster-base.nueva.qcow2" ]
    [ "$(ls -i "$SILO/gluster-base.qcow2" | awk '{print $1}')" != "$inodo_antes" ]
    nodos_y_base_siguen
}

@test "--limpiar --gluster-cluster: si se agota la espera de la base nueva, error 70, lo de antes sigue y no queda el disco provisional" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    MOCK_CI_RUNNING=999 CI_PROVISION_WAIT_TIMEOUT=3 run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure 70
    nodos_y_base_siguen
    refute dominio_existe "${USUARIO}-gluster-base"
    [ ! -e "$SILO/gluster-base.nueva.qcow2" ]
    assert_output --partial "(nada que existiera antes de ejecutar el script se ha tocado)"
}

@test "--limpiar --gluster-cluster: un Ctrl+C mientras se construye la base nueva deja lo de antes como estaba" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    MOCK_VIRT_INSTALL_CTRL_C=1 run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure
    nodos_y_base_siguen
    refute dominio_existe "${USUARIO}-gluster-base"
    [ ! -e "$SILO/gluster-base.nueva.qcow2" ]
}

@test "--examen-glusterfs: si la base nueva no llega a estar lista, los nodos siguen con su instantánea estado_inicial" {
    run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_success
    MOCK_CI_RUNNING=999 CI_PROVISION_WAIT_TIMEOUT=3 run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_failure 70
    local h
    for h in server1 server2 server3 server4; do
        dominio_existe "${USUARIO}-$h"
        [ -e "$MOCK_STATE/dominios/${USUARIO}-$h/instantanea-estado_inicial" ]
        [ -e "$SILO/$h-vdh.qcow2" ]
    done
    [ -e "$SILO/gluster-base.qcow2" ]
    [ ! -e "$SILO/gluster-base.nueva.qcow2" ]
    assert_output --partial "(nada que existiera antes de ejecutar el script se ha tocado)"
    refute_output --partial "se eliminó al empezar"
}

@test "--dry-run --limpiar del clúster avisa de que lo de antes se elimina con la base nueva lista; con --base, no" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    run bash "$SCRIPT" --dry-run --limpiar --gluster-cluster
    assert_success
    assert_output --partial "(se eliminan cuando la base nueva esté lista: si no llega a estarlo, se conservan)"
    assert_output --partial "(--dry-run: no se elimina nada)"
    nodos_y_base_siguen
    run bash "$SCRIPT" --dry-run --limpiar --gluster-cluster --base gluster-base.qcow2
    assert_success
    refute_output --partial "se eliminan cuando la base nueva esté lista"
}

@test "--limpiar --gluster-cluster: si lo de antes deja de poder eliminarse mientras se construye la base, no se elimina nada de ello" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    # Otra máquina empieza a usar un disco de server2 mientras se construye la base
    rm -f "$MOCK_STATE/undefine_otra_hecha"
    MOCK_UNDEFINE_DEFINE="otra:$SILO/server2-vdc.qcow2" run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure 21
    assert_output --partial "server2-vdc.qcow2: lo usa la máquina 'otra'"
    refute_output --partial "dominio ${USUARIO}-server1 eliminado"
    nodos_y_base_siguen
    # La base nueva ya estaba terminada: se conserva con su nombre provisional
    [ -e "$SILO/gluster-base.nueva.qcow2" ]
    assert_output --partial "gluster-base.nueva.qcow2"
}

@test "--limpiar --glusterfs: si la imagen base nueva falla, la anterior sigue; si sale bien, la sustituye" {
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    local inodo_antes
    inodo_antes="$(ls -i "$SILO/gluster-base.qcow2" | awk '{print $1}')"
    MOCK_CI_RUNNING=999 CI_PROVISION_WAIT_TIMEOUT=3 run bash "$SCRIPT" --si --limpiar --glusterfs gluster-base </dev/null
    assert_failure 70
    [ "$(ls -i "$SILO/gluster-base.qcow2" | awk '{print $1}')" = "$inodo_antes" ]
    [ ! -e "$SILO/gluster-base.nueva.qcow2" ]
    run bash "$SCRIPT" --si --limpiar --glusterfs gluster-base </dev/null
    assert_success
    [[ "$output" == *"→ Base lista; se elimina lo que había antes:"*"✔ disco $SILO/gluster-base.qcow2 eliminado"* ]]
    [ ! -e "$SILO/gluster-base.nueva.qcow2" ]
    [ "$(ls -i "$SILO/gluster-base.qcow2" | awk '{print $1}')" != "$inodo_antes" ]
}

@test "--limpiar --gluster-cluster: una copia de la base de antes hecha mientras se construye la nueva impide eliminarla" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    rm -f "$MOCK_STATE/undefine_otra_hecha"
    MOCK_UNDEFINE_COPIA="$SILO/otra.qcow2:gluster-base.qcow2" run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure 21
    assert_output --partial "gluster-base.qcow2: es la imagen base de otra.qcow2, que se conserva"
    refute_output --partial "dominio ${USUARIO}-server1 eliminado"
    assert_output --partial "la imagen base gluster-base.nueva.qcow2 ya estaba terminada y se conserva"
    nodos_y_base_siguen
    [ -e "$SILO/gluster-base.nueva.qcow2" ]
}

@test "--limpiar --gluster-cluster: el disco de una base a medias se elimina al empezar, no se guarda como una base buena" {
    MOCK_CI_RESULT_DE="${USUARIO}-gluster-base:error" run bash "$SCRIPT" --gluster-cluster
    assert_failure 71
    [ -e "$SILO/gluster-base.qcow2" ]
    MOCK_CI_RUNNING=999 CI_PROVISION_WAIT_TIMEOUT=3 run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure 70
    assert_output --partial "    disco $SILO/gluster-base.qcow2"
    refute_output --partial "no se recupera"
    [ ! -e "$SILO/gluster-base.qcow2" ]
    [ ! -e "$SILO/gluster-base.nueva.qcow2" ]
}

@test "--limpiar --gluster-cluster: si la máquina de la base sigue definida y los nodos son copias de su disco, el disco se conserva hasta que la nueva está lista" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    definir_dominio "${USUARIO}-gluster-base" "shut off" "$SILO/gluster-base.qcow2"
    MOCK_CI_RUNNING=999 CI_PROVISION_WAIT_TIMEOUT=3 run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure 70
    nodos_y_base_siguen
    definir_dominio "${USUARIO}-gluster-base" "shut off" "$SILO/gluster-base.qcow2"
    run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_success
    nodos_y_base_siguen
    [ ! -e "$SILO/gluster-base.nueva.qcow2" ]
}

@test "--limpiar --gluster-cluster: si los discos de los nodos no se pueden leer, el de la máquina de la base no se elimina al empezar" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    definir_dominio "${USUARIO}-gluster-base" "shut off" "$SILO/gluster-base.qcow2"
    chmod 000 "$SILO"/server[1-4].qcow2
    MOCK_CI_RUNNING=999 CI_PROVISION_WAIT_TIMEOUT=3 run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure 70
    [ -e "$SILO/gluster-base.qcow2" ]
}

@test "--limpiar --gluster-cluster: si eliminas un nodo de antes en otra terminal mientras se construye la base, la orden sigue" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    rm -f "$MOCK_STATE/undefine_otra_hecha"
    MOCK_UNDEFINE_ELIMINA="${USUARIO}-server2" run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_success
    nodos_y_base_siguen
}

@test "--limpiar --gluster-cluster: si mientras se construye la base un nodo pasa a tener sus discos fuera del silo, no se elimina nada de lo de antes" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    rm -f "$MOCK_STATE/undefine_otra_hecha"
    MOCK_UNDEFINE_DEFINE="${USUARIO}-server3:/home/otro/imagenesMV/server3.qcow2" run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure 21
    assert_output --partial "máquina ${USUARIO}-server3: sus discos no están en tu silo"
    refute_output --partial "dominio ${USUARIO}-server1 eliminado"
    dominio_existe "${USUARIO}-server1"
    dominio_existe "${USUARIO}-server3"
    [ -e "$SILO/gluster-base.nueva.qcow2" ]
}

@test "--limpiar --gluster-cluster: si falla un nodo nuevo, lo de antes ya está eliminado entero y así lo dice" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    rm -f "$MOCK_STATE/virt_install_n"
    MOCK_VIRT_INSTALL_FALLA_EN=3 run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure
    assert_output --partial "    dominio ${USUARIO}-server4"
    refute_output --partial "no se ha llegado a eliminar"
    refute_output --partial "Lo demás que existía antes"
}

@test "--limpiar de una máquina: si la nueva no se puede crear, dice que la de antes ya se ha eliminado" {
    run bash "$SCRIPT" server1
    assert_success
    rm -f "$MOCK_STATE/virt_install_n"
    MOCK_VIRT_INSTALL_FALLA_EN=1 run bash "$SCRIPT" --si --limpiar server1 </dev/null
    assert_failure
    assert_output --partial "ya se ha eliminado lo que existía antes (no se recupera):"
    assert_output --partial "    dominio ${USUARIO}-server1"
}

@test "--limpiar: si se interrumpe cuando la máquina ya está eliminada, no dice que sigue" {
    run bash "$SCRIPT" server1
    assert_success
    MOCK_UNDEFINE_SENAL=INT run bash "$SCRIPT" --si --limpiar server1 </dev/null
    assert_failure 130
    refute dominio_existe "${USUARIO}-server1"
    refute_output --partial "no se ha llegado a eliminar"
    assert_output --partial "    dominio ${USUARIO}-server1"
}

@test "--limpiar --gluster-cluster: si la base de antes desaparece antes de construir la nueva, la nueva no se pierde" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    # Queda la máquina de una base a medias: se elimina al empezar, y en ese
    # momento el alumno borra la base de antes en otra terminal
    MOCK_CI_RESULT_DE="${USUARIO}-gluster-base:error" run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure 71
    rm -f "$MOCK_STATE/undefine_otra_hecha"
    MOCK_UNDEFINE_BORRA="$SILO/gluster-base.qcow2" run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_success
    nodos_y_base_siguen
    [ ! -e "$SILO/gluster-base.nueva.qcow2" ]
}

@test "--limpiar --gluster-cluster: no elimina al empezar un disco provisional del que son copia los nodos" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    # Una base terminada que se conservó con su nombre provisional, y los nodos
    # hechos a partir de ella
    rm -f "$MOCK_STATE/undefine_otra_hecha"
    MOCK_UNDEFINE_DEFINE="otra:$SILO/server2-vdc.qcow2" run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure 21
    rm -rf "$MOCK_STATE/dominios/otra"
    run bash "$SCRIPT" --si --limpiar --gluster-cluster --base gluster-base.nueva.qcow2 </dev/null
    assert_success

    run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure 21
    assert_output --partial "gluster-base.nueva.qcow2: es la imagen base de server"
    assert_output --partial "--eliminar MAQUINA"
    refute_output --partial "✔"
    local h
    for h in server1 server2 server3 server4; do
        dominio_existe "${USUARIO}-$h"
        [ "$(qinfo "$SILO/$h.qcow2" '."backing-filename"')" = gluster-base.nueva.qcow2 ]
    done
    [ -e "$SILO/gluster-base.nueva.qcow2" ]

    # Lo que dice el mensaje funciona
    run bash "$SCRIPT" --si --eliminar server1 server2 server3 server4 </dev/null
    assert_success
    run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_success
    nodos_y_base_siguen
    [ ! -e "$SILO/gluster-base.nueva.qcow2" ]
}

@test "--limpiar --gluster-cluster: con un disco provisional de antes y el disco de un nodo ilegible, no elimina nada y dice cómo seguir" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    MOCK_CI_RESULT_DE="${USUARIO}-gluster-base:error" run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure 71
    assert_output --partial "Lo que ya tenías (las demás máquinas y sus discos) sigue como estaba."
    chmod 000 "$SILO/server1-vdc.qcow2"
    run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure 21
    assert_output --partial "server1-vdc.qcow2: no se puede leer, y podría ser copia de gluster-base.nueva.qcow2"
    assert_output --partial "--eliminar MAQUINA"
    refute_output --partial "✔"
    nodos_y_base_siguen
    [ -e "$SILO/gluster-base.nueva.qcow2" ]
    # Lo que dice el mensaje funciona
    run bash "$SCRIPT" --si --eliminar server1 </dev/null
    assert_success
    run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_success
    nodos_y_base_siguen
}

@test "--limpiar --gluster-cluster: si un nodo de antes no se puede eliminar, dice qué se ha eliminado, qué sigue y dónde queda la base nueva" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    MOCK_UNDEFINE_FALLA_DE="${USUARIO}-server3" run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure 21
    assert_output --partial "No se ha podido eliminar el dominio '${USUARIO}-server3'"
    assert_output --partial "la imagen base gluster-base.nueva.qcow2 ya estaba terminada y se conserva"
    assert_output --partial "    dominio ${USUARIO}-server1"
    assert_output --partial "    dominio ${USUARIO}-server2"
    refute_output --partial "    dominio ${USUARIO}-server4"
    assert_output --partial "al repetir la orden se elimina y se vuelve a construir"
    refute_output --partial "puedes reutilizarla"
    assert_output --partial "La máquina '${USUARIO}-server3' no se ha llegado a eliminar"
    assert_output --partial "Lo demás que existía antes sigue como estaba."
    refute_output --partial "nada que existiera antes"
    [ -e "$SILO/gluster-base.qcow2" ]
    [ -e "$SILO/gluster-base.nueva.qcow2" ]
    # Al repetir la orden, termina
    run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_success
    nodos_y_base_siguen
}

@test "--limpiar: si la máquina no se puede eliminar, dice que puede haber quedado apagada y conserva su disco" {
    run bash "$SCRIPT" server1
    assert_success
    MOCK_UNDEFINE_FALLA_DE="${USUARIO}-server1" run bash "$SCRIPT" --si --limpiar server1 </dev/null
    assert_failure 21
    assert_output --partial "La máquina '${USUARIO}-server1' no se ha llegado a eliminar"
    refute_output --partial "Deshaciendo"
    [ -e "$SILO/server1.qcow2" ]
}

@test "--limpiar --gluster-cluster: un Ctrl+C al eliminar lo de antes dice dónde queda la base nueva" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    MOCK_CORTA="destroy:INT" run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_failure 130
    assert_output --partial "Interrumpido por el usuario."
    assert_output --partial "la imagen base gluster-base.nueva.qcow2 ya estaba terminada y se conserva"
    assert_output --partial "La máquina '${USUARIO}-server1' no se ha llegado a eliminar"
    refute_output --partial "nada que existiera antes"
    nodos_y_base_siguen
    [ -e "$SILO/gluster-base.nueva.qcow2" ]
}

@test "--examen-glusterfs: si solo se han eliminado restos de una base a medias, el deshacer no dice que se ha perdido lo de antes" {
    run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_success
    MOCK_CI_RESULT_DE="${USUARIO}-gluster-base:error" run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_failure 71
    assert_output --partial "Lo que ya tenías (las demás máquinas y sus discos) sigue como estaba."
    assert_output --partial "OJO: la imagen base no ha quedado bien y no se ha creado ningún nodo nuevo. Repite la orden:"
    refute_output --partial "ha quedado a medias"
    MOCK_CI_RUNNING=999 CI_PROVISION_WAIT_TIMEOUT=3 run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_failure 70
    assert_output --partial "(menos estos, que se eliminan al empezar: ${USUARIO}-gluster-base gluster-base.nueva.qcow2)"
    assert_output --partial "De lo que existía antes solo se ha eliminado lo que estorbaba para construir la imagen base:"
    assert_output --partial "    disco $SILO/gluster-base.nueva.qcow2"
    assert_output --partial "Lo demás que existía antes sigue como estaba."
    refute_output --partial "no se recupera"
    refute_output --partial "desde cero"
    dominio_existe "${USUARIO}-server1"
    [ -e "$MOCK_STATE/dominios/${USUARIO}-server1/instantanea-estado_inicial" ]
}

@test "--limpiar --glusterfs: si cloud-init falla en la base nueva, al repetir se rehace y no queda el disco provisional" {
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    MOCK_CI_RESULT_DE="${USUARIO}-gluster-base:error" run bash "$SCRIPT" --si --limpiar --glusterfs gluster-base </dev/null
    assert_failure 71
    [ -e "$SILO/gluster-base.nueva.qcow2" ]
    run bash "$SCRIPT" --si --limpiar --glusterfs gluster-base </dev/null
    assert_success
    [ ! -e "$SILO/gluster-base.nueva.qcow2" ]
    [ -e "$SILO/gluster-base.qcow2" ]
}

@test "clúster con --no-wait: espera a la base pero no a los nodos" {
    run bash "$SCRIPT" --no-wait --gluster-cluster
    assert_success
    [ "$(llamadas "domifaddr ${USUARIO}-gluster-base")" -ge 1 ]
    [ "$(llamadas "domifaddr ${USUARIO}-server1")" -eq 0 ]
    [ "$(llamadas '^virt-install')" -eq 5 ]
}

@test "clúster: --ram y --vcpus sobrescriben los valores por nodo" {
    run bash "$SCRIPT" --dry-run --gluster-cluster --ram 2048 --vcpus 2
    assert_success
    assert_output --partial "2048 MB y 2 vCPU"
}

#############################################
# Casos límite: borrado, validación, red y cloud-init
#############################################

@test "--eliminar-todo no borra la imagen base de una copia que se conserva (aunque sea indirecta)" {
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    # Cadena: gluster-base ← intermedia ← copia, y 'copia' la usa una máquina hecha a mano
    (cd "$SILO" && qemu-img create -f qcow2 -b gluster-base.qcow2 -F qcow2 intermedia.qcow2 >/dev/null \
                && qemu-img create -f qcow2 -b intermedia.qcow2 -F qcow2 copia.qcow2 >/dev/null)
    definir_dominio SERVIDOR-A-MANO running "$SILO/copia.qcow2"
    run bash "$SCRIPT" --si --eliminar-todo </dev/null
    assert_success
    assert_output --partial "copia.qcow2: lo usa la máquina 'SERVIDOR-A-MANO'"
    assert_output --partial "intermedia.qcow2: es la imagen base de copia.qcow2, que se conserva"
    assert_output --partial "gluster-base.qcow2: es la imagen base de intermedia.qcow2, que se conserva"
    [ -e "$SILO/gluster-base.qcow2" ] && [ -e "$SILO/intermedia.qcow2" ] && [ -e "$SILO/copia.qcow2" ]
}

@test "--eliminar conserva la base de un disco que se queda porque lo usa otra máquina" {
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    run bash "$SCRIPT" --base gluster-base.qcow2 server1
    assert_success
    # Otra máquina (otro nombre) usa también server1.qcow2
    definir_dominio "${USUARIO}-copia" running "$SILO/server1.qcow2"
    run bash "$SCRIPT" --si --eliminar server1 gluster-base </dev/null
    assert_success
    assert_output --partial "server1.qcow2: lo usa la máquina '${USUARIO}-copia'"
    assert_output --partial "gluster-base.qcow2: es la imagen base de server1.qcow2, que se conserva"
    [ -e "$SILO/gluster-base.qcow2" ] && [ -e "$SILO/server1.qcow2" ]
    refute dominio_existe "${USUARIO}-server1"
}

@test "sin terminal y sin --si no se elimina nada (error 23); libvirt del sistema" {
    run bash "$SCRIPT" server1
    assert_success
    [ "$(cat "$MOCK_STATE/uri")" = "qemu:///system" ]
    touch "$SILO/mi-copia-seguridad.qcow2"
    run bash "$SCRIPT" --eliminar-todo </dev/null
    assert_failure 23
    assert_output --partial "--si"
    dominio_existe "${USUARIO}-server1"
    [ -e "$SILO/mi-copia-seguridad.qcow2" ] && [ -e "$SILO/server1.qcow2" ]
    run bash "$SCRIPT" --eliminar server1 </dev/null
    assert_failure 23
    dominio_existe "${USUARIO}-server1"
    run bash "$SCRIPT" --limpiar server1 </dev/null
    assert_failure 23
    dominio_existe "${USUARIO}-server1"
    [ "$(llamadas '^virt-install')" -eq 1 ]
    # Aunque el entorno traiga otra (p.ej. qemu:///session), se usa la del sistema
    LIBVIRT_DEFAULT_URI=qemu:///session run bash "$SCRIPT" --listar
    [ "$(cat "$MOCK_STATE/uri")" = "qemu:///system" ]
}

@test "--eliminar y --limpiar no borran un disco que usa una máquina con otro nombre" {
    run bash "$SCRIPT" server1
    assert_success
    run bash "$SCRIPT" --si --eliminar server1 </dev/null
    assert_success
    qemu-img create -f qcow2 "$SILO/server1.qcow2" 1G >/dev/null
    definir_dominio mi-servidor running "$SILO/server1.qcow2"
    run bash "$SCRIPT" --si --eliminar server1 </dev/null
    assert_failure 22
    assert_output --partial "server1.qcow2: lo usa la máquina 'mi-servidor'"
    [ -e "$SILO/server1.qcow2" ]
    run bash "$SCRIPT" --si --limpiar server1 </dev/null
    assert_failure 21
    assert_output --partial "lo usa la máquina 'mi-servidor'"
    [ "$(qinfo "$SILO/server1.qcow2" '."virtual-size"')" = "1073741824" ]
}

@test "con --prefijo no se tocan las máquinas de otro usuario que se llamen igual" {
    # 'demo-server1' es de otro usuario: sus discos no están en este silo
    definir_dominio demo-server1 running /home/otro/imagenesMV/server1.qcow2
    run bash "$SCRIPT" --si --prefijo demo --limpiar server1 </dev/null
    assert_failure 21
    assert_output --partial "sus discos no están en tu silo"
    dominio_existe demo-server1
    run bash "$SCRIPT" --si --prefijo demo --eliminar server1 </dev/null
    assert_failure 22
    assert_output --partial "no la ha creado este script para ti"
    run bash "$SCRIPT" --si --prefijo demo --eliminar-todo </dev/null
    assert_failure 22
    dominio_existe demo-server1
    [ "$(llamadas 'undefine demo-server1')" -eq 0 ]
    run bash "$SCRIPT" --prefijo demo --listar
    assert_output --partial "No tienes máquinas"
}

@test "--examen-glusterfs con un nodo de nombre ocupado por una máquina con los discos fuera del silo: error 21 con la orden completa" {
    definir_dominio "${USUARIO}-server1" running /var/lib/libvirt/images/server1.qcow2
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_failure 21
    assert_output --partial "sus discos no están en tu silo"
    assert_output --partial "virsh destroy ${USUARIO}-server1; virsh undefine ${USUARIO}-server1 --snapshots-metadata --managed-save --checkpoints-metadata"
    dominio_existe "${USUARIO}-server1"
}

@test "--menu --dry-run no crea nada; la contraseña no va en la línea de órdenes" {
    export MOCK_WHIPTAIL="$BATS_TEST_TMPDIR/respuestas"
    printf '%s\n' "0 basica" "0 web" "0 " "0 noble" "0 \"ssh-pass\"" "0 Secreta1" "0" "1" > "$MOCK_WHIPTAIL"
    # Un 'bash' que anota sus argumentos: así se ve qué recibe el proceso hijo
    local bin="$BATS_TEST_TMPDIR/bin"
    mkdir -p "$bin"
    printf '#!%s\necho "$*" >> "%s/argv"\nexec %q "$@"\n' "$BASH" "$MOCK_STATE" "$BASH" > "$bin/bash"
    chmod +x "$bin/bash"
    PATH="$bin:$PATH" run bash "$SCRIPT" --menu --dry-run </dev/null
    assert_success
    assert_output --partial "→ $SCRIPT --dry-run --ssh-pass •••••• web"
    assert_output --partial "MODO SIMULACIÓN"
    refute dominio_existe "${USUARIO}-web"
    [ ! -e "$SILO/web.qcow2" ]
    grep -q -- "--ssh-pass - web" "$MOCK_STATE/argv"
    refute grep -q "Secreta1" "$MOCK_STATE/argv"
    grep -q "password: 'Secreta1'" "$SILO/cloudinit-${USUARIO}-web.dry-run/cip-user.yaml"
}

@test "cloud-init terminado con avisos (código 2) no se da por bueno en la base GlusterFS" {
    MOCK_CI_RESULT=degraded run bash "$SCRIPT" --glusterfs gluster-base
    assert_failure 71
    MOCK_CI_RESULT=degraded run bash "$SCRIPT" server1
    assert_success
    assert_output --partial "informa de errores"
}

@test "--base con la cadena rota (39), sin imagen reconocible (aviso) o con --imagen" {
    (cd "$SILO" && qemu-img create -u -f qcow2 -b no-existe.qcow2 -F qcow2 rota.qcow2 1G >/dev/null)
    run bash "$SCRIPT" --dry-run --base rota.qcow2 server1
    assert_failure 39
    assert_output --partial "backing-chain"
    cp "$SILO/noble-server-cloudimg-amd64.img" "$SILO/mi-noble.qcow2"
    run bash "$SCRIPT" --dry-run --base mi-noble.qcow2 server1
    assert_success
    assert_output --partial "AVISO: no sé de qué imagen sale mi-noble.qcow2"
    assert_output --partial "Ubuntu 24.04 (imagen cloud); variante ubuntu24.04"
    grep -q "NOPASSWD" "$SILO/cloudinit-${USUARIO}-server1.dry-run/cip-user.yaml"
    run bash "$SCRIPT" --dry-run --base mi-noble.qcow2 --imagen debian12 server1
    assert_success
    refute_output --partial "AVISO: no sé"
    assert_output --partial "variante debian12"
}

@test "una clave pública con ': ' en el comentario va entre comillas en el YAML" {
    echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFalsa David: portátil #1" > "$HOME/.ssh/id_rsa.pub"
    run bash "$SCRIPT" --dry-run server1
    assert_success
    grep -qxF "      - 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFalsa David: portátil #1'" "$SILO/cloudinit-${USUARIO}-server1.dry-run/cip-user.yaml"
}

@test "si el DHCP ocupa .10-.13, el clúster propone --ip-inicial, que funciona" {
    quitar_red "${USUARIO}-red"
    definir_red "${USUARIO}-red" 192.168.144.1 255.255.255.0 192.168.144.2 192.168.144.127
    run bash "$SCRIPT" --dry-run --gluster-cluster
    assert_failure 42
    assert_output --partial "--ip-inicial 128"
    refute_output --partial "omitir el parámetro IP"
    run bash "$SCRIPT" --dry-run --gluster-cluster --ip-inicial 200
    assert_success
    assert_output --partial "${USUARIO}-server1  →  192.168.144.200"
    assert_output --partial "${USUARIO}-server4  →  192.168.144.203"
    run bash "$SCRIPT" --dry-run --gluster-cluster --ip-inicial 252
    assert_failure 13
    run bash "$SCRIPT" --dry-run --ip-inicial 20 server1
    assert_failure 10
}

@test "una IP fija que ya tiene otra máquina, o que responde a ping, se rechaza" {
    run bash "$SCRIPT" server1 192.168.7.2
    assert_success
    run bash "$SCRIPT" --dry-run server2 192.168.7.2
    assert_failure 42
    assert_output --partial "ya la tiene asignada tu máquina '${USUARIO}-server1'"
    assert_output --partial "--eliminar server1"
    # Rehacerla con --limpiar, con la misma IP, sí vale (aunque responda a ping)
    echo 192.168.7.2 > "$MOCK_STATE/ping_responde"
    run bash "$SCRIPT" --si --limpiar server1 192.168.7.2 </dev/null
    assert_success
    echo 192.168.7.30 > "$MOCK_STATE/ping_responde"
    run bash "$SCRIPT" --dry-run server3 192.168.7.30
    assert_failure 42
    assert_output --partial "Algo responde ya en la IP '192.168.7.30'"
}

@test "--limpiar rehace una máquina hecha a mano que responde en su IP fija (también un nodo del clúster)" {
    # Hecha a mano, encendida, con su disco en el silo y sin ficheros cloud-init
    qemu-img create -q -f qcow2 "$SILO/server1.qcow2" 1G
    definir_dominio "${USUARIO}-server1" running "$SILO/server1.qcow2"
    echo 192.168.7.2 > "$MOCK_STATE/dominios/${USUARIO}-server1/ip"
    echo 192.168.7.2 > "$MOCK_STATE/ping_responde"
    run bash "$SCRIPT" --si --limpiar --extra-disks server1 192.168.7.2 </dev/null
    assert_success
    refute_output --partial "Algo responde ya"
    [ -e "$SILO/server1-vdg.qcow2" ]
    [[ -d "$SILO/cloudinit-${USUARIO}-server1" ]]
    bash "$SCRIPT" --eliminar --si server1 >/dev/null

    # El clúster, con server1 hecho a mano en la .10
    qemu-img create -q -f qcow2 "$SILO/server1.qcow2" 1G
    definir_dominio "${USUARIO}-server1" running "$SILO/server1.qcow2"
    echo 192.168.7.10 > "$MOCK_STATE/dominios/${USUARIO}-server1/ip"
    echo 192.168.7.10 > "$MOCK_STATE/ping_responde"
    run bash "$SCRIPT" --si --limpiar --gluster-cluster </dev/null
    assert_success
    refute_output --partial "Algo responde ya"
    [[ -d "$SILO/cloudinit-${USUARIO}-server1" ]]
}

@test "si la IP fija responde y es de otra máquina tuya, el error 42 la nombra y da la orden para eliminarla" {
    qemu-img create -q -f qcow2 "$SILO/web.qcow2" 1G
    definir_dominio "${USUARIO}-web" running "$SILO/web.qcow2"
    echo 192.168.7.2 > "$MOCK_STATE/dominios/${USUARIO}-web/ip"
    echo 192.168.7.2 > "$MOCK_STATE/ping_responde"
    run bash "$SCRIPT" --dry-run server1 192.168.7.2
    assert_failure 42
    assert_output --partial "La IP '192.168.7.2' la tiene tu máquina '${USUARIO}-web'"
    assert_output --partial "$SCRIPT --eliminar web"
    refute_output --partial "Elige otra IP"
    # Con otro prefijo, y con un nombre sin guion, que --eliminar no alcanza
    rm -rf "$MOCK_STATE/dominios/${USUARIO}-web"
    definir_dominio demo-web running "$SILO/web.qcow2"
    echo 192.168.7.2 > "$MOCK_STATE/dominios/demo-web/ip"
    run bash "$SCRIPT" --dry-run server1 192.168.7.2
    assert_failure 42
    assert_output --partial "$SCRIPT --prefijo demo --eliminar web"
    rm -rf "$MOCK_STATE/dominios/demo-web"
    definir_dominio web running "$SILO/web.qcow2"
    echo 192.168.7.2 > "$MOCK_STATE/dominios/web/ip"
    run bash "$SCRIPT" --dry-run server1 192.168.7.2
    assert_failure 42
    assert_output --partial "La IP '192.168.7.2' la tiene tu máquina 'web'"
    assert_output --partial "virsh destroy web; virsh undefine web --snapshots-metadata --managed-save --checkpoints-metadata"
    refute_output --partial "--eliminar web"
    # La de otro alumno (sus discos no están en tu silo) no se nombra
    definir_dominio otro-server9 running /home/otro/imagenesMV/server9.qcow2
    echo 192.168.7.30 > "$MOCK_STATE/dominios/otro-server9/ip"
    echo 192.168.7.30 > "$MOCK_STATE/ping_responde"
    run bash "$SCRIPT" --dry-run server1 192.168.7.30
    assert_failure 42
    assert_output --partial "Algo responde ya en la IP '192.168.7.30'"
    refute_output --partial "otro-server9"
}

@test "con --limpiar, la máquina que se rehace no cubre otra IP que empiece igual (.20 no es .2)" {
    qemu-img create -q -f qcow2 "$SILO/server1.qcow2" 1G
    definir_dominio "${USUARIO}-server1" running "$SILO/server1.qcow2"
    echo 192.168.7.20 > "$MOCK_STATE/dominios/${USUARIO}-server1/ip"
    printf '192.168.7.2\n192.168.7.20\n' > "$MOCK_STATE/ping_responde"
    run bash "$SCRIPT" --si --limpiar server1 192.168.7.2 </dev/null
    assert_failure 42
    assert_output --partial "Algo responde ya en la IP '192.168.7.2'"
    [[ -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]]
}

@test "--examen-glusterfs rehace los nodos hechos a mano que responden en su IP; si responde otra cosa, error 42" {
    # Algo que no es de tu silo en la .12: error 42, sin tocar nada
    echo 192.168.7.12 > "$MOCK_STATE/ping_responde"
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_failure 42
    assert_output --partial "Algo responde ya en la IP '192.168.7.12', que es la de '${USUARIO}-server3', y no es ninguna de las máquinas"
    assert_output --partial "virsh destroy NOMBRE; virsh undefine NOMBRE --snapshots-metadata --managed-save --checkpoints-metadata"
    assert_output --partial "avisa a tu profesor"
    [ -z "$(ls "$MOCK_STATE/dominios")" ]

    # server2 hecho a mano, encendido en la .11, con su disco en el silo
    qemu-img create -q -f qcow2 "$SILO/server2.qcow2" 1G
    definir_dominio "${USUARIO}-server2" running "$SILO/server2.qcow2"
    echo 192.168.7.11 > "$MOCK_STATE/dominios/${USUARIO}-server2/ip"
    echo 192.168.7.11 > "$MOCK_STATE/ping_responde"
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_success
    refute_output --partial "Algo responde ya"
    assert_output --partial "--examen-glusterfs: se van a eliminar estos elementos"
    assert_output --partial "${USUARIO}-server2"
    # Lo ha vuelto a crear el script
    [[ -d "$SILO/cloudinit-${USUARIO}-server2" ]]
}

@test "si otro alumno define el mismo nombre durante virt-install, el deshacer no toca su máquina" {
    run bash "$SCRIPT" --prefijo demo server1 </dev/null
    assert_success
    rm -rf "$MOCK_STATE/dominios/demo-server1" "$SILO/demo-server1.qcow2" "$SILO/cloudinit-demo-server1"
    : > "$MOCK_STATE/log"
    MOCK_VIRT_INSTALL_YA_EN_USO_DE=/home/otro/imagenesMV/server1.qcow2 run bash "$SCRIPT" --prefijo demo server1 </dev/null
    assert_failure
    assert_output --partial "dominio 'demo-server1': no lo ha creado esta ejecución"
    [ "$(cat "$MOCK_STATE/dominios/demo-server1/estado")" = running ]
    grep -qx /home/otro/imagenesMV/server1.qcow2 "$MOCK_STATE/dominios/demo-server1/discos"
    run grep -E '^virsh (destroy|undefine) demo-server1' "$MOCK_STATE/log"
    assert_failure
    [[ ! -e "$SILO/demo-server1.qcow2" ]]
}

@test "un disco que aparece mientras se crea el clúster: error 21, sin tocarlo ni sus ficheros cloud-init" {
    mkdir -p "$SILO/cloudinit-${USUARIO}-server2"
    echo de-la-otra > "$SILO/cloudinit-${USUARIO}-server2/notas.txt"
    MOCK_UNDEFINE_CREA="$SILO/server2.qcow2" run bash "$SCRIPT" --gluster-cluster </dev/null
    assert_failure 21
    assert_output --partial "El disco '$SILO/server2.qcow2' acaba de aparecer"
    [ "$(cat "$SILO/server2.qcow2")" = ajeno ]
    [ "$(cat "$SILO/cloudinit-${USUARIO}-server2/notas.txt")" = de-la-otra ]
    [[ ! -e "$SILO/server1.qcow2" ]]
}

@test "una máquina tuya que aparece antes de crear el nodo no se elimina al deshacer" {
    : > "$SILO/a-mano.qcow2"
    MOCK_UNDEFINE_DEFINE="${USUARIO}-server1:$SILO/a-mano.qcow2" run bash "$SCRIPT" --gluster-cluster </dev/null
    assert_failure
    [ "$(cat "$MOCK_STATE/dominios/${USUARIO}-server1/estado")" = running ]
    run grep -E "^virsh (destroy|undefine) ${USUARIO}-server1" "$MOCK_STATE/log"
    assert_failure
    [[ ! -e "$SILO/server1.qcow2" ]]
}

@test "si al deshacer no se puede comprobar de quién es la máquina, no se toca y se conservan sus discos" {
    MOCK_VIRT_INSTALL_FALLA_TARDE=1 MOCK_DOMBLKLIST_FALLA=1 run bash "$SCRIPT" --extra-disks server1 </dev/null
    assert_failure
    assert_output --partial "dominio '${USUARIO}-server1': no se ha podido comprobar si es de esta ejecución"
    refute_output --partial "no lo ha creado esta ejecución"
    assert_output --partial "$SCRIPT --eliminar server1"
    [[ -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]]
    [[ -e "$SILO/server1.qcow2" && -e "$SILO/server1-vdb.qcow2" ]]
}

@test "si al deshacer solo falla la consulta de la definición activa, tampoco se toca la máquina" {
    MOCK_VIRT_INSTALL_FALLA_TARDE=1 MOCK_DOMBLKLIST_ACTIVA_FALLA_DE="${USUARIO}-server1" \
        run bash "$SCRIPT" --extra-disks server1 </dev/null
    assert_failure
    assert_output --partial "dominio '${USUARIO}-server1': no se ha podido comprobar si es de esta ejecución"
    refute_output --partial "no lo ha creado esta ejecución"
    [[ -d "$MOCK_STATE/dominios/${USUARIO}-server1" ]]
    [[ -e "$SILO/server1.qcow2" && -e "$SILO/server1-vdb.qcow2" ]]
}

@test "los discos tienen los permisos que pone qemu-img, también con umask 002" {
    ( umask 002 && bash "$SCRIPT" --extra-disks server1 </dev/null >/dev/null 2>&1 )
    [ "$(ls -l "$SILO/server1.qcow2" | cut -c1-10)" = "-rw-r--r--" ]
    [ "$(ls -l "$SILO/server1-vdb.qcow2" | cut -c1-10)" = "-rw-r--r--" ]
}

@test "si no se puede escribir el disco en el silo, no se culpa a otra ejecución" {
    chmod a-w "$SILO"
    run bash "$SCRIPT" server1 </dev/null
    chmod u+w "$SILO"
    assert_failure
    refute_output --partial "acaba de aparecer"
    [[ ! -e "$SILO/server1.qcow2" ]]
}

@test "--eliminar-todo: si libvirt deja de responder a mitad, error 38 y no se borra ningún disco" {
    run bash "$SCRIPT" server1
    assert_success
    MOCK_LIST_ALL_FALLA=1 run bash "$SCRIPT" --si --eliminar-todo </dev/null
    assert_failure 38
    assert_output --partial "No se ha tocado nada"
    assert_output --partial "Error de libvirt: error: failed to connect to the hypervisor"
    [ -e "$SILO/server1.qcow2" ]
    dominio_existe "${USUARIO}-server1"
}

@test "--eliminar-todo: si no se pueden consultar los discos de otra máquina, error 38 y su disco sigue ahí" {
    qemu-img create -f qcow2 "$SILO/amano.qcow2" 1G >/dev/null
    definir_dominio SERVIDOR-A-MANO running "$SILO/amano.qcow2"
    MOCK_DOMBLKLIST_FALLA_DE=SERVIDOR-A-MANO run bash "$SCRIPT" --si --eliminar-todo </dev/null
    assert_failure 38
    assert_output --partial "SERVIDOR-A-MANO"
    [ -e "$SILO/amano.qcow2" ]
}

@test "--eliminar-todo no borra el disco que otra máquina tiene conectado en caliente" {
    qemu-img create -f qcow2 "$SILO/amano.qcow2" 1G >/dev/null
    qemu-img create -f qcow2 "$SILO/caliente.qcow2" 1G >/dev/null
    definir_dominio SERVIDOR-A-MANO running "$SILO/amano.qcow2"
    echo "$SILO/caliente.qcow2" > "$MOCK_STATE/dominios/SERVIDOR-A-MANO/discos_caliente"
    qemu-img create -f qcow2 "$SILO/suelto.qcow2" 1G >/dev/null
    run bash "$SCRIPT" --si --eliminar-todo </dev/null
    assert_success
    assert_output --partial "caliente.qcow2: lo usa la máquina 'SERVIDOR-A-MANO'"
    [ -e "$SILO/caliente.qcow2" ] && [ -e "$SILO/amano.qcow2" ] && [ ! -e "$SILO/suelto.qcow2" ]
}

@test "--eliminar-todo no borra el disco que otra máquina va a usar al arrancar (conectado con --config)" {
    qemu-img create -f qcow2 "$SILO/amano.qcow2" 1G >/dev/null
    qemu-img create -f qcow2 "$SILO/siguiente.qcow2" 1G >/dev/null
    definir_dominio SERVIDOR-A-MANO running "$SILO/amano.qcow2"
    echo "$SILO/siguiente.qcow2" > "$MOCK_STATE/dominios/SERVIDOR-A-MANO/discos_config"
    qemu-img create -f qcow2 "$SILO/suelto.qcow2" 1G >/dev/null
    run bash "$SCRIPT" --si --eliminar-todo </dev/null
    assert_success
    assert_output --partial "siguiente.qcow2: lo usa la máquina 'SERVIDOR-A-MANO'"
    [ -e "$SILO/siguiente.qcow2" ] && [ ! -e "$SILO/suelto.qcow2" ]
}

@test "--eliminar-todo: si no se puede consultar la definición guardada de otra máquina, error 38 y su disco sigue ahí" {
    qemu-img create -f qcow2 "$SILO/amano.qcow2" 1G >/dev/null
    qemu-img create -f qcow2 "$SILO/siguiente.qcow2" 1G >/dev/null
    definir_dominio SERVIDOR-A-MANO running "$SILO/amano.qcow2"
    echo "$SILO/siguiente.qcow2" > "$MOCK_STATE/dominios/SERVIDOR-A-MANO/discos_config"
    MOCK_DOMBLKLIST_INACTIVE_FALLA_DE=SERVIDOR-A-MANO run bash "$SCRIPT" --si --eliminar-todo </dev/null
    assert_failure 38
    assert_output --partial "qué discos usa la máquina 'SERVIDOR-A-MANO'"
    assert_output --partial "Error de libvirt: error: Timed out"
    [ -e "$SILO/siguiente.qcow2" ] && [ -e "$SILO/amano.qcow2" ]
}

@test "una máquina tuya con una ISO de fuera del silo metida en caliente sigue siendo tuya" {
    qemu-img create -f qcow2 "$SILO/amano.qcow2" 1G >/dev/null
    definir_dominio "${USUARIO}-amano" running "$SILO/amano.qcow2"
    echo "/var/lib/libvirt/images/ubuntu.iso" > "$MOCK_STATE/dominios/${USUARIO}-amano/cdrom_caliente"
    run bash "$SCRIPT" --listar
    assert_success
    assert_output --regexp "${USUARIO}-amano +en ejecución .*amano\.qcow2"
    run bash "$SCRIPT" --si --eliminar amano </dev/null
    assert_success
    refute dominio_existe "${USUARIO}-amano"
    [ ! -e "$SILO/amano.qcow2" ]
}

@test "una máquina con un disco de fuera del silo conectado en caliente no cuenta como tuya" {
    qemu-img create -f qcow2 "$SILO/amano.qcow2" 1G >/dev/null
    definir_dominio "${USUARIO}-amano" running "$SILO/amano.qcow2"
    echo "/var/lib/libvirt/images/otro.qcow2" > "$MOCK_STATE/dominios/${USUARIO}-amano/discos_caliente"
    run bash "$SCRIPT" --listar
    refute_output --partial "${USUARIO}-amano"
    run bash "$SCRIPT" --si --eliminar amano </dev/null
    assert_output --partial "máquina ${USUARIO}-amano: sus discos no están en tu silo"
    dominio_existe "${USUARIO}-amano"
    [ -e "$SILO/amano.qcow2" ]
}

@test "--eliminar-todo no borra el disco con espacios en el nombre que usa otra máquina" {
    qemu-img create -f qcow2 "$SILO/mi disco.qcow2" 1G >/dev/null
    definir_dominio SERVIDOR-A-MANO "shut off" "$SILO/mi disco.qcow2"
    qemu-img create -f qcow2 "$SILO/suelto.qcow2" 1G >/dev/null
    run bash "$SCRIPT" --si --eliminar-todo </dev/null
    assert_success
    assert_output --partial "mi disco.qcow2: lo usa la máquina 'SERVIDOR-A-MANO'"
    [ -e "$SILO/mi disco.qcow2" ] && [ ! -e "$SILO/suelto.qcow2" ]
}

@test "--listar y --eliminar: los discos de una máquina con espacios en el nombre o conectados en caliente" {
    qemu-img create -f qcow2 "$SILO/mi disco.qcow2" 1G >/dev/null
    qemu-img create -f qcow2 "$SILO/caliente.qcow2" 1G >/dev/null
    definir_dominio "${USUARIO}-amano" running "$SILO/mi disco.qcow2"
    echo "$SILO/caliente.qcow2" > "$MOCK_STATE/dominios/${USUARIO}-amano/discos_caliente"
    run bash "$SCRIPT" --listar
    assert_success
    assert_output --regexp "${USUARIO}-amano +en ejecución .*mi disco\.qcow2 \+ 1 discos extra"
    refute_output --partial "caliente.qcow2"
    run bash "$SCRIPT" --si --eliminar amano </dev/null
    assert_success
    refute dominio_existe "${USUARIO}-amano"
    [ ! -e "$SILO/mi disco.qcow2" ] && [ ! -e "$SILO/caliente.qcow2" ]
}

@test "--eliminar no borra una imagen base si no puede leer de qué es copia otro disco" {
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    (cd "$SILO" && qemu-img create -f qcow2 -b gluster-base.qcow2 -F qcow2 copia.qcow2 >/dev/null)
    chmod 000 "$SILO/copia.qcow2"
    run bash "$SCRIPT" --si --eliminar gluster-base </dev/null
    chmod 644 "$SILO/copia.qcow2"
    assert_failure 38
    assert_output --partial "copia.qcow2"
    assert_output --partial "No se ha eliminado nada"
    [ -e "$SILO/gluster-base.qcow2" ] && [ -e "$SILO/copia.qcow2" ]
}

@test "un disco que no se puede leer y que se elimina no lo impide" {
    run bash "$SCRIPT" server1
    assert_success
    chmod 000 "$SILO/server1.qcow2"
    run bash "$SCRIPT" --si --eliminar server1 </dev/null
    assert_success
    refute dominio_existe "${USUARIO}-server1"
    [ ! -e "$SILO/server1.qcow2" ]
}

@test "--eliminar-todo: un disco suelto que no se puede leer para la eliminación (podría ser copia de otro)" {
    run bash "$SCRIPT" server1
    assert_success
    qemu-img create -f qcow2 "$SILO/suelto.qcow2" 1G >/dev/null
    chmod 000 "$SILO/suelto.qcow2"
    run bash "$SCRIPT" --si --eliminar-todo </dev/null
    chmod 644 "$SILO/suelto.qcow2"
    assert_failure 38
    assert_output --partial "suelto.qcow2"
    [ -e "$SILO/server1.qcow2" ] && [ -e "$SILO/suelto.qcow2" ]
    dominio_existe "${USUARIO}-server1"
}

@test "una máquina que desaparece entre la lista y la consulta de sus discos se salta" {
    run bash "$SCRIPT" server1
    assert_success
    MOCK_LIST_FANTASMA=YA-NO-ESTA run bash "$SCRIPT" --si --eliminar server1 </dev/null
    assert_success
    refute dominio_existe "${USUARIO}-server1"
    [ ! -e "$SILO/server1.qcow2" ]
}

@test "--eliminar-todo: si fallan a la vez los discos y la ficha de otra máquina, error 38 y su disco sigue ahí" {
    qemu-img create -f qcow2 "$SILO/amano.qcow2" 1G >/dev/null
    definir_dominio SERVIDOR-A-MANO running "$SILO/amano.qcow2"
    MOCK_DOMBLKLIST_FALLA_DE=SERVIDOR-A-MANO MOCK_DOMINFO_FALLA_DE=SERVIDOR-A-MANO \
        run bash "$SCRIPT" --si --eliminar-todo </dev/null
    assert_failure 38
    assert_output --partial "Error de libvirt: error: Timed out during operation"
    [ -e "$SILO/amano.qcow2" ]
}

@test "al repetir una máquina sin --limpiar, un disco ilegible del silo no cambia el error 21" {
    run bash "$SCRIPT" server1
    assert_success
    qemu-img create -f qcow2 "$SILO/suelto.qcow2" 1G >/dev/null
    chmod 000 "$SILO/suelto.qcow2"
    run bash "$SCRIPT" server1 </dev/null
    chmod 644 "$SILO/suelto.qcow2"
    assert_failure 21
    refute_output --partial "suelto.qcow2"
}

@test "un disco ilegible que no tiene que ver no impide eliminar una máquina si no se borra ningún disco" {
    run bash "$SCRIPT" server1
    assert_success
    definir_dominio "${USUARIO}-copia" running "$SILO/server1.qcow2"
    qemu-img create -f qcow2 "$SILO/suelto.qcow2" 1G >/dev/null
    chmod 000 "$SILO/suelto.qcow2"
    run bash "$SCRIPT" --si --eliminar server1 </dev/null
    chmod 644 "$SILO/suelto.qcow2"
    assert_success
    refute dominio_existe "${USUARIO}-server1"
    [ -e "$SILO/server1.qcow2" ]
}

@test "un disco que otra ejecución elimina mientras se lee no impide eliminar" {
    run bash "$SCRIPT" server1
    assert_success
    qemu-img create -f qcow2 "$SILO/otro.qcow2" 1G >/dev/null
    local real bin="$BATS_TEST_TMPDIR/bin-qemu"
    real="$(command -v qemu-img)"
    mkdir -p "$bin"
    printf '%s\n' '#!/usr/bin/env bash' \
        'for a in "$@"; do if [[ "$a" == */otro.qcow2 ]]; then rm -f "$a"; echo "Could not open $a" >&2; exit 1; fi; done' \
        "exec \"$real\" \"\$@\"" > "$bin/qemu-img"
    chmod +x "$bin/qemu-img"
    PATH="$bin:$PATH" run bash "$SCRIPT" --si --eliminar server1 </dev/null
    assert_success
    [ ! -e "$SILO/server1.qcow2" ]
}

@test "el error de un disco dañado da su error y cómo eliminarlo" {
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    (cd "$SILO" && qemu-img create -f qcow2 -b gluster-base.qcow2 -F qcow2 roto.qcow2 >/dev/null)
    head -c 100 "$SILO/roto.qcow2" > "$SILO/roto.tmp" && mv "$SILO/roto.tmp" "$SILO/roto.qcow2"
    run bash "$SCRIPT" --si --eliminar gluster-base </dev/null
    assert_failure 38
    assert_output --partial "roto.qcow2' (qemu-img info: qemu-img: Could not open"
    assert_output --partial "$SCRIPT --eliminar roto"
    [ -e "$SILO/gluster-base.qcow2" ]
    run bash "$SCRIPT" --si --eliminar roto </dev/null
    assert_success
    [ ! -e "$SILO/roto.qcow2" ] && [ -e "$SILO/gluster-base.qcow2" ]
}

@test "el disco ilegible de una máquina encendida no impide eliminar: libvirt dice de qué es copia" {
    qemu-img create -f qcow2 "$SILO/amano.qcow2" 1G >/dev/null
    definir_dominio SERVIDOR-A-MANO running "$SILO/amano.qcow2"
    echo "$SILO/amano.qcow2" > "$MOCK_STATE/dominios/SERVIDOR-A-MANO/cadena"
    chmod 000 "$SILO/amano.qcow2"
    qemu-img create -f qcow2 "$SILO/suelto.qcow2" 1G >/dev/null
    run bash "$SCRIPT" --si --eliminar suelto </dev/null
    chmod 644 "$SILO/amano.qcow2"
    assert_success
    [ ! -e "$SILO/suelto.qcow2" ] && [ -e "$SILO/amano.qcow2" ]
}

@test "la imagen base de un disco ilegible de una máquina encendida se conserva, por lo que dice libvirt" {
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    (cd "$SILO" && qemu-img create -f qcow2 -b gluster-base.qcow2 -F qcow2 copia.qcow2 >/dev/null)
    definir_dominio SERVIDOR-A-MANO running "$SILO/copia.qcow2"
    echo "$SILO/copia.qcow2 $SILO/gluster-base.qcow2 $SILO/noble-server-cloudimg-amd64.img" \
        > "$MOCK_STATE/dominios/SERVIDOR-A-MANO/cadena"
    chmod 000 "$SILO/copia.qcow2"
    run bash "$SCRIPT" --si --eliminar gluster-base </dev/null
    chmod 644 "$SILO/copia.qcow2"
    assert_output --partial "gluster-base.qcow2: es la imagen base de copia.qcow2, que se conserva"
    refute_output --partial "No se ha podido leer"
    [ -e "$SILO/gluster-base.qcow2" ] && [ -e "$SILO/copia.qcow2" ]
}

@test "si libvirt no da la cadena de un disco ilegible (la máquina se apaga mientras se consulta), error 38 y la imagen base sigue ahí" {
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    (cd "$SILO" && qemu-img create -f qcow2 -b gluster-base.qcow2 -F qcow2 copia.qcow2 >/dev/null)
    definir_dominio SERVIDOR-A-MANO running "$SILO/copia.qcow2"
    chmod 000 "$SILO/copia.qcow2"
    run bash "$SCRIPT" --si --eliminar gluster-base </dev/null
    chmod 644 "$SILO/copia.qcow2"
    assert_failure 38
    assert_output --partial "No se ha podido leer el disco '$SILO/copia.qcow2'"
    [ -e "$SILO/gluster-base.qcow2" ] && [ -e "$SILO/copia.qcow2" ]
}

@test "si todos los discos se pueden leer, no se consulta la cadena a libvirt" {
    qemu-img create -f qcow2 "$SILO/amano.qcow2" 1G >/dev/null
    definir_dominio SERVIDOR-A-MANO running "$SILO/amano.qcow2"
    qemu-img create -f qcow2 "$SILO/suelto.qcow2" 1G >/dev/null
    : > "$MOCK_STATE/log"
    run bash "$SCRIPT" --si --eliminar suelto </dev/null
    assert_success
    [ ! -e "$SILO/suelto.qcow2" ]
    run grep -c '^virsh dumpxml' "$MOCK_STATE/log"
    assert_output "0"
}

@test "la cadena de un dumpxml: solo los discos, cerrada por libvirt, sin la copia de bloque y con las rutas en claro" {
    # shellcheck source=/dev/null
    source <(sed -n '/^cadenas_de_dumpxml() {/,/^}/p' "$REPO_DIR/lib/limpieza.sh")
    run cadenas_de_dumpxml <<'XML'
<domain type='kvm' id='7'>
  <devices>
    <disk type='file' device='disk'>
      <driver name='qemu' type='qcow2'/>
      <source file='/s/a&amp;b.qcow2' index='3'>
        <seclabel model='dac' relabel='no'/>
      </source>
      <backingStore type='file' index='4'>
        <format type='qcow2'/>
        <source file='/s/l&apos;base.qcow2'/>
        <backingStore/>
      </backingStore>
      <mirror type='file' file='/s/destino.qcow2' format='qcow2' job='copy'>
        <format type='qcow2'/>
        <source file='/s/destino.qcow2'/>
      </mirror>
      <target dev='vda' bus='virtio'/>
    </disk>
    <disk type='file' device='cdrom'>
      <source file='/s/cloudinit.iso' index='1'/>
      <backingStore/>
    </disk>
    <disk type='file' device='disk'>
      <source file='/s/sin-cadena.qcow2'/>
      <target dev='vdb' bus='virtio'/>
    </disk>
  </devices>
</domain>
XML
    assert_success
    assert_output "$(printf '%s\t%s\n%s\t' "/s/a&b.qcow2" "/s/l'base.qcow2" "/s/l'base.qcow2")"
}

@test "--base no admite el disco de una máquina apagada" {
    run bash "$SCRIPT" server1
    assert_success
    run virsh shutdown "${USUARIO}-server1"
    run bash "$SCRIPT" --dry-run --base server1.qcow2 server2
    assert_failure 39
    assert_output --partial "es el disco de la máquina '${USUARIO}-server1'"
}

@test "números con ceros a la izquierda se leen en decimal" {
    run bash "$SCRIPT" --dry-run --tam 080G --ram 0900 --vcpus 02 server1 192.168.7.020
    assert_success
    refute_output --partial "value too great"
    assert_output --partial "IP      : 192.168.7.20, disponible"
    assert_output --partial "Recursos: 900 MB y 2 vCPU"
    assert_output --partial "(copia COW de noble-server-cloudimg-amd64.img, 80G)"
    grep -q -- "- 192.168.7.20/24" "$SILO/cloudinit-${USUARIO}-server1.dry-run/cip-net.yaml"
    run bash "$SCRIPT" --dry-run --gluster-cluster --discos-nodo 07
    assert_success
    run bash "$SCRIPT" --dry-run --tam 08G server1
    assert_success
    assert_output --partial "(copia COW de noble-server-cloudimg-amd64.img, 8G)"
    run bash "$SCRIPT" --dry-run --tam 0G server1
    assert_failure 15
}

@test "una red con DHCPv6 no rompe nada" {
    quitar_red "${USUARIO}-red"
    {
        echo "<network>"
        echo "  <name>${USUARIO}-red</name>"
        echo "  <ip family='ipv6' address='fd00::1' prefix='64'>"
        echo "    <dhcp><range start='fd00::100' end='fd00::1ff'/><host name='x' ip='fd00::5'/></dhcp>"
        echo "  </ip>"
        echo "  <ip address='192.168.7.1' netmask='255.255.255.0'>"
        echo "    <dhcp><range start='192.168.7.128' end='192.168.7.254'/></dhcp>"
        echo "  </ip>"
        echo "</network>"
    } > "$MOCK_STATE/red-${USUARIO}-red.xml"
    echo "${USUARIO}-red" >> "$MOCK_STATE/redes.txt"
    run bash "$SCRIPT" --dry-run server1 192.168.7.2
    assert_success
    run bash "$SCRIPT" --dry-run server1 192.168.7.130
    assert_failure 42
}

@test "mensajes de --user-pass, de la base que ya existe y de la clave pública" {
    run bash "$SCRIPT" --user-pass x server1
    assert_failure 12
    assert_output --partial "por consola entra root"
    refute_output --partial "'administrador' ya tiene contraseña"
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    run bash "$SCRIPT" --dry-run --gluster-cluster
    assert_failure 21
    assert_output --partial "--gluster-cluster --base gluster-base.qcow2"
    echo "esto no es una clave" > "$HOME/.ssh/id_rsa.pub"
    run bash "$SCRIPT" --dry-run server1
    assert_failure 31
    assert_output --partial "no contiene una clave pública"
    refute_output --partial "1 líneas"
}

@test "los fuentes funcionan sin generar el script (src/main.sh carga todas las librerías)" {
    run bash "$REPO_DIR/src/main.sh" --listar
    assert_success
    assert_output --partial "Discos del silo sin máquina"
}

@test "las variables de entorno de espera llevan prefijo y se validan" {
    CI_PROVISION_POLL_SECS=x run bash "$SCRIPT" --dry-run server1
    assert_failure 13
    assert_output --partial "CI_PROVISION_POLL_SECS"
    CI_PROVISION_WAIT_TIMEOUT=abc run bash "$SCRIPT" --dry-run server1
    assert_failure 13
    # Las de nombre genérico ya no se leen
    WAIT_TIMEOUT=abc POLL_SECS=x run bash "$SCRIPT" --dry-run server1
    assert_success
}

@test "el instance-id es nuevo en cada creación" {
    run bash "$SCRIPT" --dry-run server1
    assert_success
    grep -qE "^instance-id: ${USUARIO}-server1-[0-9]{14}$" "$SILO/cloudinit-${USUARIO}-server1.dry-run/cip-meta.yaml"
}

@test "el asistente rechaza nombres que empiezan por '-' y la ficha respeta --prefijo" {
    export MOCK_WHIPTAIL="$BATS_TEST_TMPDIR/respuestas"
    printf '%s\n' "0 basica" "0 -h" "0" "1" > "$MOCK_WHIPTAIL"
    run bash "$SCRIPT" --menu </dev/null
    assert_success
    grep -q -- "El nombre '-h' no es válido" "$MOCK_STATE/log"
    [ "$(llamadas '^virt-install')" -eq 0 ]
    run bash "$SCRIPT" --prefijo demo server1
    assert_success
    printf '%s\n' "0 listar" "0 m:demo-server1" "0" "1" "1" > "$MOCK_WHIPTAIL"
    run bash "$SCRIPT" --prefijo demo --menu </dev/null
    assert_success
    grep -q -- "--prefijo demo --eliminar server1" "$MOCK_STATE/log"
}

@test "los nodos de ubuntu-base avisan de la contraseña común" {
    run bash "$SCRIPT" --gluster-cluster --imagen ubuntu-base --no-wait
    assert_success
    assert_output --partial "AVISO: 'administrador' conserva la contraseña de ubuntu-base"
    run bash "$SCRIPT" --si --limpiar --gluster-cluster --no-wait </dev/null
    assert_success
    refute_output --partial "conserva la contraseña de ubuntu-base"
}

@test "la descarga se comprueba con la suma publicada; la copia compartida evita descargar" {
    rm -f "$SILO/noble-server-cloudimg-amd64.img"
    MOCK_SUMAS_MAL=1 run bash "$SCRIPT" --no-wait server1
    assert_failure 37
    assert_output --partial "no coincide con la suma publicada"
    [ ! -e "$SILO/noble-server-cloudimg-amd64.img" ]
    [ -z "$(ls "$SILO" | grep descargando || true)" ]
    MOCK_SUMAS_FALLA=1 run bash "$SCRIPT" --no-wait server1
    assert_success
    assert_output --partial "AVISO: no se ha podido descargar"
    [ -e "$SILO/noble-server-cloudimg-amd64.img" ]
    # Con la imagen en el directorio compartido, se copia y no se descarga nada
    run bash "$SCRIPT" --si --eliminar server1 </dev/null
    mv "$SILO/noble-server-cloudimg-amd64.img" "$CI_PROVISION_DIR_COMPARTIDO/"
    : > "$MOCK_STATE/log"
    run bash "$SCRIPT" --dry-run server1
    assert_output --partial "se copiará de $CI_PROVISION_DIR_COMPARTIDO/noble-server-cloudimg-amd64.img"
    run bash "$SCRIPT" --no-wait server1
    assert_success
    assert_output --partial "Se copia de"
    [ "$(llamadas '^wget')" -eq 0 ]
    [ -e "$SILO/noble-server-cloudimg-amd64.img" ]
}

@test "el rollback quita también los ficheros cloud-init" {
    MOCK_VIRT_INSTALL_FALLA=1 run bash "$SCRIPT" server1
    assert_failure
    [ ! -d "$SILO/cloudinit-${USUARIO}-server1" ]
    assert_output --partial "ficheros cloud-init"
}

@test "si la ISO sigue también en la definición persistente, se expulsa de las dos" {
    MOCK_ISO_PERSISTENTE=1 run bash "$SCRIPT" server1
    assert_success
    assert_output --partial "Medio de cloud-init expulsado"
    [ ! -e "$MOCK_STATE/dominios/${USUARIO}-server1/iso" ]
    [ ! -e "$MOCK_STATE/dominios/${USUARIO}-server1/iso_persistente" ]
}

@test "--listar lee cada disco del silo una sola vez" {
    local i
    for i in $(seq 1 15); do
        qemu-img create -f qcow2 "$SILO/suelto$i.qcow2" 1G >/dev/null
    done
    # Un qemu-img que cuenta sus llamadas
    local bin="$BATS_TEST_TMPDIR/bin" real
    real="$(command -v qemu-img)"
    mkdir -p "$bin"
    printf '#!/bin/sh\necho x >> "%s/qemu-img.n"\nexec "%s" "$@"\n' "$MOCK_STATE" "$real" > "$bin/qemu-img"
    chmod +x "$bin/qemu-img"
    PATH="$bin:$PATH" run bash "$SCRIPT" --listar
    assert_success
    assert_output --partial "suelto15.qcow2"
    # 17 ficheros (15 sueltos y las dos imágenes cloud): antes eran cientos de llamadas
    [ "$(wc -l < "$MOCK_STATE/qemu-img.n")" -le 20 ]
}

#############################################
# Reinicio en frío al terminar (grabación del boletín 2, 19-oct)
#############################################

@test "reinicio en frío: la máquina acaba con on_reboot=restart en la definición en ejecución" {
    run bash "$SCRIPT" --extra-disks server1 192.168.7.2
    assert_success
    # Orden: espera a cloud-init, expulsa el medio, apaga, arranca y comprueba
    local orden
    orden="$(grep -nE "change-media ${USUARIO}-server1|shutdown ${USUARIO}-server1|start ${USUARIO}-server1|dumpxml ${USUARIO}-server1" "$MOCK_STATE/log" | cut -d: -f2 | cut -d' ' -f2 | uniq | tr '\n' ' ')"
    [ "$orden" = "change-media shutdown start dumpxml " ]
    assert_output --partial "${USUARIO}-server1 reiniciada"
    run virsh dumpxml "${USUARIO}-server1"
    assert_output --partial "<on_reboot>restart</on_reboot>"
    run virsh domstate "${USUARIO}-server1"
    assert_output "running"
}

@test "reinicio en frío: también en los cuatro nodos del clúster" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    local i
    for i in 1 2 3 4; do
        [ "$(llamadas "^virsh start ${USUARIO}-server$i$")" -eq 1 ]
        run virsh dumpxml "${USUARIO}-server$i"
        assert_output --partial "<on_reboot>restart</on_reboot>"
    done
    # La base no se vuelve a arrancar: se elimina
    [ "$(llamadas "^virsh start ${USUARIO}-gluster-base")" -eq 0 ]
}

@test "reinicio en frío: no se hace si cloud-init no ha terminado (--no-wait o tiempo agotado), y se avisa" {
    run bash "$SCRIPT" --no-wait server1
    assert_success
    [ "$(llamadas '^virsh start')" -eq 0 ]
    assert_output --partial "se apagan en su primer reinicio"
    run virsh dumpxml "${USUARIO}-server1"
    assert_output --partial "<on_reboot>destroy</on_reboot>"
    MOCK_CI_RUNNING=999 CI_PROVISION_WAIT_TIMEOUT=3 run bash "$SCRIPT" server2
    assert_success
    [ "$(llamadas '^virsh start')" -eq 0 ]
    assert_output --partial "se apagan en su primer reinicio"
}

@test "reinicio en frío: si la máquina no se apaga, se avisa y no se da por fallida" {
    MOCK_SHUTDOWN_NUNCA=1 run bash "$SCRIPT" server1
    assert_success
    assert_output --partial "se apagan en su primer reinicio: ${USUARIO}-server1"
    [ "$(llamadas '^virsh start')" -eq 0 ]
    dominio_existe "${USUARIO}-server1"
}

#############################################
# --examen-glusterfs: la infraestructura de los controles de GlusterFS
#############################################

# Ficheros cloud-init, discos y órdenes de virt-install que ha dejado una
# orden, sin lo que cambia en cada ejecución
huella() {
    ( cd "$SILO" && ls && cat cloudinit-*/* ) | grep -v "instance-id"
    # Si ya había una base, la nueva se construye con un nombre provisional y
    # al final pasa a llamarse como la anterior: el resultado es el mismo
    grep "^virt-install" "$MOCK_STATE/log" | sed 's/gluster-base\.nueva\.qcow2/gluster-base.qcow2/g'
}

@test "--examen-glusterfs: cuatro nodos con siete discos, tres formateados" {
    run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "Infraestructura GlusterFS creada (--examen-glusterfs)"
    assert_output --partial "vdb..vdh (7 × 40G) en cada nodo"
    assert_output --partial "vdb, vdc y vdd en xfs, montados en /gluster1 /gluster2 /gluster3; vde..vdh sin formatear"
    assert_output --partial "1024 MB / 1 por nodo"
    local n u linea ip=10
    for n in server1 server2 server3 server4; do
        dominio_existe "${USUARIO}-$n"
        linea="$(grep "^virt-install.*--name ${USUARIO}-$n " "$MOCK_STATE/log")"
        [ "$(grep -o -- '--disk path=' <<< "$linea" | wc -l | tr -d ' ')" -eq 8 ]
        for u in vdb vdc vdd vde vdf vdg vdh; do
            [ -e "$SILO/$n-$u.qcow2" ]
        done
        grep -q "device: /dev/vdd" "$SILO/cloudinit-${USUARIO}-$n/cip-user.yaml"
        run grep -c "/dev/vde" "$SILO/cloudinit-${USUARIO}-$n/cip-user.yaml"
        assert_output "0"
        grep -q "192.168.7.$ip/24" "$SILO/cloudinit-${USUARIO}-$n/cip-net.yaml"
        ip=$((ip + 1))
    done
    # La base se construye de cero y su dominio no queda
    [ -e "$SILO/gluster-base.qcow2" ]
    refute dominio_existe "${USUARIO}-gluster-base"
}

@test "--examen-glusterfs: tras el reinicio en frío los deja apagados, con la instantánea estado_inicial" {
    run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "Estado       : apagados, cada uno con la instantánea estado_inicial (recién creado)"
    assert_output --partial "for n in server1 server2 server3 server4; do virsh start ${USUARIO}-\$n; done"
    assert_output --partial "for n in server1 server2 server3 server4; do virsh snapshot-revert ${USUARIO}-\$n estado_inicial; done"
    refute_output --partial "AVISO"
    refute_output --partial "OJO"
    refute_output --partial "Para tenerla en todos"
    # La instantánea la toma el script: no se invita a tomarla antes
    assert_output --partial "✔ Medio de cloud-init expulsado de ${USUARIO}-server1."
    refute_output --partial "ya puedes tomar instantáneas"
    local n d ultimo_start instantanea
    for n in server1 server2 server3 server4; do
        d="$MOCK_STATE/dominios/${USUARIO}-$n"
        assert_equal "$(cat "$d/estado")" "shut off"
        # Tomada con la máquina apagada, y después del reinicio en frío
        assert_equal "$(cat "$d/instantanea-estado_inicial")" "shut off"
        ultimo_start="$(grep -n "^virsh start ${USUARIO}-$n\$" "$MOCK_STATE/log" | tail -1 | cut -d: -f1)"
        instantanea="$(grep -n "^virsh snapshot-create-as ${USUARIO}-$n estado_inicial " "$MOCK_STATE/log" | cut -d: -f1)"
        [ -n "$ultimo_start" ] && [ "$instantanea" -gt "$ultimo_start" ]
        grep -q "^virsh snapshot-create-as ${USUARIO}-$n estado_inicial .* --atomic\$" "$MOCK_STATE/log"
        # Sin la ISO de cloud-init en ninguna de las dos definiciones
        run virsh domblklist "${USUARIO}-$n" --inactive
        refute_output --partial "cloudinit.iso"
    done
    # Repetirla elimina también las instantáneas (undefine --snapshots-metadata)
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "dominio ${USUARIO}-server1 eliminado"
    assert_equal "$(grep -c "snapshot-create-as" "$MOCK_STATE/log")" 8
    # Y --eliminar se lleva los nodos con sus instantáneas y sus siete discos
    run bash "$SCRIPT" --si --eliminar server1 server2 server3 server4 gluster-base </dev/null
    assert_success
    run find "$SILO" -name "server*" -o -name "gluster-base*"
    assert_output ""
}

@test "--examen-glusterfs: server4 lleva además Podman; los demás nodos y la base, no" {
    run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "Podman       : instalado en server4"
    local n u
    for n in server1 server2 server3 server4 gluster-base; do
        u="$SILO/cloudinit-${USUARIO}-$n/cip-user.yaml"
        if [ "$n" = server4 ]; then
            grep -qx "package_update: true" "$u"
            grep -qx "  - podman" "$u"
            # Y el resto del nodo, igual que los demás
            grep -qx "manage_etc_hosts: false" "$u"
            grep -q "device: /dev/vdd" "$u"
        else
            run grep -c "podman" "$u"
            assert_output "0"
        fi
    done
    # La orden larga no lo instala ni lo menciona
    run bash "$SCRIPT" --si --limpiar --gluster-cluster --discos-nodo 7 </dev/null
    assert_success
    refute_output --partial "odman"
    run grep -c "podman" "$SILO/cloudinit-${USUARIO}-server4/cip-user.yaml"
    assert_output "0"
}

@test "--examen-glusterfs y cloud-init falla en server4: no da Podman por instalado" {
    MOCK_CI_RESULT_DE="${USUARIO}-server4:error" run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "cloud-init informa de errores"
    refute_output --partial "Podman       : instalado"
    assert_output --partial "Podman       : en server4, sin confirmar (no consta que cloud-init haya terminado"
    assert_output --partial "compruébalo dentro con: podman --version"
    assert_output --partial "hostname server4  OJO: cloud-init informó de errores, y la instantánea lo guarda así"
    assert_output --partial "Para tenerlos todos bien, lo más seguro es repetir la orden"
}

@test "--examen-glusterfs y cloud-init falla en un nodo: lo marca con OJO y propone repetir la orden" {
    MOCK_CI_RESULT_DE="${USUARIO}-server2:error" run bash "$SCRIPT" --ram 2048 --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "hostname server2  OJO: cloud-init informó de errores, y la instantánea lo guarda así"
    refute_output --partial "hostname server1  OJO"
    refute_output --partial "(recién creado)"
    assert_output --partial "Estado       : apagados, cada uno con la instantánea estado_inicial; en 1 de ellos,"
    assert_output --partial "               cloud-init informó de errores (mira su nota)"
    assert_output --partial "Para tenerlos todos bien, lo más seguro es repetir la orden"
    assert_output --partial "  $SCRIPT --ram 2048 --examen-glusterfs"
    refute_output --partial "Para tenerla en todos"
    assert_output --partial "Podman       : instalado en server4"
    # La instantánea se toma igual y la orden de revertir sigue con los cuatro
    assert_output --partial "for n in server1 server2 server3 server4; do virsh snapshot-revert"
    [ -e "$MOCK_STATE/dominios/${USUARIO}-server2/instantanea-estado_inicial" ]
}

@test "--examen-glusterfs con --prefijo y --red: las órdenes del resumen, Podman y las instantáneas van con el prefijo" {
    definir_red "otra-red" 192.168.9.1 255.255.255.0 192.168.9.100 192.168.9.200
    run bash "$SCRIPT" --prefijo demo --red otra-red --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "Red          : otra-red"
    assert_output --partial "Estado       : apagados, cada uno con la instantánea estado_inicial (recién creado)"
    assert_output --partial "Podman       : instalado en server4"
    assert_output --partial "for n in server1 server2 server3 server4; do virsh start demo-\$n; done"
    assert_output --partial "for n in server1 server2 server3 server4; do virsh snapshot-revert demo-\$n estado_inicial; done"
    refute_output --partial "${USUARIO}-server"
    refute_output --partial "OJO"
    local n
    for n in server1 server2 server3 server4; do
        assert_equal "$(cat "$MOCK_STATE/dominios/demo-$n/instantanea-estado_inicial")" "shut off"
        [ -e "$SILO/demo-$n-vdh.qcow2" ]
        grep -q "192.168.9.1[0-3]/24" "$SILO/cloudinit-demo-$n/cip-net.yaml"
    done
    # A demo-server4 (apt) tampoco se le da por terminado sin consultar cloud-init
    export CI_PROVISION_WAIT_TIMEOUT=8
    MOCK_EXEC_UNSUPPORTED_DE="demo-server4" run bash "$SCRIPT" --si --prefijo demo --red otra-red --examen-glusterfs </dev/null
    assert_success
    refute_output --partial "se da por terminado"
    assert_output --partial "AVISO: no ha(n) terminado en 8s: demo-server4"
    assert_output --partial "for n in server1 server2 server3; do virsh snapshot-revert demo-\$n estado_inicial; done"
    assert_output --partial "  $SCRIPT --si --prefijo demo --red otra-red --examen-glusterfs"
}

@test "--examen-glusterfs interrumpido durante la entrega: dice que ha quedado a medias y que repita la orden" {
    export CI_PROVISION_SHUTDOWN_TIMEOUT=60
    local salida="$BATS_TEST_TMPDIR/salida" pid i rc=0
    # server3 no se apaga en el apagado final: el script se queda esperándolo
    MOCK_SHUTDOWN_NUNCA_DESDE="${USUARIO}-server3:2" bash "$SCRIPT" --examen-glusterfs </dev/null >"$salida" 2>&1 &
    pid=$!
    for i in $(seq 1 300); do
        if grep -q "${USUARIO}-server2 apagada, con la instantánea" "$salida"; then break; fi
        sleep 0.2
    done
    kill -TERM "$pid"
    wait "$pid" || rc=$?
    assert_equal "$rc" 130
    run cat "$salida"
    assert_output --partial "${USUARIO}-server2 apagada, con la instantánea"
    assert_output --partial "Interrumpido por el usuario."
    assert_output --partial "Lo creado se conserva: no se deshace nada."
    assert_output --partial "OJO: la infraestructura ha quedado a medias: puede haber nodos encendidos y nodos"
    assert_output --partial "       $SCRIPT --examen-glusterfs"
    refute_output --partial "no se ha expulsado el medio de cloud-init"
    refute_output --partial "Infraestructura GlusterFS creada"
    # No se deshace nada: unos nodos tienen la instantánea y otros no
    dominio_existe "${USUARIO}-server3"
    [ -e "$MOCK_STATE/dominios/${USUARIO}-server1/instantanea-estado_inicial" ]
    [ ! -e "$MOCK_STATE/dominios/${USUARIO}-server3/instantanea-estado_inicial" ]
}

@test "--examen-glusterfs y no se puede consultar cloud-init en server4: no lo da por terminado" {
    # A una máquina suelta o a un nodo sin apt se les daría por terminados
    # («responde tras... se da por terminado»); a server4 (apt), no
    export CI_PROVISION_WAIT_TIMEOUT=8
    MOCK_EXEC_UNSUPPORTED_DE="${USUARIO}-server4" run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "${USUARIO}-server1 operativa tras"
    refute_output --partial "se da por terminado"
    assert_output --partial "AVISO: no ha(n) terminado en 8s: ${USUARIO}-server4"
    assert_output --partial "Podman       : en server4, sin confirmar"
    assert_output --partial "OJO: encendida y sin la instantánea estado_inicial"
    assert_output --partial "for n in server1 server2 server3; do virsh snapshot-revert"
    # Sin reinicio en frío ni instantánea: sigue encendido
    run grep -c "^virsh shutdown ${USUARIO}-server4" "$MOCK_STATE/log"
    assert_output "0"
    [ ! -e "$MOCK_STATE/dominios/${USUARIO}-server4/instantanea-estado_inicial" ]
    [ -e "$MOCK_STATE/dominios/${USUARIO}-server1/instantanea-estado_inicial" ]
    # Con la orden larga, a server4 sí se le da por terminado, como siempre
    MOCK_EXEC_UNSUPPORTED_DE="${USUARIO}-server4" run bash "$SCRIPT" --si --limpiar --gluster-cluster --discos-nodo 7 </dev/null
    assert_success
    assert_output --partial "se da por terminado"
}

@test "--examen-glusterfs y un nodo no se apaga al final: sigue con los demás y dice cómo tomar la instantánea" {
    export CI_PROVISION_SHUTDOWN_TIMEOUT=2
    # server3 se apaga en el reinicio en frío, pero no en el apagado final
    MOCK_SHUTDOWN_NUNCA_DESDE="${USUARIO}-server3:2" run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "AVISO: ${USUARIO}-server3 no se ha apagado en 2s: sigue encendida y sin la instantánea."
    assert_output --partial "virsh snapshot-create-as ${USUARIO}-server3 estado_inicial --atomic"
    assert_output --partial "hostname server3  OJO: encendida y sin la instantánea estado_inicial"
    assert_output --partial "Estado       : 3 de los 4 nodos, apagados y con la instantánea estado_inicial; los"
    # La orden de revertir, solo con los que la tienen; y cómo tenerla en todos
    assert_output --partial "for n in server1 server2 server4; do virsh snapshot-revert"
    assert_output --partial "Para tenerla en todos, lo más seguro es repetir la orden"
    assert_output --partial "  $SCRIPT --examen-glusterfs"
    [ ! -e "$MOCK_STATE/dominios/${USUARIO}-server3/instantanea-estado_inicial" ]
    [ -e "$MOCK_STATE/dominios/${USUARIO}-server4/instantanea-estado_inicial" ]
}

@test "--examen-glusterfs y un nodo no se apaga en el reinicio en frío: encendido, sin instantánea y fuera de la orden de revertir" {
    export CI_PROVISION_SHUTDOWN_TIMEOUT=2
    MOCK_SHUTDOWN_NUNCA_DESDE="${USUARIO}-server3:1" run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "OJO: encendida y sin la instantánea estado_inicial"
    assert_output --partial "for n in server1 server2 server4; do virsh snapshot-revert"
    assert_equal "$(grep -c "snapshot-create-as ${USUARIO}-server3 " "$MOCK_STATE/log")" 0
    assert_equal "$(cat "$MOCK_STATE/dominios/${USUARIO}-server3/estado")" "running"
    # Ni se intenta apagarlo otra vez para la instantánea: no pasó el reinicio en frío
    assert_equal "$(grep -c "^virsh shutdown ${USUARIO}-server3\$" "$MOCK_STATE/log")" 1
    refute_output --partial "${USUARIO}-server3 no se ha apagado en 2s"
}

@test "--examen-glusterfs y los nodos no vuelven a responder tras el reinicio en frío: sin instantánea, y lo dice" {
    export CI_PROVISION_WAIT_TIMEOUT=4
    MOCK_SE_APAGA_AL_ARRANCAR=1 run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "AVISO: no han vuelto a responder en 4s"
    assert_output --partial "Estado       : ningún nodo tiene la instantánea estado_inicial (mira la nota de cada uno)"
    assert_output --partial "OJO: apagada y sin la instantánea estado_inicial"
    assert_output --partial "Para tenerla en todos, lo más seguro es repetir la orden"
    assert_output --partial "  $SCRIPT --si --examen-glusterfs"
    refute_output --partial "snapshot-revert"
    run grep -c "snapshot-create-as" "$MOCK_STATE/log"
    assert_output "0"
}

@test "--examen-glusterfs con la ISO de cloud-init en la definición persistente: la quita antes, o no toma la instantánea" {
    # Si se expulsa, instantánea
    MOCK_ISO_PERSISTENTE=1 run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "Estado       : apagados, cada uno con la instantánea estado_inicial (recién creado)"
    # También si no sale al terminar cloud-init, pero sí al volver a intentarlo, ya apagada
    MOCK_ISO_PERSISTENTE=1 MOCK_EJECT_CONFIG_FALLA_PRIMERA=1 run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "AVISO: no se ha podido expulsar el medio de cloud-init de ${USUARIO}-server1"
    assert_output --partial "Estado       : apagados, cada uno con la instantánea estado_inicial (recién creado)"
    run virsh domblklist "${USUARIO}-server1" --inactive
    refute_output --partial "cloudinit.iso"
    # Si no, ninguna: al revertirla fallaría
    MOCK_ISO_PERSISTENTE=1 MOCK_EJECT_NUNCA=1 run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "pero no se toma su instantánea: sigue enganchada la"
    assert_output --partial "virsh change-media ${USUARIO}-server1 sda --eject --config"
    assert_output --partial "OJO: apagada, pero sin la instantánea estado_inicial"
    assert_output --partial "Estado       : ningún nodo tiene la instantánea estado_inicial"
    [ ! -e "$MOCK_STATE/dominios/${USUARIO}-server1/instantanea-estado_inicial" ]
}

@test "--examen-glusterfs y falla la instantánea: avisa, quedan apagados y no da la orden de revertir" {
    MOCK_SNAPSHOT_FALLA=1 run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "está apagada, pero no se ha podido tomar su instantánea:"
    assert_output --partial "snapshot-create-as ha fallado (simulado)"
    assert_output --partial "OJO: apagada, pero sin la instantánea estado_inicial"
    assert_output --partial "Estado       : ningún nodo tiene la instantánea estado_inicial"
    assert_output --partial "do virsh start ${USUARIO}-"
    refute_output --partial "snapshot-revert"
    assert_equal "$(cat "$MOCK_STATE/dominios/${USUARIO}-server1/estado")" "shut off"
}

@test "--examen-glusterfs crea lo mismo que --limpiar --gluster-cluster --discos-nodo 7, salvo Podman en server4" {
    run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_success
    huella > "$BATS_TEST_TMPDIR/corta"
    rm "$MOCK_STATE/log"
    # La larga, además, sustituye a lo que ha creado la corta
    run bash "$SCRIPT" --si --limpiar --gluster-cluster --discos-nodo 7 </dev/null
    assert_success
    assert_output --partial "--limpiar: se van a eliminar estos elementos (y solo estos):"
    refute_output --partial "se pierde todo"
    refute_output --partial "--examen-glusterfs"
    huella > "$BATS_TEST_TMPDIR/larga"
    # La larga no cambia: encendidos y sin instantánea
    refute_output --partial "estado_inicial"
    assert_output --partial "reiniciada: ya puedes reiniciarla desde dentro y tomar instantáneas."
    assert_output --partial "Infraestructura GlusterFS creada (boletín 2, epígrafe 2.4)"
    run grep -c "snapshot-create-as" "$MOCK_STATE/log"
    assert_output "0"
    assert_equal "$(cat "$MOCK_STATE/dominios/${USUARIO}-server1/estado")" "running"
    [ -s "$BATS_TEST_TMPDIR/corta" ]
    # Lo único distinto: Podman en server4
    run bash -c "diff '$BATS_TEST_TMPDIR/corta' '$BATS_TEST_TMPDIR/larga' | grep '^[<>]'"
    assert_output "$(printf '< package_update: true\n< packages:\n<   - podman\n> package_update: false')"
}

@test "--examen-glusterfs con un clúster anterior: pregunta, avisa y lo rehace" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    # Sin terminal ni --si no elimina nada
    run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_failure 23
    dominio_existe "${USUARIO}-server1"
    [ ! -e "$SILO/server1-vde.qcow2" ]
    # Si dice que no, todo sigue igual
    run con_terminal "¿Eliminar estos elementos?" n bash "$SCRIPT" --examen-glusterfs
    assert_success
    assert_output --partial "No se ha creado nada: tus máquinas siguen como estaban."
    refute_output --partial "Usa otro nombre"
    dominio_existe "${USUARIO}-server4"
    [ ! -e "$SILO/server1-vde.qcow2" ]
    # Si dice que sí, se rehace
    run con_terminal "¿Eliminar estos elementos?" s bash "$SCRIPT" --examen-glusterfs
    assert_success
    assert_output --partial "--examen-glusterfs: se van a eliminar estos elementos (y solo estos):"
    assert_output --partial "OJO: se pierde todo lo que hayas hecho en esas máquinas"
    assert_output --partial "disco $SILO/gluster-base.qcow2 eliminado"
    [ -e "$SILO/server1-vde.qcow2" ]
}

@test "--examen-glusterfs no toca las demás máquinas ni los demás discos del silo" {
    run bash "$SCRIPT" --extra-disks otra
    assert_success
    qemu-img create -q -f qcow2 "$SILO/suelto.qcow2" 1G
    run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_success
    refute_output --partial "se van a eliminar"
    dominio_existe "${USUARIO}-otra"
    assert_equal "$(cat "$MOCK_STATE/dominios/${USUARIO}-otra/estado")" "running"
    [ -e "$SILO/otra.qcow2" ] && [ -e "$SILO/otra-vdg.qcow2" ] && [ -e "$SILO/suelto.qcow2" ]
    [ ! -e "$MOCK_STATE/dominios/${USUARIO}-otra/instantanea-estado_inicial" ]
    # Y al repetirla, la lista de lo que elimina solo tiene lo suyo
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_success
    refute_output --partial "dominio  ${USUARIO}-otra"
    refute_output --partial "otra.qcow2"
    refute_output --partial "suelto.qcow2"
    dominio_existe "${USUARIO}-otra"
    [ -e "$SILO/suelto.qcow2" ]
}

@test "--dry-run --examen-glusterfs: no toca nada y enseña el plan" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    run bash "$SCRIPT" --dry-run --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "--examen-glusterfs: se van a eliminar"
    assert_output --partial "(--dry-run: no se elimina nada)"
    assert_output --partial "Fase 2: 4 nodos, cada uno con 7 discos extra de 40G"
    assert_output --partial "server1-vdh.qcow2"
    assert_output --partial "Después se apagarían y se tomaría de cada uno la instantánea estado_inicial"
    assert_output --partial "server4, además, instala Podman al crearse (apt install podman)."
    dominio_existe "${USUARIO}-server1"
    [ ! -e "$SILO/server1-vde.qcow2" ]
    run grep -c "snapshot-create-as" "$MOCK_STATE/log"
    assert_output "0"
    # --limpiar sobra, pero se acepta
    run bash "$SCRIPT" --dry-run --limpiar --examen-glusterfs </dev/null
    assert_success
    # La orden larga no habla de Podman ni de instantáneas
    run bash "$SCRIPT" --dry-run --limpiar --gluster-cluster --discos-nodo 7 </dev/null
    assert_success
    refute_output --partial "odman"
    refute_output --partial "estado_inicial"
    # Y la ayuda la describe
    run bash "$SCRIPT" --help
    assert_output --partial "[opciones] --examen-glusterfs"
    assert_output --partial "deja apagados y con la instantánea estado_inicial"
}

@test "--examen-glusterfs con nodos a mano de otros discos: dice cómo eliminarlos, y así funciona" {
    qemu-img create -q -f qcow2 "$SILO/gluster-base.qcow2" 40G
    qemu-img create -q -f qcow2 -F qcow2 -b "$SILO/gluster-base.qcow2" "$SILO/nodo-uno.qcow2"
    definir_dominio "${USUARIO}-server1" "shut off" "$SILO/nodo-uno.qcow2"
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_failure 21
    assert_output --partial "gluster-base.qcow2: es la imagen base de nodo-uno.qcow2, que se conserva"
    assert_output --partial "$SCRIPT --eliminar MAQUINA [MAQUINA...]"
    assert_output --partial "avisa a tu profesor"
    refute_output --partial "Elige otro nombre"
    dominio_existe "${USUARIO}-server1"
    [ -e "$SILO/nodo-uno.qcow2" ]
    run bash "$SCRIPT" --si --eliminar server1 </dev/null
    assert_success
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_success
}

@test "--examen-glusterfs con el DHCP en las .10 a .13: propone la orden con --ip-inicial, y vale" {
    quitar_red "${USUARIO}-red"
    definir_red "${USUARIO}-red" 192.168.7.1 255.255.255.0 192.168.7.2 192.168.7.99
    run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_failure 42
    assert_output --partial "$SCRIPT --examen-glusterfs --ip-inicial 100"
    run bash "$SCRIPT" --dry-run --examen-glusterfs --ip-inicial 100 </dev/null
    assert_success
    assert_output --partial "${USUARIO}-server1  →  192.168.7.100"
    # Con --prefijo y --red, la orden que propone los conserva
    definir_red "otra-red" 192.168.9.1 255.255.255.0 192.168.9.2 192.168.9.99
    run bash "$SCRIPT" --prefijo demo --red otra-red --examen-glusterfs </dev/null
    assert_failure 42
    assert_output --partial "$SCRIPT --prefijo demo --red otra-red --examen-glusterfs --ip-inicial 100"
    # Y las demás opciones que cambian lo que se crea
    run bash "$SCRIPT" --si --no-virt-viewer --vcpus 2 --no-root --ram 2048 --examen-glusterfs </dev/null
    assert_failure 42
    assert_output --partial "$SCRIPT --ram 2048 --vcpus 2 --no-root --no-virt-viewer --examen-glusterfs --ip-inicial 100"
}

@test "--examen-glusterfs y un nodo a mano encendido en su IP: dice cómo eliminarlo, no otra IP" {
    echo "192.168.7.11" > "$MOCK_STATE/ping_responde"
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_failure 42
    assert_output --partial "Algo responde ya en la IP '192.168.7.11', que es la de '${USUARIO}-server2'"
    assert_output --partial "$SCRIPT --eliminar MAQUINA [MAQUINA...]"
    refute_output --partial "--ip-inicial"
    # Con --prefijo, las órdenes que propone lo llevan
    run bash "$SCRIPT" --si --prefijo demo --examen-glusterfs </dev/null
    assert_failure 42
    assert_output --partial "que es la de 'demo-server2'"
    assert_output --partial "  $SCRIPT --prefijo demo --listar"
    assert_output --partial "  $SCRIPT --prefijo demo --eliminar MAQUINA [MAQUINA...]"
    # Con la orden larga, como siempre
    run bash "$SCRIPT" --si --limpiar --gluster-cluster --discos-nodo 7 </dev/null
    assert_failure 42
    assert_output --partial "--gluster-cluster --ip-inicial"
}

@test "--examen-glusterfs y otra máquina hecha con el script en una de sus IPs: dice cómo eliminarla, no otra IP" {
    run bash "$SCRIPT" --no-wait otra 192.168.7.12 </dev/null
    assert_success
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_failure 42
    assert_output --partial "La IP '192.168.7.12', que es la de '${USUARIO}-server3', ya la tiene asignada tu máquina '${USUARIO}-otra'."
    assert_output --partial "Elimina antes esa máquina y repite la orden:"
    assert_output --partial "  $SCRIPT --eliminar otra"
    refute_output --partial "Elige otra IP"
    refute_output --partial "IPs libres"
    refute_output --partial "--ip-inicial"
    # No ha eliminado ni creado nada
    dominio_existe "${USUARIO}-otra"
    [ ! -e "$SILO/gluster-base.qcow2" ]
    # Con la orden larga, como siempre
    run bash "$SCRIPT" --si --limpiar --gluster-cluster --discos-nodo 7 </dev/null
    assert_failure 42
    assert_output --partial "Elige otra IP, o elimina antes esa máquina: $SCRIPT --eliminar otra"
    # Eliminada, la opción funciona
    run bash "$SCRIPT" --si --eliminar otra </dev/null
    assert_success
    run bash "$SCRIPT" --dry-run --examen-glusterfs </dev/null
    assert_success
}

@test "--examen-glusterfs y una server1 con los discos fuera del silo: no la toca ni propone otro nombre" {
    qemu-img create -q -f qcow2 "$BATS_TEST_TMPDIR/fuera.qcow2" 1G
    definir_dominio "${USUARIO}-server1" "shut off" "$BATS_TEST_TMPDIR/fuera.qcow2"
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_failure 21
    assert_output --partial "avisa a tu profesor"
    refute_output --partial "Elige otro nombre"
    dominio_existe "${USUARIO}-server1"
    [ -e "$BATS_TEST_TMPDIR/fuera.qcow2" ]
}

@test "--examen-glusterfs con copias de otro prefijo: el remedio lo dice, y funciona" {
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    run bash "$SCRIPT" --prefijo demo --ip-inicial 30 --gluster-cluster --base gluster-base.qcow2
    assert_success
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_failure 21
    assert_output --partial "cámbialo en esas dos órdenes"
    dominio_existe "demo-server1"
    dominio_existe "${USUARIO}-server1"
    [ -e "$SILO/gluster-base.qcow2" ]
    run bash "$SCRIPT" --si --prefijo demo --eliminar server1 server2 server3 server4 </dev/null
    assert_success
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_success
    # Y con el prefijo en la orden, también en lo que propone
    qemu-img create -q -f qcow2 "$SILO/demo-gluster-base.qcow2" 40G
    qemu-img create -q -f qcow2 -F qcow2 -b "$SILO/demo-gluster-base.qcow2" "$SILO/suelto.qcow2"
    run bash "$SCRIPT" --si --prefijo demo --ip-inicial 30 --examen-glusterfs </dev/null
    assert_failure 21
    assert_output --partial "$SCRIPT --prefijo demo --eliminar MAQUINA"
}

@test "--examen-glusterfs y falla un nodo: dice que lo anterior ya se eliminó y que repita la orden" {
    # Sin nada anterior, el mensaje de siempre
    MOCK_VIRT_INSTALL_FALLA_EN=3 run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_failure
    assert_output --partial "al repetir la orden se elimina y se vuelve a construir"
    refute_output --partial "--base"
    assert_output --partial "(nada que existiera antes de ejecutar el script se ha tocado)"
    run dominio_existe "${USUARIO}-server1"
    assert_failure
    # Con la base de antes, ya no es verdad
    rm "$MOCK_STATE/virt_install_n"
    MOCK_VIRT_INSTALL_FALLA_EN=3 run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_failure
    assert_output --partial "disco $SILO/gluster-base.qcow2 eliminado"
    refute_output --partial "OJO: se pierde"
    assert_output --partial "Como se te avisó, ya se ha eliminado lo que existía antes (no se recupera):"
    assert_output --partial "    disco $SILO/gluster-base.qcow2"
    assert_output --partial "Repite la orden para crearlo de nuevo, desde cero."
    refute_output --partial "nada que existiera antes"
    refute_output --partial "Lo demás que existía antes"
    # Con la orden larga, igual: la base anterior se eliminó cuando la nueva estuvo lista
    rm "$MOCK_STATE/virt_install_n"
    MOCK_VIRT_INSTALL_FALLA_EN=3 run bash "$SCRIPT" --si --limpiar --gluster-cluster --discos-nodo 7 </dev/null
    assert_failure
    assert_output --partial "puedes reutilizarla con --base gluster-base.qcow2"
    assert_output --partial "Como se te avisó, ya se ha eliminado lo que existía antes (no se recupera):"
    assert_output --partial "    disco $SILO/gluster-base.qcow2"
    refute_output --partial "nada que existiera antes"
}

@test "--examen-glusterfs y falla cloud-init en la base: error 71, y repetir la misma orden la rehace" {
    MOCK_CI_RESULT=error run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_failure 71
    assert_output --partial "Cuando termines, repite el comando, o elimínala tú:"
    refute_output --partial "--limpiar"
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_success
}

@test "--examen-glusterfs no se combina con las opciones que cambiarían el punto de partida" {
    run bash "$SCRIPT" server1
    assert_success
    run bash "$SCRIPT" --si --examen-glusterfs --eliminar server1 </dev/null
    assert_failure 10
    assert_output --partial "--examen-glusterfs no se combina con --eliminar."
    dominio_existe "${USUARIO}-server1"
    run bash "$SCRIPT" --dry-run --examen-glusterfs --base gluster-base.qcow2 --imagen debian12 --no-wait </dev/null
    assert_failure 10
    assert_output --partial "--examen-glusterfs no se combina con --base, --imagen, --no-wait."
    local o
    for o in "--gluster-cluster" "--discos-nodo 3" "--glusterfs" "--extra-disks" "--disco x.qcow2" "--tam 20G" \
             "--ssh-pass secreta" "--ssh-pass -" "--listar" "--eliminar-todo" "--menu"; do
        # shellcheck disable=SC2086
        run bash "$SCRIPT" --dry-run --examen-glusterfs $o </dev/null
        assert_failure 10
        assert_output --partial "--examen-glusterfs no se combina con ${o%% *}."
    done
    run bash "$SCRIPT" --dry-run --examen-glusterfs server1 </dev/null
    assert_failure 10
    assert_output --partial "Con --examen-glusterfs no se indica MAQUINA ni IP (sobra: 'server1')"
    # Las que sí admite
    run bash "$SCRIPT" --dry-run --si --prefijo demo --ip-inicial 40 --ram 2048 --vcpus 2 --no-root --no-virt-viewer --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "demo-server4  →  192.168.7.43"
    assert_output --partial "2048 MB y 2 vCPU por máquina"
}

########################################
# Servidor cargado o sin espacio
########################################

@test "la imagen base tiene más tiempo que una máquina suelta para terminar" {
    export CI_PROVISION_WAIT_TIMEOUT=2 CI_PROVISION_WAIT_TIMEOUT_BASE=30
    MOCK_CI_RUNNING=5 run bash "$SCRIPT" server1
    assert_output --partial "no ha(n) terminado en 2s"
    MOCK_CI_RUNNING=5 run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    refute_output --partial "no ha(n) terminado"
}

@test "--gluster-cluster: el tiempo largo es para la base, no para los nodos; --examen-glusterfs, para los dos" {
    export CI_PROVISION_WAIT_TIMEOUT=2 CI_PROVISION_WAIT_TIMEOUT_BASE=40
    MOCK_CI_RUNNING=5 run bash "$SCRIPT" --gluster-cluster
    assert_output --partial "✔ ${USUARIO}-gluster-base operativa"
    assert_output --partial "no ha(n) terminado en 2s"
    MOCK_CI_RUNNING=5 run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_success
    refute_output --partial "no ha(n) terminado"
    [ -e "$MOCK_STATE/dominios/${USUARIO}-server4/instantanea-estado_inicial" ]
}

@test "sin variables de entorno, la imagen base se espera hasta 15 minutos, y se dice" {
    unset CI_PROVISION_WAIT_TIMEOUT
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_success
    assert_output --partial "se espera hasta 15 minutos"
    run bash "$SCRIPT" server1
    assert_success
    refute_output --partial "se espera hasta"
}

@test "CI_PROVISION_WAIT_TIMEOUT fija también el tiempo de la imagen base, y el de la base se valida" {
    MOCK_CI_RUNNING=999 CI_PROVISION_WAIT_TIMEOUT=2 run bash "$SCRIPT" --glusterfs gluster-base
    assert_failure 70
    assert_output --partial "en 2s"
    CI_PROVISION_WAIT_TIMEOUT_BASE=abc run bash "$SCRIPT" --dry-run server1
    assert_failure 13
    assert_output --partial "CI_PROVISION_WAIT_TIMEOUT_BASE"
}

@test "con menos de 2 GiB libres, error 32: no descarga, no crea y no elimina nada" {
    run bash "$SCRIPT" server1
    assert_success
    rm -f "$SILO/noble-server-cloudimg-amd64.img"
    : > "$MOCK_STATE/log"
    MOCK_DF_LIBRE=2097151 run bash "$SCRIPT" --si --limpiar server1 </dev/null
    assert_failure 32
    assert_output --partial "quedan 1,9 GiB libres"
    # Se mide el disco del silo, y en KB
    [ "$(llamadas "^df -Pk $SILO\$")" = 1 ]
    assert_output --partial "--listar"
    assert_output --partial "--eliminar MAQUINA"
    dominio_existe "${USUARIO}-server1"
    [ -e "$SILO/server1.qcow2" ]
    [ ! -e "$SILO/noble-server-cloudimg-amd64.img" ]
    [ "$(llamadas '^wget\|^curl\|^virt-install\|^virsh undefine')" = 0 ]
    MOCK_DF_LIBRE=524288 run bash "$SCRIPT" --dry-run --prefijo pr --gluster-cluster
    assert_failure 32
    assert_output --partial "quedan 512 MB libres"
    assert_output --partial "--prefijo pr --listar"
}

@test "con 2 GiB libres justos, sigue" {
    MOCK_DF_LIBRE=2097152 run bash "$SCRIPT" --dry-run server1
    assert_success
}

@test "si no se puede saber el espacio libre, sigue" {
    MOCK_DF_FALLA=1 run bash "$SCRIPT" --dry-run server1
    assert_success
    refute_output --partial "Input/output error"
    MOCK_DF_RARO=1 run bash "$SCRIPT" --dry-run server1
    assert_success
}

@test "con el disco del servidor lleno, --listar y --eliminar funcionan" {
    run bash "$SCRIPT" server1
    assert_success
    export MOCK_DF_LIBRE=0
    run bash "$SCRIPT" --listar
    assert_success
    run bash "$SCRIPT" --si --eliminar server1 </dev/null
    assert_success
    refute dominio_existe "${USUARIO}-server1"
}

@test "con el servidor muy cargado, --gluster-cluster y --examen-glusterfs lo avisan antes de preguntar, y siguen" {
    poner_carga 59.20
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    assert_output --partial "AVISO: el servidor está muy cargado (carga media de 59 con 40 núcleos)."
    refute_output --partial "esperando al disco"
    # Con algo que eliminar, el aviso va antes de la lista y de la pregunta
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_success
    [[ "$output" == *"muy cargado"*"¿Eliminar"* ]]
    [[ "$output" != *"¿Eliminar"*"AVISO: el servidor está muy cargado"* ]]
}

@test "la espera al disco también cuenta como servidor muy cargado" {
    poner_carga 10.00 45.30
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    assert_output --partial "(carga media de 10 con 40 núcleos; hay tareas esperando al disco el 45 % del tiempo)"
}

@test "sin mucha carga, o si no se puede leer, no se avisa" {
    poner_carga 40.00 30.00
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    refute_output --partial "muy cargado ("
    echo "no se entiende" > "$CI_PROVISION_LOADAVG"
    echo "tampoco" > "$CI_PROVISION_PRESION_IO"
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_success
    refute_output --partial "muy cargado ("
}

@test "si se agota la espera con el servidor muy cargado, lo dice con sus cifras" {
    poner_carga 59.20
    export MOCK_CI_RUNNING=999 CI_PROVISION_WAIT_TIMEOUT=2
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_failure 70
    assert_output --partial "El servidor está muy cargado (carga media de 59 con 40 núcleos): repite la orden más tarde."
    run bash "$SCRIPT" server1
    assert_output --partial "El servidor está muy cargado (carga media de 59 con 40 núcleos): puede que tarde más por eso."
    rm "$CI_PROVISION_LOADAVG"
    run bash "$SCRIPT" --glusterfs gluster-base
    assert_failure 70
    assert_output --partial "Comprueba la carga del servidor (uptime) y vuelve a intentarlo."
}

@test "el aviso de servidor muy cargado sale antes de descargar la imagen, y no con --dry-run" {
    poner_carga 59.20
    rm -f "$SILO/noble-server-cloudimg-amd64.img"
    run bash "$SCRIPT" --dry-run --gluster-cluster
    assert_success
    refute_output --partial "muy cargado ("
    run bash "$SCRIPT" --gluster-cluster
    assert_success
    [[ "$output" == *"AVISO: el servidor está muy cargado"*"Se descarga de"* ]]
    [[ "$output" != *"Se descarga de"*"AVISO: el servidor está muy cargado"* ]]
    # Una máquina suelta no lo necesita
    run bash "$SCRIPT" server9
    assert_success
    refute_output --partial "muy cargado ("
}

@test "si la base no se apaga con el servidor muy cargado, el error 70 lo dice" {
    poner_carga 59.20
    MOCK_SHUTDOWN_NUNCA=1 CI_PROVISION_SHUTDOWN_TIMEOUT=1 run bash "$SCRIPT" --glusterfs gluster-base
    assert_failure 70
    assert_output --partial "no se ha apagado en 1s"
    assert_output --partial "El servidor está muy cargado (carga media de 59 con 40 núcleos): repite la orden más tarde."
}

@test "--examen-glusterfs: si un nodo queda sin instantánea con el servidor muy cargado, aconseja repetir más tarde" {
    poner_carga 59.20
    export CI_PROVISION_WAIT_TIMEOUT=4 MOCK_SE_APAGA_AL_ARRANCAR=1
    run bash "$SCRIPT" --examen-glusterfs </dev/null
    assert_success
    assert_output --partial "no han vuelto a responder en 4s"
    assert_output --partial "puede que tarde más por eso."
    assert_output --partial "Hazlo cuando el servidor esté menos cargado."
    unset MOCK_SE_APAGA_AL_ARRANCAR CI_PROVISION_WAIT_TIMEOUT
    run bash "$SCRIPT" --si --examen-glusterfs </dev/null
    assert_success
    refute_output --partial "Hazlo cuando el servidor"
}
