# 🚀 ci-provision
### Script para crear máquinas virtuales con cloud-init  
**Asignatura: Sistemas Operativos — Universidad de Sevilla**

---

# 1. 🧠 ¿Qué hace este script?

`ci-provision.sh` automatiza la **creación completa de máquinas virtuales**
basadas en la **imagen cloud de Ubuntu 24.04** (o, si lo pides, la de **Debian 12**),
usando `virt-install` y `cloud-init`, en el servidor de la asignatura. Construye en
un solo comando la infraestructura que necesitan los ejercicios del boletín 2.

Todas las máquinas que crea tienen:

- Usuario `administrador` con tu clave pública SSH y `sudo` sin contraseña.
- Usuario `root` con contraseña `s1st3mas`, **solo para la consola**.
- Consola gráfica activa (`virt-viewer`).
- `qemu-guest-agent` instalado y zona horaria `Europe/Madrid`.
- Sin actualizaciones automáticas. Antes de instalar algo, ejecuta
  `sudo apt update`.
- Si instalas GlusterFS, `glusterd` no tiene límite de reinicios: una
  actualización no lo deja parado.

### ✔ Funcionalidades opcionales
- `--imagen debian12`: parte de Debian 12 en lugar de Ubuntu 24.04 (la máquina del boletín 1).
- `--extra-disks`: crea y conecta 6 discos `vdb`..`vdg` (infraestructura del boletín 2, epígrafe 2.1).
- `--glusterfs`: construye una **imagen base GlusterFS**: instala `glusterfs-server`,
  habilita `glusterd`, vacía `/etc/machine-id` y, al terminar, apaga la máquina y
  elimina su dominio, dejando solo el disco `qcow2` listo para hacer copias.
- `--gluster-cluster`: construye **toda** la infraestructura del boletín 2, epígrafe 2.4
  (imagen base + `server1`..`server4`) en un solo comando.
- `--examen-glusterfs`: deja de cero la **infraestructura de los controles de GlusterFS**
  (la del boletín 2 con siete discos por nodo y Podman en `server4`), con los nodos
  apagados y una instantánea de recién creados.
- `--base`: usa como imagen de partida una que ya tengas en el silo (por ejemplo,
  tu imagen base GlusterFS), en lugar de la imagen cloud.
- `--ssh-pass`: da una contraseña a `administrador` y permite entrar por SSH escribiéndola,
  en lugar de con tu clave pública.
- `--no-root`: no habilita al usuario `root`.
- `--no-virt-viewer`: no habilita la consola gráfica.
- `--limpiar`: elimina las máquinas y discos que el script vaya a crear si ya existen de
  una ejecución anterior. Si construye una imagen base GlusterFS, lo anterior se elimina
  cuando la nueva está lista.
- `--listar`, `--eliminar` y `--eliminar-todo`: ver y eliminar lo que ya tienes, con sus
  discos, sin tocar nunca un disco que use otra máquina.
- Sin argumentos (o con `--menu`): un **asistente con menús** que hace todo lo anterior
  (salvo `--examen-glusterfs`) y te enseña el comando equivalente antes de ejecutarlo.

---

# 2. 📌 Requisitos previos

## **1. Tener el silo creado**
Debe estar configurado en el trayecto:

```
$HOME/imagenesMV/
```

En el disco del servidor donde está, que compartes con los demás usuarios, tienen
que quedar al menos 2 GiB libres: con menos, el script no crea nada (error 32).

## **2. Tener una red virtual creada**
Con el nombre `TU_USUARIO-red`. Compruébalo con:

```bash
virsh net-list
```

Si tu red se llama de otra forma, el script la encontrará igualmente siempre que
empiece por tu nombre de usuario. Si tienes varias, o se llama de otro modo,
indícala con `--red NOMBRE` (ver [opciones avanzadas](#opciones-avanzadas)).

## **3. Imagen cloud de Ubuntu 24.04**

Debe estar ubicada en el silo con el nombre que le da el boletín 2,
**noble-server-cloudimg-amd64.img**:

```
$HOME/imagenesMV/noble-server-cloudimg-amd64.img
```

**Si no está, el script la descarga** (unos 600 MB) la primera vez que lo
ejecutes. Solo la guarda con ese nombre si la descarga termina bien, coincide
con la suma que publica Ubuntu y es una imagen válida. Si los profesores han
dejado una copia en `/home/ssoo-shared`, la copia de allí en lugar de descargarla.

Si usas `--imagen debian12` (la máquina del boletín 1), la imagen es
**debian12.qcow2** (unos 430 MB), y también la descarga el script si falta.

### Para obtenerlas tú mismo, si lo prefieres:

```bash
wget https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img \
     -O $HOME/imagenesMV/noble-server-cloudimg-amd64.img
wget https://cloud.debian.org/images/cloud/bookworm/latest/debian-12-generic-amd64.qcow2 \
     -O $HOME/imagenesMV/debian12.qcow2
```

(con `curl`, cambia `wget … -O FICHERO` por `curl -L … -o FICHERO`)

## **4. Tu clave pública SSH**
En `$HOME/.ssh/id_rsa.pub`. Si no la tienes, créala con `ssh-keygen`.

---

# 3. 📥 Instalación del script

Siempre desde el silo:

```bash
cd $HOME/imagenesMV/
```

### Descargar

**wget:**
```bash
wget https://raw.githubusercontent.com/davgutavi/ci-provision/main/ci-provision.sh \
     -O ci-provision.sh
```

**curl:**
```bash
curl -L https://raw.githubusercontent.com/davgutavi/ci-provision/main/ci-provision.sh \
     -o ci-provision.sh
```

### Permisos
```bash
chmod u+x ci-provision.sh
```

### Todo en un comando

**wget:**
```bash
cd $HOME/imagenesMV && wget https://raw.githubusercontent.com/davgutavi/ci-provision/main/ci-provision.sh -O ci-provision.sh && chmod u+x ci-provision.sh
```

**curl:**
```bash
cd $HOME/imagenesMV && curl -L https://raw.githubusercontent.com/davgutavi/ci-provision/main/ci-provision.sh -o ci-provision.sh && chmod u+x ci-provision.sh
```

### Verificación
```bash
./ci-provision.sh -h
```

---

# 4. ⚙️ Funcionamiento

Ejecuta siempre desde tu silo:

```bash
./ci-provision.sh [opciones] MAQUINA [IP]
./ci-provision.sh [opciones] --gluster-cluster
./ci-provision.sh [opciones] --examen-glusterfs
./ci-provision.sh --listar
./ci-provision.sh --eliminar MAQUINA [MAQUINA...]
./ci-provision.sh --eliminar-todo
./ci-provision.sh                       (asistente con menús)
```

De `MAQUINA` (por ejemplo `server1`) salen el nombre del dominio en libvirt
(`TU_USUARIO-server1`), el nombre de host (`server1`) y el disco principal
(`server1.qcow2`), que el script crea en el silo como copia COW de la imagen cloud
(`noble-server-cloudimg-amd64.img`, o `debian12.qcow2` con `--imagen debian12`).

### Parámetros

| Parámetro | Descripción | Por defecto |
|-----------|-------------|-------------|
| `MAQUINA` | Nombre corto de la máquina: `server1`, `server2`, `gluster-base`... Solo letras, números y guiones | obligatorio |
| `IP` | IP fija dentro de tu red virtual | DHCP |

### Opciones

| Opción | Descripción |
|--------|-------------|
| `--imagen IMAGEN` | Imagen de partida: `noble` (Ubuntu 24.04, por defecto) o `debian12` (Debian 12, la del boletín 1). Para la base GlusterFS hay además `ubuntu-base`, ver [infraestructura GlusterFS](#caso-cluster) |
| `--extra-disks` | Crea y conecta 6 discos extra de 40G (`vdb`..`vdg`). Ver [SERVER1 del boletín 2](#caso-server1) |
| `--glusterfs` | Construye una imagen base GlusterFS y deja solo el disco. Ver [solo la imagen base](#caso-imagen-base) |
| `--gluster-cluster` | Construye la infraestructura completa del boletín 2, epígrafe 2.4. Ver [infraestructura GlusterFS](#caso-cluster) |
| `--examen-glusterfs` | La infraestructura de los controles de GlusterFS, de cero. Ver [infraestructura de los controles](#caso-examen) |
| `--base FICHERO` | Imagen del silo de la que hacer la copia, en lugar de la imagen cloud. Con `--gluster-cluster`, los nodos parten de ella y no se construye la base. El script deduce de qué sistema es; si no lo sabe, te avisa y puedes indicarlo con `--imagen`. Ver [si ya tienes tu imagen base](#caso-base-propia) |
| `--ssh-pass -` | Te pide una contraseña para `administrador` y permite entrar por SSH escribiéndola. Solo caracteres ASCII. También se puede escribir en la orden (`--ssh-pass CONTRASEÑA`), pero entonces la ven los demás usuarios del servidor mientras se ejecuta y queda en tu historial |
| `--no-root` | No habilita al usuario `root` |
| `--no-virt-viewer` | No habilita la consola gráfica. La consola de texto (`virsh console`) sigue funcionando |
| `--limpiar` | Si ya existen los dominios o discos que el script va a crear, los elimina, previa confirmación. **Solo esos**. Si construye una imagen base GlusterFS, los elimina cuando la nueva está lista |
| `--si` | Da por contestadas que sí las confirmaciones de `--limpiar`, `--examen-glusterfs`, `--eliminar` y `--eliminar-todo`. Solo hace falta si lanzas el script sin terminal (desde otro script): entonces, sin `--si`, no elimina nada |
| `--listar` | Muestra tus máquinas (estado, IP, discos) y los discos del silo que no usa ninguna |
| `--eliminar MAQUINA...` | Elimina esas máquinas con sus discos y sus ficheros cloud-init, previa confirmación |
| `--eliminar-todo` | Elimina todas tus máquinas con sus discos y ofrece borrar los discos que queden sin máquina |
| `--menu` | Asistente con menús. Es lo que se abre al ejecutar el script sin argumentos |
| `-h` | Ayuda |
| `--version` | Versión del script |

Hay más opciones para casos particulares en [opciones avanzadas](#opciones-avanzadas).

### 🧭 Asistente con menús

Si ejecutas el script **sin argumentos** desde el servidor (o con `--menu`), se abre
un asistente con menús: eliges qué quieres hacer (una máquina, SERVER1 del boletín 2,
la infraestructura GlusterFS, solo la imagen base, ver o eliminar lo que tienes),
rellenas el nombre, la IP (te enseña las libres de tu red) y las opciones, y antes de
ejecutar te muestra **el comando equivalente**, que es el que aprenderás a escribir.
Todo lo que hace el asistente se puede hacer con las opciones de la tabla anterior.

### ⏳ Qué pasa al ejecutarlo

Tras crear la máquina, el script **espera a que termine de configurarse por
dentro** (instalación de paquetes y ajustes iniciales). Suele tardar entre uno y
tres minutos (más si el servidor está muy cargado, con un máximo de cinco);
mientras tanto verás un contador. Después **la apaga y la vuelve a arrancar**: así
se reinicia con normalidad cuando la reinicies desde dentro, y las instantáneas
que tomes después conservan ese comportamiento. Al terminar muestra un resumen con
los datos de la máquina y su IP.

> ⚠️ Con `--no-wait` (o si la espera se agota) ese último paso no se hace, y la
> máquina **se apagaría en su primer reinicio**. Cuando termine de configurarse,
> apágala y arráncala tú: `virsh shutdown NOMBRE` y, ya apagada, `virsh start NOMBRE`.

### 🧹 Sobre `--limpiar`

El script siempre crea máquinas y discos **nuevos**. Si ya existe alguno de los
que va a crear, se detiene y te dice cuáles son y cómo eliminarlos. Con
`--limpiar` los elimina él, pero **únicamente esos**: nunca toca otro dominio ni
otro fichero de tu silo. Antes de hacerlo te enseña la lista y te pide
confirmación por teclado. Y si uno de esos discos lo está usando cualquier otra
máquina del servidor, o es la imagen base de otras copias, no lo borra: se
detiene y te lo explica. Tampoco toca una máquina que se llame como las tuyas
pero tenga sus discos fuera de tu silo (puede ser de otro usuario).

Si la orden construye una imagen base GlusterFS (`--glusterfs` o
`--gluster-cluster` sin `--base`), solo elimina al empezar la máquina que se
llame como la imagen base, si existe (con su disco, si nada depende de él), y
el disco `.nueva` de una construcción anterior. Lo demás de la lista (los
nodos, sus discos y la imagen base anterior) lo elimina cuando la base nueva
está lista. Si ya tenías una imagen base, la nueva se construye con `.nueva`
delante de la extensión (por ejemplo, `gluster-base.nueva.qcow2`) y al final
toma el nombre de la anterior. Si la base nueva no llega a estar lista, todo lo
demás sigue como estaba.

Con una IP fija, el script comprueba también que no la tenga ya otra de tus
máquinas y que no responda nada en ella (con `--limpiar`, la máquina que se
rehace no cuenta, aunque esté encendida).

### 🗂️ Ver y eliminar lo que ya tienes

```bash
./ci-provision.sh --listar
```

Muestra tus máquinas (las que empiezan por `TU_USUARIO-`), con su estado, su IP y
sus discos, y después los discos del silo que no usa ninguna máquina (por ejemplo
`gluster-base.qcow2`, que es la imagen de la que son copia los nodos, o las
imágenes cloud). Solo cuenta como tuya una máquina con todos sus discos en tu
silo (una ISO metida en su CD-ROM no cuenta): si le has conectado un disco de
otra carpeta, no sale aquí y el script no la elimina.

```bash
./ci-provision.sh --eliminar server1
```

Elimina `TU_USUARIO-server1` con **todos** sus discos (los que tenga conectados,
según libvirt) y sus ficheros cloud-init, tras enseñarte la lista y pedir
confirmación. Puedes indicar varias máquinas a la vez; para deshacer la
infraestructura GlusterFS entera:

```bash
./ci-provision.sh --eliminar server1 server2 server3 server4 gluster-base
```

Nunca borra un disco que esté usando otra máquina (tuya o no), ni una imagen de la
que dependan otras copias que se conservan, aunque sea a través de otra copia: en
ese caso lo conserva y te dice por qué. Si no puede comprobarlo (libvirt no responde,
o no puede leer un disco del silo que podría ser copia de lo que se elimina), no
elimina nada y te lo dice (error 38).

```bash
./ci-provision.sh --eliminar-todo
```

Elimina todas tus máquinas con sus discos y, en una segunda pregunta, los discos del
silo que queden sin máquina. Las imágenes cloud (`noble-server-cloudimg-amd64.img` y
`debian12.qcow2`) no se tocan nunca. Con `--dry-run`, las tres opciones solo enseñan
lo que harían.

---

# 📘 Notas sobre los ejemplos

- **usuario** = tu usuario en el servidor  
- **192.168.XXX.Y** = una IP de tu red virtual privada  
- **soserver** = avantasia / warcry / megadeth  

---

<a id="casos-de-uso"></a>
# 5. 🧪 Casos de uso

---

## 🟦 **1️⃣ Máquina básica**

### **Ubuntu 24.04 con DHCP**

```bash
./ci-provision.sh server1
```

### **Con IP fija**

```bash
./ci-provision.sh server1 192.168.XXX.2
```

### **Debian 12, como la del boletín 1**

```bash
./ci-provision.sh --imagen debian12 server1 192.168.XXX.2
```

### **Permitiendo además entrar por SSH con contraseña**

```bash
./ci-provision.sh --ssh-pass - server1
```

El script te pide la contraseña (no se ve al escribirla).

---

<a id="caso-server1"></a>
## 🟩 **2️⃣ SERVER1 del boletín 2 — Epígrafe 2.1**

### **Máquina con IP fija y seis discos extra**

```bash
./ci-provision.sh --extra-disks server1 192.168.XXX.2
```

Crea `usuario-server1`, con Ubuntu 24.04, hostname `server1`, la IP `.2` de tu red
y seis discos de 40G en el silo, `server1-vdb.qcow2`..`server1-vdg.qcow2`,
conectados como `vdb`..`vdg`. Queda lista para todo el resto del bloque:

- puedes tomar y revertir **instantáneas** (`virsh snapshot-create-as … --atomic`)
  en cuanto el script termina, encendida o apagada;
- `root` tiene la contraseña `s1st3mas` en la consola, que es la que te pedirá la
  máquina si arranca en **modo de emergencia** (epígrafe 2.3);
- `apt` funciona, para instalar lo que pidan los ejercicios (por ejemplo, `lvm2`):
  ejecuta antes `sudo apt update`, porque la máquina no se actualiza sola.

### **Si `server1` ya existía y quieres rehacerla desde cero**

```bash
./ci-provision.sh --limpiar --extra-disks server1 192.168.XXX.2
```

---

<a id="caso-cluster"></a>
## 🟥 **3️⃣ Infraestructura GlusterFS del boletín 2 — Epígrafe 2.4**

### **Todo en un comando**

```bash
./ci-provision.sh --gluster-cluster
```

Crea, en dos fases:

1. **Una imagen base** `gluster-base.qcow2` (Ubuntu 24.04, copia COW de la misma
   imagen cloud que SERVER1), con `glusterfs-server` instalado, `glusterd`
   habilitado y sin límite de reinicios, la zona horaria `Europe/Madrid` y el
   `machine-id` vacío. Se
   construye en una máquina provisional (`usuario-gluster-base`) que, al terminar,
   se apaga y se elimina; el disco **se conserva**, porque los nodos son copias
   COW de él.
2. **Cuatro nodos** `usuario-server1`..`usuario-server4`, cada uno con:
   - IP fija `192.168.XXX.10`, `.11`, `.12` y `.13`
   - `/etc/hosts` con los cuatro nombres
   - 3 discos extra de 40G (`vdb`, `vdc` y `vdd`), formateados en xfs y montados
     en `/gluster1`, `/gluster2` y `/gluster3` desde `/etc/fstab`
   - `glusterd` en marcha, su propio `machine-id` y el cliente de Gluster
   - 1 vCPU y 1 GB de RAM

Los cuatro nodos arrancan en paralelo y el script espera a que todos terminen.
En total tarda unos tres minutos. Con el servidor muy cargado puede tardar
bastante más: el script lo avisa al empezar, y espera hasta 15 minutos a la
imagen base y hasta 5 a los nodos.

> ⚠️ **No borres `gluster-base.qcow2`** mientras existan los nodos.

### **Variantes**

```bash
./ci-provision.sh --gluster-cluster --discos-nodo 7          # 7 discos por nodo (vdb..vdh), como crea-entorno.sh
./ci-provision.sh --gluster-cluster --imagen ubuntu-base     # base hecha como en la construcción manual del boletín
```

Con `--imagen ubuntu-base`, la base es una **copia completa** (64G) de
`/home/ssoo-shared/ubuntu-base.qcow2`, la imagen del boletín 1, y en los nodos
`administrador` conserva la contraseña de esa imagen (que `sudo` pide); el script
solo le añade tu clave pública. Con `--discos-nodo`, solo los tres primeros discos
se formatean y se montan.

### **Si ya tenías máquinas de otros ejercicios**

Si existen `usuario-server1`..`4` o sus discos, el script se detendrá y te lo
dirá. Para que los elimine él:

```bash
./ci-provision.sh --limpiar --gluster-cluster
```

<a id="caso-base-propia"></a>
### **Si ya tienes tu imagen base y solo quieres los nodos**

Con `--base` no se construye la base: los cuatro nodos se crean directamente
como copias de la imagen que indiques, que **no se toca** (ni siquiera con
`--limpiar`). Tarda alrededor de un minuto.

```bash
./ci-provision.sh --gluster-cluster --base gluster-base.qcow2
```

<a id="caso-imagen-base"></a>
### **Solo la imagen base**

```bash
./ci-provision.sh --glusterfs gluster-base
```

Deja `gluster-base.qcow2` en el silo, sin máquina; espera hasta 15 minutos a que
esté lista. Después puedes crear los nodos con el comando anterior, o hacerlo tú
siguiendo el epígrafe 2.4 del boletín 2. Para crear una máquina suelta a partir de
esa imagen también sirve `--base`:

```bash
./ci-provision.sh --base gluster-base.qcow2 server1 192.168.XXX.10
```

<a id="caso-examen"></a>
## 🟪 **4️⃣ Infraestructura de los controles de GlusterFS**

```bash
./ci-provision.sh --examen-glusterfs
```

Solo si te lo pide tu profesor. Deja la infraestructura de los controles de
GlusterFS **recién creada, desde cero**, con una sola orden. No está en el
asistente.

**Qué hace, en este orden:**

1. **Te enseña lo que va a eliminar** de esta infraestructura, si ya la
   tienes: las máquinas `usuario-server1`..`usuario-server4`, los discos que va
   a crear (`server1.qcow2`, `server1-vdb.qcow2`...) y la imagen base
   `gluster-base.qcow2`. **Se pierde todo lo que hayas hecho en esas máquinas**
   (por ejemplo, el boletín 2). Te enseña la lista exacta y te pregunta; si
   contestas que no, no crea ni elimina nada. Nunca toca otras máquinas ni otros
   ficheros de tu silo: si una de esas máquinas tenía un disco con otro nombre,
   ese disco se queda.
2. **Construye la imagen base** nueva, como en el
   [boletín 2](#caso-cluster): Ubuntu 24.04 con `glusterfs-server` instalado y
   `glusterd` habilitado. Si ya tenías una, la nueva se construye como
   `gluster-base.nueva.qcow2`.
3. **Con la base nueva lista, elimina lo de la lista** (los restos de una base a
   medias, si los hay, los elimina al empezar) y la base nueva pasa a llamarse
   `gluster-base.qcow2`. Si la base nueva no llega a estar lista (por ejemplo,
   porque el servidor está muy cargado), tus nodos no se eliminan: siguen como
   estaban, con su instantánea `estado_inicial` si la tenían.
4. **Crea los cuatro nodos** (a `server4` le instala además Podman) y espera a
   que terminen de configurarse. Después los apaga y los vuelve a arrancar, para
   que usen su configuración definitiva.
5. **Los apaga y toma de cada uno la instantánea `estado_inicial`**, con la
   máquina apagada. **Los deja apagados.**

**La infraestructura que queda:**

| | Cada nodo (`server1`..`server4`) |
|---|---|
| Máquina | `usuario-server1`..`usuario-server4`, con nombre de host `server1`..`server4` |
| IP fija | `192.168.XXX.10`, `.11`, `.12` y `.13` de tu red |
| Sistema | Ubuntu 24.04, copia COW de `gluster-base.qcow2` |
| RAM y vCPU | 1 GB y 1 vCPU |
| Discos extra | **Siete** de 40G: `vdb`..`vdh` |
| Formateados | `vdb`, `vdc` y `vdd`, en xfs y montados en `/gluster1`, `/gluster2` y `/gluster3` (desde `/etc/fstab`) |
| Sin formatear | `vde`, `vdf`, `vdg` y `vdh`: sin particiones ni sistema de ficheros |
| GlusterFS | `glusterfs-server` instalado y `glusterd` habilitado (arranca con el nodo y no tiene límite de reinicios) |
| Podman | Instalado **solo en `server4`** |
| `/etc/hosts` | Con los cuatro nombres (`server1`..`server4`) y sus IP |
| Acceso | `ssh administrador@IP` con tu clave pública (`sudo` sin contraseña); por consola, `root` con contraseña `s1st3mas`. Ver [accesos](#accesos) |

Tarda unos cinco minutos: algo más que la infraestructura del boletín 2, porque
instala Podman y, al final, apaga los nodos y toma las instantáneas. Con el
servidor muy cargado puede tardar bastante más: el script lo avisa al empezar, y
espera hasta 15 minutos a la imagen base y otros 15 a los nodos. Al terminar
enseña un resumen con todo esto y con las órdenes de abajo.

Para **arrancarlos** (en lugar de `usuario`, tu usuario, o tu `--prefijo` si
usaste uno):

```bash
for n in server1 server2 server3 server4; do virsh start usuario-$n; done
```

Para **volver a dejarlos como recién creados** sin construirlos de nuevo, se
revierte la instantánea `estado_inicial` de los cuatro. Se pierde todo lo que
hayas hecho en ellos. No hace falta apagarlos antes: los que estén encendidos se
apagan. Quedan apagados; después, arráncalos como arriba:

```bash
for n in server1 server2 server3 server4; do virsh snapshot-revert usuario-$n estado_inicial; done
```

Si algún nodo se quedó sin la instantánea, el resumen lo dice y te da la orden
sin él.

> ⚠️ **No borres `gluster-base.qcow2`** mientras existan los nodos: son copias suyas.

**Opciones:** se combina solo con `--si`, `--prefijo`, `--ip-inicial`, `--red`,
`--ram`, `--vcpus`, `--no-root`, `--no-virt-viewer` y `--dry-run` (`--limpiar` se
admite, pero no hace falta). Con cualquier otra opción de crear o gestionar
máquinas, o con un nombre de máquina, da el error 10 y no toca nada. Con
`--dry-run` te enseña lo que eliminaría y crearía, sin hacerlo.

**Crea lo mismo que** `./ci-provision.sh --limpiar --gluster-cluster --discos-nodo 7`,
salvo dos cosas: esa orden no instala Podman en `server4` y deja los nodos
encendidos y sin instantánea.

**Si algo falla:**

- **Discos que no se pueden eliminar** (error 21): los usa otra máquina o hay
  copias suyas. Pasa, por ejemplo, con nodos hechos a mano cuyos discos se llaman
  de otra forma: elimínalos antes con `--eliminar`, que borra los discos que
  tienen conectados. Si los discos de una máquina tuya están fuera del silo,
  tienes que eliminarla tú con `virsh`.
- **Un nodo hecho a mano está encendido en su IP**: si se llama como uno de los
  que se van a crear (`TU_USUARIO-server1`…) y sus discos están en tu silo, el
  script lo elimina y lo vuelve a crear, como a los demás (te lo enseña antes en
  la lista de lo que va a eliminar).
- **Otra máquina tuya tiene una de las IPs** (error 42): el mensaje la nombra y
  te da la orden para eliminarla.
- **Algo responde ya en una IP y no es una máquina de tu silo** (error 42):
  búscala con `virsh list --all`. Si es tuya, elimínala y repite la orden; si
  no, avisa a tu profesor.
- **El DHCP de tu red ocupa las `.10` a `.13`** (error 42): el mensaje te da la
  orden con `--ip-inicial` y el número que vale en tu red.
- **Un nodo se queda sin la instantánea** (no se apagó a tiempo, o no terminó de
  configurarse): el resumen lo marca con `OJO`. Lo más seguro es repetir la
  orden, que elimina los cuatro nodos y los vuelve a crear. Si el servidor está
  muy cargado, el resumen aconseja hacerlo más tarde.
- **cloud-init informa de errores en un nodo**: el resumen también lo marca con
  `OJO`. El nodo tiene la instantánea, pero guarda ese estado: repite la orden.
  Si el nodo es `server4`, el resumen dice además que Podman está sin confirmar.
- **Interrumpes la orden** (Ctrl+C) cuando los nodos ya están creados: no se
  deshace nada y pueden quedar unos nodos con la instantánea y otros sin ella.
  Repite la orden.
- **Falla la imagen base** (error 71): la máquina se conserva para que puedas
  mirarla. Si ya tenías los nodos, siguen como estaban. Repite la misma orden y
  la vuelve a construir.
- **La imagen base no termina en 15 minutos, o no se apaga** (error 70): si ya tenías los nodos,
  siguen como estaban, con su instantánea `estado_inicial` si la tenían. Repite
  la orden cuando el servidor esté menos cargado.

---

<a id="accesos"></a>
# 6. 🔐 Accesos configurados

## Usuario `administrador`

| Acceso | Requisitos | Estado |
|--------|------------|--------|
| SSH con tu clave pública | Ninguno | ✔ Siempre |
| SSH escribiendo contraseña | `--ssh-pass` | ✔ con la contraseña que elijas |
| Consola (`virsh console` / virt-viewer) | `--ssh-pass` | ✔ con la contraseña que elijas |

## Usuario `root`

| Acceso | Requisitos | Estado |
|--------|------------|--------|
| SSH | – | ❌ Prohibido |
| Consola (`virsh console` / virt-viewer) | Ninguno | ✔ contraseña `s1st3mas` |

Con `--no-root`, el usuario `root` queda sin contraseña y no se puede entrar con
él por ningún medio.

En las máquinas hechas con `--imagen ubuntu-base`, `administrador` tiene además la
contraseña de esa imagen (la del boletín 1), con la que puede entrar por SSH y por
consola, y que `sudo` le pide. Con `--no-virt-viewer`, la máquina no tiene consola gráfica;
`virsh console` sigue funcionando.

### Ejemplos

```bash
ssh administrador@192.168.XXX.Y
virsh console usuario-server1
virt-viewer --connect qemu+ssh://usuario@soserver.lsi.us.es/system usuario-server1
```

> 💡 Si al conectar por SSH ves un aviso `REMOTE HOST IDENTIFICATION HAS CHANGED`,
> es que esa IP la tuvo antes otra máquina tuya. El script te avisa al terminar y
> te da el comando `ssh-keygen -R` para resolverlo.

> 💡 De `virsh console` se sale con `Ctrl+]`. En los teclados españoles de Mac, `]`
> se obtiene con `⌥ Option + Shift + 9` y la combinación no funciona; cambia el
> carácter de escape al entrar, y sal entonces con `Ctrl+G`:
> ```bash
> virsh -e '^G' console usuario-server1
> ```
> No uses `Ctrl+X`: es la que cierra `nano` y, dentro de la consola, cerraría la
> consola en lugar del editor.

---

# 7. 🧩 Archivos generados

En el silo:

```
noble-server-cloudimg-amd64.img   imagen cloud de Ubuntu 24.04 (la descarga el script)
debian12.qcow2                    imagen cloud de Debian 12 (solo con --imagen debian12)
server1.qcow2                     disco principal (copia COW de la imagen cloud)
server1-vdb.qcow2 … server1-vdg.qcow2   discos extra, si se pidieron
cloudinit-usuario-server1/
 ├── cip-user.yaml
 ├── cip-meta.yaml
 └── cip-net.yaml                 solo si hay IP estática
```

Los discos extra se llaman siempre `MAQUINA-vdX.qcow2`, que es el nombre que
usan los ejercicios del boletín (por ejemplo, `virsh detach-disk usuario-server1
$PWD/server1-vdb.qcow2`).

Con `--gluster-cluster` se genera un directorio `cloudinit-*` por máquina (la
base y cada nodo), los discos `server1.qcow2`..`server4.qcow2` con sus
`serverN-vdb.qcow2`..`serverN-vdd.qcow2`, y queda además `gluster-base.qcow2`, la
imagen de la que son copia los cuatro nodos. Con `--dry-run`, los ficheros van a `cloudinit-*.dry-run/`;
esos directorios los puedes borrar cuando quieras.

> ⚠️ Los ficheros `cloudinit-*` contienen las contraseñas en texto plano, así que
> el directorio se crea con permisos `700` (solo tú puedes leerlo). Recuerda que
> el servidor de la asignatura es compartido con el resto de la clase.

---

# 8. 🧨 Códigos de error

| Código | Descripción | Solución |
|--------|-------------|-----------|
| **10** | Faltan o sobran parámetros, opciones incompatibles, una `--imagen` que no existe o una máquina llamada como una imagen cloud | Revisa la sintaxis: `MAQUINA [IP]` |
| **11** | Falta el valor de una opción, o está vacío | Escríbelo después de la opción, separado por un espacio |
| **12** | Opción desconocida, obsoleta o escrita con `=` | Consulta `-h`; las opciones van separadas de su valor por un espacio |
| **13** | RAM, vCPUs, `--discos-nodo` o `--ip-inicial` no válidos | Números; mínimo 512 MB y 1 vCPU; de 3 a 7 discos por nodo; IP inicial de 2 a 250 |
| **14** | Contraseña con caracteres no ASCII | Sin tildes ni `ñ`: no podrías teclearla en la consola |
| **15** | Tamaño de disco no válido, o menor que la imagen de partida | Formato `40G`, `20G`, `512M`; nunca menor que la imagen |
| **16** | Nombre de disco o de imagen no válido | Solo el nombre del fichero, sin rutas |
| **20** | Nombre de máquina o prefijo (`--prefijo`) no válido | Solo letras, números y guiones; sin tu usuario delante |
| **21** | Ya existe el dominio o algún disco, o un disco lo usa otra máquina. También, si otra ejecución del script está creando los mismos discos a la vez | El mensaje indica cómo eliminarlos, o usa `--limpiar` (con `--examen-glusterfs` ya va incluido). Si es otra ejecución, espera a que termine y mira con `--listar`. Si la máquina no es tuya (sus discos no están en tu silo), usa otro nombre u otro `--prefijo`. Si el mensaje dice que una imagen `….nueva.qcow2` ya está terminada, sigue sus indicaciones: esa imagen se conserva hasta que repitas la orden |
| **22** | No hay nada que eliminar, o no se ha podido eliminar | Comprueba el nombre con `--listar` |
| **23** | Había que confirmar y no hay terminal para preguntar | Ejecútalo desde una terminal, o añade `--si` si de verdad quieres hacerlo sin preguntas |
| **30** | No existe el silo | Crear `$HOME/imagenesMV` y mapearlo en el hipervisor |
| **31** | No existe la clave pública, o el fichero no contiene una sola clave | `ssh-keygen` |
| **32** | Quedan menos de 2 GiB libres en el disco del servidor donde está tu silo, que compartes con los demás usuarios. No se crea ni se elimina nada. Se comprueba también con `--dry-run` | Mira lo que tienes con `--listar` y elimina con `--eliminar MAQUINA` lo que no uses. Si no basta, avisa al profesor |
| **37** | No se ha podido descargar la imagen base, no coincide con su suma publicada, o la que hay está corrupta | El mensaje indica el `wget` manual, o el `rm` para que el script la vuelva a descargar |
| **38** | Faltan herramientas (incluido `wget`/`curl` para descargar la imagen, o `whiptail` para `--menu`), no hay conexión con libvirt, o al comprobar qué se puede eliminar (también con `--limpiar` o `--base`) no se han podido consultar las máquinas o un disco del silo que podría ser copia de lo que se elimina; entonces no se toca nada | Si es libvirt, reinténtalo pasado un momento. Si el mensaje nombra un disco, mira sus permisos con `ls -l` o, si está dañado y no lo necesitas, elimínalo como indica. Si sigue, avisa al profesor |
| **39** | La imagen indicada con `--base` no existe, no es un `qcow2`, le falta la imagen de la que es copia o es el disco de una máquina; o no está `/home/ssoo-shared/ubuntu-base.qcow2` (con `--imagen ubuntu-base`) | Revisa el nombre; debe estar en el silo. Sin ubuntu-base, usa la imagen por defecto |
| **40** | No se encuentra tu red virtual, o el nombre dado a `--red` no es válido | Créala con el nombre `TU_USUARIO-red`, o usa `--red` |
| **41** | IP no válida o fuera de tu red | El mensaje indica las IPs libres de tu red |
| **42** | IP ocupada: por el DHCP, por una reserva, por otra de tus máquinas o por algo que ya responde en ella | Si la IP la tiene una máquina tuya, el mensaje la nombra y dice cómo eliminarla; si no, indica las IPs libres de tu red (y, en el clúster, qué `--ip-inicial` usar) |
| **43** | No se puede interpretar la red | Revisar `virsh net-dumpxml TU_RED` |
| **44** | Tienes varias redes virtuales | Indica cuál con `--red` |
| **45** | Tu red virtual está inactiva | `virsh net-start TU_RED` |
| **70** | No se ha podido confirmar que la imagen base GlusterFS haya terminado en 15 minutos, o no se ha apagado | Repite la orden cuando el servidor esté menos cargado (si lo está mucho, el mensaje lo dice). Si ya tenías una imagen base o nodos, siguen como estaban |
| **71** | cloud-init ha fallado en la imagen base GlusterFS | La máquina se conserva: revísala con `virsh console`; después repite con `--limpiar` (con `--examen-glusterfs`, la misma orden). Si ya tenías una imagen base o nodos, siguen como estaban |

---

<a id="opciones-avanzadas"></a>
# 9. 🔧 Opciones avanzadas

No las necesitas en los [casos de uso](#casos-de-uso).

| Opción | Descripción |
|--------|-------------|
| `--dry-run` | Comprueba los datos y muestra lo que se haría, **sin crear nada** |
| `--no-wait` | No espera a que la máquina termine de configurarse (no válida con `--glusterfs`; con `--gluster-cluster` solo afecta a los nodos: la imagen base se espera siempre) |
| `--red NOMBRE` | Red virtual a usar, si no se llama `TU_USUARIO-red` o tienes varias |
| `--prefijo PREFIJO` | Sustituye a tu usuario en los nombres de todo lo que crea el script (dominios y discos). Ver abajo |
| `--disco NOMBRE` | Nombre del disco principal (por defecto `MAQUINA.qcow2`) |
| `--tam TAMAÑO` | Tamaño del disco principal (por defecto `40G`, o el de la imagen de partida si es mayor) |
| `--discos-nodo N` | Discos extra por nodo del clúster, de 3 a 7 (por defecto 3; con 7, como `crea-entorno.sh`) |
| `--ip-inicial N` | IP del primer nodo del clúster: `.N`, `.N+1`… (por defecto 10). Solo si el DHCP de tu red ocupa las `.10`–`.13`; el script te dice qué número usar |
| `--ram MB` | Memoria (por defecto 2048; en el clúster, 1024 por nodo) |
| `--vcpus N` | vCPUs (por defecto 2; en el clúster, 1 por nodo) |

### `--dry-run`

Ejecuta todas las comprobaciones, genera los ficheros cloud-init y muestra el
comando `virt-install` exacto que se lanzaría, pero **no crea la máquina, ni los
discos, ni modifica nada**. Sirve para comprobar que los datos son correctos
antes de invertir un par de minutos, y para ver el comando que hay detrás del
script.

```bash
./ci-provision.sh --dry-run --extra-disks server1 192.168.XXX.2
./ci-provision.sh --dry-run --gluster-cluster
```

Los ficheros de la simulación se escriben en `cloudinit-DOMINIO.dry-run/`, así
que nunca sobrescriben los de una máquina que ya exista. Combinado con
`--limpiar`, solo enumera lo que se eliminaría.

### `--no-wait`

Devuelve el control en cuanto la máquina está creada. Ten en cuenta que entonces
la máquina **seguirá configurándose por dentro** durante un rato: si entras
enseguida, puede que los paquetes instalados por cloud-init todavía no estén
disponibles.

### `--prefijo`

Por defecto las máquinas se llaman `TU_USUARIO-MAQUINA` y los discos `MAQUINA.qcow2`.
Con `--prefijo PREFIJO`, el prefijo sustituye a tu usuario en **todo lo que crea el
script**: dominios `PREFIJO-MAQUINA`, discos `PREFIJO-MAQUINA.qcow2` y
`PREFIJO-MAQUINA-vdb.qcow2`, imagen base `PREFIJO-gluster-base.qcow2` y directorios
`cloudinit-PREFIJO-*`. Así puedes tener dos juegos de máquinas en el mismo silo sin
que se pisen, y `--limpiar` nunca toca los del otro prefijo. El hostname (`server1`) y
la red no cambian. Si además usas `--disco`, ese nombre manda tal cual, sin prefijo.
Los nombres de las máquinas son de todo el servidor: elige un prefijo que no vaya a usar
otro compañero.

```bash
./ci-provision.sh --prefijo demo --gluster-cluster
```

crea `demo-gluster-base.qcow2` y `demo-server1`..`demo-server4` (con `demo-server1.qcow2`,
`demo-server1-vdb.qcow2`, etc.) dejando intactos tus `TU_USUARIO-server1`..`4`.

---

# 10. 👨‍🏫 Autor

**David Gutiérrez Avilés**  
Profesor Titular de Universidad  
Departamento de Lenguajes y Sistemas Informáticos  
Universidad de Sevilla

Script utilizado en las prácticas de **Sistemas Operativos**.
