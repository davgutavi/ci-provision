# Desarrollo de ci-provision

Esta guía es para quien modifique el script. Si eres alumno de la asignatura,
no necesitas nada de esto: lee el [README](README.md).

## Estructura

El script que se distribuye (`ci-provision.sh`) **se genera**, no se edita a
mano. El código vive separado en módulos:

```
src/main.sh          Opciones, flujo principal, rollback y resumen
lib/validations.sh   Entorno, elección de la red, validación de IPs, espacio libre, imagen de partida (--imagen)
lib/limpieza.sh      Conflictos con lo que ya existe y --limpiar
lib/cloudinit.sh     Ficheros cloud-init y expulsión del medio
lib/discos.sh        Creación de discos
lib/espera.sh        Espera a cloud-init, carga del servidor, reinicio en frío e instantánea estado_inicial
lib/cluster.sh       Imagen base GlusterFS, --gluster-cluster y --examen-glusterfs
lib/gestion.sh       --listar, --eliminar y --eliminar-todo
lib/asistente.sh     Asistente con menús (--menu), sobre whiptail
```

Tras modificar cualquiera de ellos, regenera el script distribuible:

```bash
bash tools/build.sh
```

El primer test comprueba que `ci-provision.sh` está al día respecto a los
fuentes, así que no se puede olvidar.

## Tests locales (sin libvirt)

Usan [bats](https://github.com/bats-core/bats-core), incluido como submódulo,
con `virsh`, `virt-install`, `wget`, `curl` y `whiptail` simulados (`test/mocks/`) y un
`HOME` de mentira. Clona con:

```bash
git clone --recurse-submodules https://github.com/davgutavi/ci-provision.git
```

o, si ya lo habías clonado:

```bash
git submodule update --init
```

y ejecuta:

```bash
test_helper/bats-core/bin/bats test/
```

Antes de cada commit, además, la comprobación estática, la misma que en GitHub
(necesita `shellcheck`: `brew install shellcheck`):

```bash
bash -c 'for f in ci-provision.sh src/main.sh lib/*.sh tools/*.sh; do bash -n "$f" || exit 1; done' && shellcheck -S error -s bash ci-provision.sh && shellcheck -S warning -s bash tools/*.sh
```

Necesitan bash 4.3 o posterior, `qemu-img`, `jq`, `python3`, `shasum` (que es
de perl) y `ssh-keygen`. Si falta algo, la suite lo dice al empezar.

- En macOS: `brew install bash qemu jq`. El bash del sistema (`/bin/bash`) es
  el 3.2 y no sirve: el de Homebrew tiene que ir antes en el `PATH`.
- En Ubuntu: `sudo apt-get install qemu-utils jq python3 perl openssh-client`.

En el silo de mentira están ya las dos imágenes cloud (pequeñas), y en un
directorio compartido de mentira (`CI_PROVISION_DIR_COMPARTIDO`) una
`ubuntu-base.qcow2` de 64G vacía. También hay mocks de `ping` (responde a las IPs de
`$MOCK_STATE/ping_responde`, y el `ip neigh show` simulado, la tabla ARP, da
para esas IPs la MAC de la máquina encendida que la tiene, la misma que da
`virsh domiflist`, o una que no es de ninguna máquina) y de
las sumas de las descargas. La función `definir_dominio` de `test/helpers.bash`
crea máquinas que no ha creado el script (hechas a mano, o de otro usuario): para
probar que no las toca o, con `--limpiar`, que rehace las del alumno.

Hay además mocks de `df` (el espacio libre del disco del silo) y de `nproc` (40
núcleos), y `poner_carga` fija la carga del servidor.

`test/pruebas-servidor.bats` prueba la batería del servidor (siguiente apartado):
la lanza contra los mismos simuladores, la interrumpe con las máquinas ya
creadas y comprueba qué elimina y qué no toca.

Variables de entorno que lee el script (solo para pruebas y desarrollo; todas
con el prefijo `CI_PROVISION_` para no recoger por accidente las de un alumno):
`CI_PROVISION_WAIT_TIMEOUT`, `_WAIT_TIMEOUT_BASE` (la base GlusterFS y los nodos
de `--examen-glusterfs`; si no se da, vale lo que `_WAIT_TIMEOUT`), `_POLL_SECS`,
`_GRACE_SECS`, `_SHUTDOWN_TIMEOUT`, `_LOADAVG` y `_PRESION_IO` (los ficheros de
los que se lee la carga del servidor), `_DIR_COMPARTIDO`, `_PUBKEY`,
`_LIBVIRT_URI` y, internamente entre el asistente y el proceso que lanza,
`_SSH_PASS`.

Los simuladores admiten variables de entorno para provocar situaciones
concretas (el agente que tarda en responder, cloud-init que falla, la descarga
que se corrompe, etc.); están documentadas en la cabecera de cada mock.

### En GitHub, en cada subida

El flujo `.github/workflows/pruebas.yml` repite estas comprobaciones en GitHub,
sobre Ubuntu 22.04, en cada subida a `dev` y a `main` y en cada petición de
cambios hacia `main`: `bash -n` sobre el script y sus fuentes, `shellcheck`
(en `ci-provision.sh` solo cuentan los errores; en `tools/`, también los
avisos) y la suite de bats entera. El resultado se ve en la pestaña "Actions"
del repositorio y junto a cada commit.

Ahí la suite se comporta como si SIGPIPE llegara ignorada (el mismo fallo se
reproduce en local ignorándola antes de lanzar bats), y bash no puede atrapar
una señal que ya le llega ignorada: una escritura en una tubería cerrada da un
error normal en lugar de la señal. Un test que dependa de SIGPIPE tiene que
fijarla él mismo (el de la tubería que se cierra lo hace con `python3`).

## Pruebas en un servidor de la asignatura

`tools/pruebas-servidor.sh` ejecuta el script de verdad contra libvirt, por fases:

```bash
bash tools/pruebas-servidor.sh a       # validaciones: no crea nada
bash tools/pruebas-servidor.sh b       # crea máquinas sueltas y las comprueba por SSH
bash tools/pruebas-servidor.sh c       # crea el clúster GlusterFS y lo comprueba
bash tools/pruebas-servidor.sh d       # crea la infraestructura de los controles y la comprueba
bash tools/pruebas-servidor.sh todas
```

- **A**: códigos de error y `--dry-run` (imagen por defecto, `--imagen`, base del clúster).
- **B**: SERVER1 de Ubuntu con DHCP y con IP fija y seis discos, con las
  instantáneas internas `--atomic` del boletín (en caliente, en frío,
  `detach-disk` de `vdb` y reversiones); Debian 12 con `--ssh-pass` y `--no-root`;
  `--glusterfs` desde Noble y desde ubuntu-base; `--listar` y `--eliminar`
  (SERVER1, guardada antes con `virsh managedsave`).
- **C**: el clúster por defecto, comprobado nodo a nodo; `gluster peer probe`;
  vDisperso montado en `server4` con MySQL en Podman encima (epígrafe 2.9), y
  los nodos rehechos con `--base gluster-base.qcow2 --discos-nodo 7`.
- **D**: `--examen-glusterfs`. Los cuatro nodos quedan apagados, con la
  instantánea `estado_inicial`, los siete discos y sin la ISO de cloud-init; se
  arrancan y se comprueban por dentro (montajes, discos sin formatear,
  `glusterd`, ningún par en el clúster y Podman solo en `server4`); se cambia
  algo, se revierte la instantánea y se comprueba que vuelven al estado inicial.
  Después (D4), se repite la orden con una espera de 20 s, para que la base
  nueva no llegue a estar lista: los nodos siguen encendidos y con su
  instantánea, la base anterior es el mismo fichero y no queda el disco
  provisional. Y se repite otra vez hasta el final (D5): la base es otro
  fichero, con el nombre de siempre, y los nodos son copias de ella y quedan
  apagados y con su instantánea. En C y D se comprueba también, tras crear la
  infraestructura, que no queda el disco provisional.

En SERVER1 de Ubuntu y de Debian (B) y en los nodos (C y D, también los hechos
con `--base`) se comprueba además que la máquina no se actualiza sola:
`apt-config` con `Unattended-Upgrade` a `0`, los dos temporizadores de apt
desactivados y parados, ningún arranque de `unattended-upgrade` en su registro
y el drop-in de `glusterd`; en los nodos, también que la unidad cargada de
`glusterd` no tiene límite de reinicios (`StartLimitIntervalUSec` a `0`).

Para entrar en las máquinas, las fases B, C y D usan una **clave de usar y tirar**:
la batería la genera al empezar (en `~/.ci-provision-pruebas.XXXXXX`, sin frase
de paso), se la da a las máquinas con `CI_PROVISION_PUBKEY` y la borra al
terminar, también si se interrumpe. No se usa ninguna clave tuya ni ningún agente SSH:
si esa clave se filtrara, solo abriría las máquinas de prueba.

Sin `CONSERVAR=1`, B, C y D **eliminan lo que crean**, terminen como terminen: también con Ctrl+C o
si se corta la conexión, y mientras limpian ignoran otro Ctrl+C (espera a que
acaben). Lo hacen con `--eliminar` y solo con lo que ha creado esa ejecución: con
`LIMPIAR=1`, si se interrumpe antes de sustituir tus nodos, siguen como estaban.
Tampoco se tocan si la base nueva falla: la fase se detiene ahí. Si libvirt no
responde y no se puede saber de quién es una máquina, no se elimina y se dice. Y si
queda a medias la máquina de la base nueva y sigue tu `gluster-base.qcow2`, da la
orden para eliminar solo la máquina, porque `--eliminar` borraría las dos.
La B empieza eliminando lo que hubiera con los nombres `pruebas1`,
`pruebasgluster` y `pruebasub`, y se detiene si no puede. Si al salir queda algo,
la batería lo dice y da la orden para eliminarlo.

Lo que no puede evitar es que queden máquinas, discos y la clave de pruebas si la
batería muere de golpe (`kill -9`) o el servidor se apaga. En ese caso, elimínalos
tú. Primero, mira qué hay:

```bash
bash ci-provision.sh --listar
```

Lo de la fase B, y lo de la C o la D:

```bash
bash ci-provision.sh --eliminar pruebas1 pruebasgluster pruebasub
bash ci-provision.sh --eliminar server1 server2 server3 server4 gluster-base
```

La segunda orden elimina también tus `server1`..`4` y tu `gluster-base` si los
tienes con esos nombres. Si lanzaste la C o la D con `PREFIJO=xxx`, las órdenes son
`--prefijo xxx --listar` y `--prefijo xxx --eliminar server1 …`.

Quedan dos cosas que `--eliminar` no quita: la clave de pruebas y, si se cortó
justo al terminar la base, `gluster-base.nueva.qcow2` (`xxx-gluster-base.nueva.qcow2`
con `PREFIJO`). Borra la segunda solo si no la usa ninguna máquina, y la primera
cuando no haya otra batería en marcha:

```bash
rm -r ~/.ci-provision-pruebas.*
rm ~/imagenesMV/gluster-base.nueva.qcow2
```

Variables:

- `LIMPIAR=1`: en la fase C, pasa `--limpiar` al script si ya existen
  `server1`..`4` o `gluster-base` (el script enumera qué borra). En la fase D,
  sin ella la batería se detiene si `--examen-glusterfs` fuera a eliminar algo.
- `PREFIJO=xxx`: en las fases C y D, crea los nodos como `xxx-server1`..`4`, para
  no chocar con los que tengas con los nombres normales.
- `IP_INICIAL=N`: en las fases C y D (y en los dos `--dry-run` del clúster de la
  fase A), pasa `--ip-inicial N`, y las comprobaciones usan de la `.N` a la `.N+3`. Hace falta con `PREFIJO` si tus `server1`..`4` ya tienen
  las IPs `.10` a `.13`.
- `CONSERVAR=1`: no elimina las máquinas ni el clúster al terminar, tampoco si se
  interrumpe, y da la orden para eliminarlos. Como la
  clave de pruebas se borra, solo se podrá entrar en ellas por consola.
- `SIN_MYSQL=1`: en la fase C, omite la prueba de MySQL (unos 3 minutos).

Se puede lanzar sin terminal (`ssh servidor 'bash …/pruebas-servidor.sh b'`):
la batería fija `LIBVIRT_DEFAULT_URI=qemu:///system`, porque sin una sesión de
login `virsh` se conectaría a `qemu:///session` y no vería nada.

Cada ejecución deja un log completo en el silo (`pruebas-servidor-FECHA.log`).

## Lo que conviene saber antes de tocar el código

- `set -euo pipefail` está activo. Nada de tuberías hacia un `awk` o `head`
  que salga antes de tiempo: el productor muere con SIGPIPE y el script entero
  aborta. Recoge la salida en una variable y filtra con un here-string.
- `qemu-img info` sobre el disco de una máquina en ejecución necesita `-U`
  (anotado el 21-sep-2026).
- El script fija `LIBVIRT_DEFAULT_URI=qemu:///system`: sin sesión de login, o
  con la variable heredada (el libvirt de Homebrew pone `qemu:///session`),
  virsh no vería las máquinas y todo parecería suelto (anotado el
  19-oct-2026).
- Las confirmaciones (`confirmar`) no se dan por buenas sin terminal: hace
  falta `--si` (error 23). La batería lo pasa siempre.
- Qué se puede borrar lo decide `filtrar_borrables` (limpieza.sh), común a
  `--limpiar`, `--eliminar` y `--eliminar-todo`: nunca un disco de cualquier
  dominio del servidor que no se elimine, ni una imagen de la que dependa (por
  una cadena de cualquier longitud) una copia que se conserva, ni una imagen
  cloud. El mapa de respaldos se lee una vez (`cargar_respaldos`); cargarlo
  dentro de `$(...)` no sirve, porque se pierde al salir de la subshell.
- Si la orden construye una imagen base GlusterFS (`base_que_se_construye`),
  `comprobar_conflictos` solo elimina al empezar el dominio de la base y el
  disco provisional (`disco_provisional`: `gluster-base.nueva.qcow2`), restos
  de una construcción anterior; también el disco de esa máquina con el nombre
  definitivo, si nada depende de él (una base que no se terminó). Lo demás
  queda en `LUEGO_DOMINIOS` y `LUEGO_FICHEROS`. `crear_base_gluster` construye
  la base en el provisional si la anterior está en esa lista y, con la nueva
  terminada, vuelve a pasar lo apartado por `filtrar_borrables`
  (`comprobar_luego`: si algo ya no se puede eliminar, no se elimina nada de
  ello, error 21), lo elimina (`eliminar_elementos`) y cambia el nombre con
  `mv -n`. Los nodos se crean después, así que son copias de `gluster-base.qcow2`.
  El deshacer dice qué se ha eliminado (`RESTOS_ELIMINADOS` al empezar,
  `ELIMINADOS_ANTES` con la base lista), qué sigue como estaba y dónde queda la
  base si ya estaba terminada.
- Lo que se elimina al empezar pasa por `filtrar_borrables` sin lo que se deja
  para después: si los nodos son copias del disco provisional (hechos con
  `--base gluster-base.nueva.qcow2`), se detiene con el error 21. Y
  `comprobar_luego` vuelve a leer los respaldos (`RESPALDOS_CARGADOS=false`),
  porque durante la construcción se pueden haber hecho copias de la base, y a
  comprobar que cada máquina apartada existe y es de este silo. Si no se puede
  leer algo de lo que se deja para después, y hay un disco provisional que
  eliminar, también es el error 21: podría ser copia suya.
- Con el servidor muy cargado, una imagen base GlusterFS no termina en cinco
  minutos (anotado el 16-dic-2026): por eso tiene su propio límite
  (`WAIT_TIMEOUT_BASE`), que vale también para los nodos de
  `--examen-glusterfs`. El aviso de carga (`carga_alta`, espera.sh) nunca impide
  seguir; sale en `validar_entorno`, antes de la descarga.
- El espacio libre del disco del silo (`comprobar_espacio_libre`, error 32) se
  mira antes de descargar o crear, no en `--listar`,
  `--eliminar`, `--eliminar-todo` ni `--menu`: hacen falta para liberarlo. Si `df` no da un número, se sigue.
- `--examen-glusterfs` no es un modo aparte: `aplicar_examen` (main.sh) lo
  convierte en `--limpiar --gluster-cluster --discos-nodo 7` y rechaza lo que no
  se combina. Lo que añade cuelga de `$EXAMEN`: Podman en el cloud-init de
  `server4` (cloudinit.sh), exigir a ese nodo el estado de cloud-init
  (`EXIGIR_ESTADO_CI_DE`), `apagar_con_instantanea` tras el reinicio en frío
  (espera.sh) y las líneas de más del resumen (cluster.sh). No borra por otro
  camino: pasa por `comprobar_conflictos`. Un nodo que no pasa el reinicio en
  frío, que no se apaga o cuya instantánea falla no detiene a los demás: se
  anota en `NOTA_ENTREGA`, sale en el resumen y queda fuera de la orden de
  revertir. Con `$EXAMEN` en falso, la salida y lo creado no cambian, y un test
  lo comprueba comparando con la orden larga.
- La instantánea de `--examen-glusterfs` se toma con la máquina apagada y sin
  la ISO de cloud-init en la definición persistente: apagada, es interna a los
  discos y, al revertirla, el nodo queda apagado y como recién creado; con la
  ISO fallaría al revertirla. Un nodo en el que cloud-init informó de errores
  la recibe igual, y el resumen lo marca.
- Ninguna máquina se actualiza sola, y `glusterd`, si se instala, no tiene
  límite de reinicios (`yaml_ficheros_apt_y_glusterd` y `yaml_runcmd`,
  cloudinit.sh). Con las actualizaciones automáticas, `unattended-upgrades`
  actualiza en muchas tandas a una hora al azar, `needrestart` reinicia
  `glusterd` en cada una que toca sus bibliotecas, y la unidad de Ubuntu
  (`StartLimitBurst=6` en una hora) lo deja en `failed` al séptimo arranque, y
  el clúster deja de funcionar (anotado el 18-dic-2026). Por eso todos los
  user-data llevan el fichero de apt `99ci-provision-sin-actualizaciones` (se
  lee después de `20auto-upgrades`) y el drop-in
  `glusterd.service.d/ci-provision-sin-limite.conf`, y sus dos primeras órdenes
  de `runcmd` son `systemctl disable --now` de los dos temporizadores y
  `systemctl daemon-reload` (sin el reinicio final, con `--no-wait`, systemd no
  leería el drop-in). El drop-in va en todas las máquinas: cubre también una
  máquina suelta hecha con `--base` desde una base GlusterFS y la base que se
  construye a mano sobre una máquina normal; sin `glusterd`, systemd no lo usa.
  En los nodos va aunque la base ya lo lleve, porque con `--base` la base puede
  ser de una versión anterior. No se desinstala ni se enmascara nada. En YAML
  una segunda clave `write_files` sustituiría a la primera: en los nodos, estos
  ficheros van en la misma lista que `/etc/hosts`.
- Un dominio solo se trata como del alumno si sus discos están en el silo
  (`dominio_en_silo`): los nombres de dominio son de todo el servidor.
- Lo que decide qué se borra falla en cerrado: si `virsh list --all`, las
  consultas de discos de una máquina o el `qemu-img info` de un disco del silo
  fallan, no se sabe qué discos están en uso ni de qué es copia cada uno, y se
  para con el error 38, con el error de libvirt o de `qemu-img`, antes de
  tocar nada (`cargar_dominios_vecinos` y `filtrar_borrables`; también con
  `--limpiar` y `--base`). Si falla el `domblklist` de una máquina, solo se
  salta si una nueva `virsh list --all` ya no la tiene (otro alumno la acaba
  de eliminar); un fallo de `dominfo` no sirve, porque con libvirt caído
  fallan las dos. Un disco ilegible bloquea solo si se va a borrar algo y él
  se conserva: si también se elimina, no; y al crear sin `--limpiar`
  (`SOLO_CONSULTA=true`), tampoco. En `--eliminar-todo` los discos de las
  máquinas se deciden antes que los sueltos, así que un disco suelto ilegible
  lo para. `--listar` y los menús no se paran: si libvirt falla, no muestran
  máquinas.
- Las máquinas se eliminan siempre con `undefine_dominio`, y todos los
  mensajes que aconsejan eliminar una a mano dan la orden de `orden_undefine`: `virsh undefine` con
  `--snapshots-metadata --managed-save --checkpoints-metadata`. Sin las dos
  últimas, libvirt se niega a eliminar una máquina con estado guardado
  (`virsh managedsave`) o, apagada, con puntos de control. Si falla, el
  error de `virsh`, si lo hay, sale tal cual antes del mensaje del script. No se
  recoge con `$(…)`: en un subshell, las señales vuelven a su efecto normal, y
  un Ctrl+C cortaría la orden mientras el script deshace lo creado. Si falla
  al deshacer, la máquina sigue definida y, como cuando el deshacer se
  interrumpe, se conservan todos los discos y ficheros cloud-init de la
  ejecución, y el script da la orden `--eliminar` con todas sus máquinas. Solo
  se borra el cloud-init de una máquina que ya se eliminó durante la ejecución
  (la de la imagen base del clúster), porque esa orden no la nombra.
- Qué discos usa una máquina lo dice `discos_de_libvirt`, la única lectura
  (la usan la protección del borrado, `dominio_en_silo`, `discos_de_dominio`
  y la comprobación del deshacer). Une las dos definiciones: un disco
  conectado en caliente sin `--persistent` solo está en la activa
  (`virsh domblklist --details`), y uno conectado con `--config`, solo en la
  guardada (`--inactive`). Pide siempre las dos, también con la máquina
  apagada: una consulta más por máquina (con `virsh list --state-running`
  bastaría pedir la guardada a las encendidas). La ruta es todo lo que sigue
  a la columna `Target`, porque un fichero hecho a mano puede tener espacios;
  el espacio del final se quita, por si `virsh` rellena la columna (un
  fichero cuyo nombre acaba en espacio no se reconoce). Si falla cualquiera de
  las dos consultas, la función falla, y la protección del borrado para con
  el error 38. `dominio_en_silo` no cuenta los CD-ROM: una ISO metida en la
  máquina (también la de cloud-init) no la hace dejar de ser del alumno.
- Los discos de las máquinas encendidas. Mientras una máquina está encendida,
  libvirt se queda con sus discos (`dynamic_ownership`): un disco con permisos
  0600 (umask 077, o hecho a mano así) queda en `libvirt-qemu:kvm` y el alumno
  no puede leerlo con `qemu-img` (comprobado en los servidores, 14-dic-2026).
  Si hay discos ilegibles, `respaldos_desde_libvirt` toma de `virsh dumpxml` de
  cada máquina encendida la cadena de cada disco (`cadenas_de_dumpxml`). Que el
  último de la cadena no es copia de nada solo se da por sabido si libvirt la
  cierra con un `<backingStore/>` vacío: una máquina que se apaga mientras se
  consulta da sus discos sin cadena, y siguen ilegibles. Lo que va dentro de
  `<mirror>` (una copia de bloque en curso) no cuenta, y las rutas se pasan de
  XML a texto (`&amp;`, `&apos;`…). Un disco ilegible que no está en ninguna
  cadena sigue con lo dicho en el punto anterior.
- Dos ejecuciones a la vez. El deshacer solo elimina lo que ha creado la suya:
  cada disco se reserva al empezar `crear_maquina`, antes de los ficheros
  cloud-init, creándolo vacío con `set -C` (falla si ya existe: error 21);
  `crear_dominio` no anota un nombre que ya existe; y `revertir_cambios` no
  toca un dominio anotado cuyos discos no están en el silo (otro alumno con el
  mismo `--prefijo`); si no puede comprobarlo (falla `virsh domblklist`), no
  lo toca ni borra los discos, y da la orden `--eliminar`. No hay bloqueo por
  silo: el mismo alumno, desde dos sesiones, puede eliminar con `--limpiar` lo
  que la otra está creando; y si una lleva `--prefijo` igual a su usuario y la
  otra ninguno, las dos usan el mismo dominio y la misma carpeta cloud-init con
  discos de distinto nombre, así que una puede borrar los ficheros cloud-init
  de la otra.
- Una IP fija que responde a `ping` se atribuye a una máquina con la tabla ARP
  del servidor (`dominio_con_ip`): la MAC que da `ip neigh show IP` se busca en
  `virsh domiflist` de cada máquina, porque las hechas a mano no tienen ficheros
  cloud-init en el silo ni tienen por qué llevar el agente de QEMU. Si es la que
  `--limpiar` va a rehacer, la IP vale; si es otra máquina del alumno, el error
  42 la nombra.
- En los servidores (libvirt 8.0), `virsh domifaddr --source arp` y
  `--source lease` vuelven vacíos con una IP fija, aunque la tabla ARP del
  servidor tenga la IP con la MAC de la máquina (11-dic-2026). Para la IP de
  una máquina, `--source agent`; sin el agente, `ip neigh` y `virsh domiflist`.
- Con `--cloud-init`, virt-install arranca la máquina con una definición "de
  instalación" con `on_reboot=destroy` (la persistente tiene `restart`) y
  espera estar presente en el primer reinicio para volver a arrancarla. Con
  `--noautoconsole` no lo está: el primer `reboot` dentro de la máquina la
  apagaría, y una instantánea en caliente guardaría ese `destroy`. Por eso,
  cuando cloud-init termina, el script la apaga y la arranca desde fuera
  (`reiniciar_en_frio`, espera.sh) y comprueba `on_reboot` en `virsh dumpxml`.
  Detectado al grabar el boletín 2 (19-oct-2026).
- Cada disco se conecta con `discard=unmap,detect_zeroes=unmap`. Sin esas
  opciones, QEMU guarda en el qcow2 como datos cada bloque de ceros que escribe
  la máquina, y las órdenes del boletín 2 que recorren un disco entero (un `dd`
  de una unidad, `pvmove`, crear o reconstruir un RAID) escriben sobre todo
  ceros: los discos extra acaban ocupando en el servidor casi su tamaño
  completo. Uno de los servidores se llenó así en diciembre de 2026. Con ellas,
  los ceros no ocupan sitio y lo que la máquina descarta (`fstrim`,
  `lvremove`) se devuelve al servidor. Las máquinas creadas antes no cambian
  (anotado el 10-dic-2026).
- `virsh change-media --eject` con `--live --config` a la vez falla en cuanto
  una de las dos definiciones ya está limpia; se hacen por separado y se
  decide por el estado final (anotado el 21-sep-2026).
- El guest agent responde en cuanto la máquina arranca; para saber si
  cloud-init ha terminado se ejecuta `cloud-init status` dentro de la máquina
  con `virsh qemu-agent-command` (guest-exec). Está comprobado que funciona
  para un usuario normal en los servidores de la asignatura (anotado el
  21-sep-2026).
- Los nodos del clúster son copias COW de la base con un `instance-id`
  nuevo: eso es lo que hace que cloud-init los vuelva a configurar. Con
  `--imagen ubuntu-base` funciona igual: esa imagen trae cloud-init con NoCloud.
- En el user-data solo van claves vigentes en el cloud-init de Ubuntu 24.04
  (`chpasswd: users:`, `ssh_authorized_keys`). Una obsoleta (`chpasswd: list:`,
  `ssh-authorized-keys`) deja el estado en `degraded done`, que el script trata
  como error. Debian 12 (cloud-init 22.4) también acepta la sintaxis nueva
  (anotado el 19-oct-2026).
- Con `--base`, el tipo de imagen (y con él la variante de SO y cómo queda
  `administrador`) se deduce del nombre de la última imagen de su cadena de
  respaldo, o del propio fichero si no es copia de nada
  (`deducir_imagen_de_base`, sin distinguir mayúsculas): si contiene `debian`,
  Debian 12; si empieza por `noble` o contiene `cloudimg`, Ubuntu 24.04; si
  contiene `ubuntu-base` o `gluster`, ubuntu-base. Un
  nombre que no se reconoce se trata como imagen cloud de Ubuntu 24.04, con un
  aviso que remite a `--imagen`. Con `--imagen` no se deduce nada.
- Las imágenes cloud (`imagen_protegida`) no se borran nunca, ni con
  `--limpiar` ni con `--eliminar`/`--eliminar-todo`.
- `tools/build.sh` concatena las librerías **antes** de `src/main.sh` y solo
  elimina de este las líneas `source …/lib/*.sh`: nada de las librerías puede
  ejecutarse a nivel superior dependiendo de variables de `main.sh`, y ningún
  otro texto de `main.sh` debe empezar por `source `.
- El flujo de `main` es `parse_args` → `validar_opciones` →
  `calcular_derivados` → `validar_entorno` → modo. Toda máquina (suelta, base
  GlusterFS o nodo) se crea con `crear_maquina`, que registra lo creado para
  el rollback.
