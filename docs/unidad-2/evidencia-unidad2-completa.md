# Evidencia Unidad II — Hardening, usuarios, Samba, FTPS, OpenLDAP

Fecha: 2026-07-17 (relojes de las VMs en UTC: 2026-07-18)

## 1. Hardening SSH (las 5 VMs)

### ANTES — password aceptado (evidencia obligatoria)

```
10.0.50.21: password ACEPTADO      10.0.50.30: password ACEPTADO
10.0.50.22: password ACEPTADO      10.0.50.40: password ACEPTADO

$ sudo sshd -T | grep -E 'passwordauth|permitroot|pubkey'
permitrootlogin without-password
pubkeyauthentication yes
passwordauthentication yes        ← el problema

$ cat /etc/ssh/sshd_config.d/50-cloud-init.conf
PasswordAuthentication yes        ← el culpable (lo dejó subiquity/cloud-init)
```

### Cambio aplicado

`/etc/ssh/sshd_config.d/40-hardening.conf` en las 5 VMs:

```
PasswordAuthentication no
PermitRootLogin no
PubkeyAuthentication yes
```

Clave del diseño: sshd toma el **primer** valor que lee y los `Include` de
`sshd_config.d/` van en orden lexicográfico → `40-` gana a `50-cloud-init.conf`
(que además quedó renombrado a `.disabled`). Validado con `sshd -t` antes de
cada restart, y **verificada la entrada por llave tras cada VM antes de pasar
a la siguiente** (nunca cerrar la puerta con uno dentro).

### DESPUÉS — password rechazado en las 5

```
10.0.50.21: RECHAZADO — Permission denied (publickey).
10.0.50.22: RECHAZADO — Permission denied (publickey).
10.0.50.30: RECHAZADO — Permission denied (publickey).
10.0.50.40: RECHAZADO — Permission denied (publickey).
127.0.0.1 (vm-infra): RECHAZADO — Permission denied (publickey).

$ sudo sshd -T | grep -E 'passwordauth|permitroot|pubkey'
permitrootlogin no
pubkeyauthentication yes
passwordauthentication no
```

## 2. Usuarios y grupos (mínimo privilegio)

- vm-app1 / vm-app2: grupo `deploy`, operador `deployer` (llave ssh),
  usuario de servicio `svc-portafolio` con shell `/usr/sbin/nologin`.
- vm-db: grupo `dbadmin`, operador `dbops`, servicio `svc-backup` (nologin).
- Sudoers en `/etc/sudoers.d/` (validados con `visudo -cf`, permisos 440):

```
%deploy  ALL=(ALL) NOPASSWD: /usr/bin/systemctl restart portafolio.service,
                             /usr/bin/systemctl status portafolio.service,
                             /usr/bin/journalctl -u portafolio.service *
%dbadmin ALL=(ALL) NOPASSWD: /usr/bin/systemctl restart postgresql,
                             /usr/bin/systemctl status postgresql,
                             /usr/bin/pg_dump *, /usr/bin/pg_dumpall *
```

Verificación (`sudo -l` como deployer):

```
User deployer may run the following commands on vm-app1:
    (ALL) NOPASSWD: /usr/bin/systemctl restart portafolio.service, ...
```

## 3. Samba en vm-nas (sobre RAID1)

Primero el RAID1 con mdadm (los 2 discos de 2G planificados desde Fase 0):

```
md0 : active raid1 vdc[1] vdb[0]
      2094080 blocks super 1.2 [2/2] [UU]
/dev/md0   2,0G   24K  1,9G   1% /srv/nas    (ext4, usrquota,grpquota en fstab)
```

Share `[compartido]` en `/srv/nas/compartido` (grupo `nasusers`, setgid 2770):
`valid users = @nasusers`, `write list = @nasusers`, masks 0660/0770,
`log level = 2` en [global]. `testparm`: OK.

Cuota: `setquota -u fileuser 102400 122880 0 0 /srv/nas` (soft 100M, hard 120M).

Prueba desde vm-db:

```
$ smbclient //10.0.50.40/compartido -U fileuser -c 'put ...; ls'
  prueba-smb.txt   A   36  Sat Jul 18 01:39:35 2026
  102400 blocks of size 1024. 102396 blocks available   ← la CUOTA como tamaño
$ smbclient ... -U nadie%mal
  tree connect failed: NT_STATUS_ACCESS_DENIED           ← sin credenciales, fuera

repquota /srv/nas:
fileuser  --  0  102400  122880   1  0  0
```

## 4. FTPS en vm-infra (vsftpd)

Config: `ssl_enable=YES` (cert autofirmado CN=ftp.portafolio.local),
`force_local_data_ssl/logins_ssl=YES`, `chroot_local_user=YES`,
`userlist_enable=YES` + `userlist_deny=NO` (lista blanca: solo `ftpuser`),
`local_max_rate=1048576` (1 MB/s), pasivo 40000–40100.

### Fallo encontrado y diagnóstico (vale como evidencia de troubleshooting)

Servicio moría con `status=2/INVALIDARGUMENT` y **sin mensaje en el journal**.
Con `strace` se encontró la causa doble:

```
write(0, "500 OOPS: ", 10) = -1 EBADF
write(0, "unrecognised variable in config file: ssl_tlsv1_2", 49) = -1 EBADF
```

1. `ssl_tlsv1_2` no existe en vsftpd 3.0.5 (la opción correcta es `ssl_tlsv1`).
2. vsftpd escribe sus errores al **fd 0** (convención heredada de inetd, donde
   stdin ES el socket); bajo systemd stdin es /dev/null de solo lectura →
   EBADF → el error se pierde. Por eso el journal quedaba mudo.

### Prueba de transferencia cifrada (desde vm-db)

```
* SSL connection using TLSv1.3 / TLS_AES_256_GCM_SHA384
*  subject: C=PE; ST=Huanuco; L=Huanuco; O=UNHEVAL; CN=ftp.portafolio.local
UPLOAD OK  →  -rw-r--r-- 1001 1001 54 Jul 18 01:36 prueba-ftps.txt
LIST OK    →  descarga round-trip con contenido íntegro
```

## 5. OpenLDAP en vm-infra + cliente PAM/NSS en vm-app1

Servidor: slapd con sufijo `dc=portafolio,dc=local` (preseed debconf),
OUs `people` y `groups`, grupo posix `ldapusers` (gid 10000) y usuarios
`lucia` (uid 10001) y `mario` (uid 10002) con password SSHA (`slappasswd`).

Cliente vm-app1: `libnss-ldapd` + `libpam-ldapd` + `nslcd` apuntando a
`ldap://10.0.50.10/`, NSS con `ldap` en passwd/group/shadow, y
`pam_mkhomedir` activado:

```
$ getent passwd lucia
lucia:x:10001:10000:Lucia Prueba:/home/lucia:/bin/bash
$ id mario
uid=10002(mario) gid=10000(ldapusers) groups=10000(ldapusers)

Login PAM real:
LOGIN-OK: usuario=lucia uid=10001 grupos=ldapusers
drwxr-x--- 2 lucia ldapusers /home/lucia    ← home creado por pam_mkhomedir

Password incorrecto:
su: Authentication failure                   ← control negativo
```

## Estado final

| Servicio | VM | Estado |
|---|---|---|
| SSH hardening | las 5 | passwordauth no, permitroot no, llave verificada |
| deploy/dbadmin + sudoers | app1, app2, db | visudo OK, mínimo privilegio |
| RAID1 md0 + cuotas | vm-nas | [UU], ext4, usrquota activa |
| Samba | vm-nas | share restringido, cuota 100M/120M probada |
| FTPS | vm-infra | TLSv1.3 forzado, chroot, allowlist, 1MB/s |
| OpenLDAP | vm-infra | 2 usuarios, login PAM desde vm-app1 |

Snapshot al cierre: `post-unidad2` en las 5 VMs.
