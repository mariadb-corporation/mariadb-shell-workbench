# MariaDB Shell Workbench on Proxmox VE

An LXC template with the multi-user setup of [`../Debian/`](../Debian/README.md): Debian 13 with
everything installed and the Workbench built, but nothing configured. A container made from it
needs one command. It holds no certificate, password or SSH key; each container makes its own.

| File | Runs | What |
| --- | --- | --- |
| `build-template.sh` | On the development machine | Builds the template on a Proxmox host, in a container it creates and destroys |
| `prepare-template.sh` | In that container | Installs and builds everything, then removes what must not be in a template |
| `configure-workbench.sh` | In a container made from the template, as `configure-workbench` | Host name, certificate, Keycloak and its users |

## Building the template

With both MariaDB extensions unpacked in `plugins/`, root SSH to a Proxmox host, and Debian's
template there (`pveam download local debian-13-standard_...`):

```sh
STORAGE=local-lvm deploy/Proxmox/build-template.sh root@<Proxmox host>
```

The script's header lists the other settings, such as a fixed address where the network has no
DHCP. The build container uses 8 GB of memory. The result is
`debian-13-mariadb-shell-workbench_<version>_<arch>.tar.zst` in the template storage; copy it to
the other nodes' storage, or use a shared one.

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
/opt/mariadb-shell-workbench/deploy/Debian/setup-keycloak-realm.sh workbench.lan carol
```
