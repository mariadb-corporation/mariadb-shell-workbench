# MariaDB Shell Workbench on Proxmox VE

An LXC template with the multi-user setup of [`../Debian/`](../Debian/README.md): Debian 13 with
everything installed and the Workbench built, but nothing configured. A container made from it
needs one command. It holds no certificate, password or SSH key; each container makes its own.

| File | Runs | What |
| --- | --- | --- |
| `build-template.sh` | On any machine with Docker | Builds the template in a Docker container it creates and removes |
| `run-dab.sh` | In that container | Makes the template with Proxmox's [Debian Appliance Builder](https://pve.proxmox.com/wiki/Debian_Appliance_Builder) (DAB) |
| `prepare-template.sh` | In DAB's LXC container | Installs the [server package](../Debian/README.md#from-the-server-package), then removes what must not be in a template |
| `../Debian/configure-workbench.sh` | In a container made from the template, as `configure-workbench` | Host name, certificate, Keycloak and its users |

## Building the template

Each release is published with its template; build one to try a change. No Proxmox host is needed, only
Docker, and both MariaDB extensions unpacked in `plugins/`. It builds the server package first, unless
`PACKAGE=<file>` names one:

```sh
deploy/Proxmox/build-template.sh                                     # into dist/
DOCKER_HOST=ssh://<user>@<host> deploy/Proxmox/build-template.sh     # on another machine's Docker
```

The template is for the architecture Docker runs on; Proxmox VE is x64. The build container is
privileged, as DAB starts an LXC container in it. The result,
`debian-13-mariadb-shell-workbench_<version>_<arch>.tar.zst`, goes into the template storage of a
Proxmox host (`/var/lib/vz/template/cache` for the storage `local`), of each one that is to have a
Workbench.

## A Workbench from it

Create an unprivileged container with `nesting=1` (systemd and podman need it), 4 GB of memory for
about two working users, a 16 GB disk or larger, and your SSH key. Then, in it as root:

```sh
configure-workbench workbench.lan alice bob
```

The certificate is one of the container's own CA, unless `CERTIFICATE` says otherwise: see
[Certificates](../Debian/README.md#certificates), also for what each user's machine needs. The
users' initial passwords are in `/etc/mariadb-shell-workbench/initial-passwords`. From the Proxmox
host, `pct exec <id> --` needs the full path, `/usr/local/sbin/configure-workbench`.

More users later, without a restart:

```sh
/opt/mariadb-shell-workbench/deploy/Debian/set-users.sh carol
```
