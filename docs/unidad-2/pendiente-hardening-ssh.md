# Pendiente: Hardening SSH (Unidad II — Semana 6)

## Estado actual (a propósito)

Los `user-data` de autoinstall traen:

```yaml
ssh:
  install-server: true
  allow-pw: true
```

`allow-pw: true` está **activo intencionalmente** durante la fase de instalación:
sirve de *fallback* para entrar por consola/contraseña si la llave pública falla
(llave mal copiada, permisos de `authorized_keys`, etc.). No es un descuido,
pero **no debe quedar así** en el laboratorio final.

## Cambio pendiente (Semana 6)

En las **5 VMs** (`vm-infra`, `vm-app1`, `vm-app2`, `vm-db`, `vm-nas`), editar
`/etc/ssh/sshd_config`:

```
PasswordAuthentication no
PermitRootLogin no
```

Luego validar y aplicar:

```bash
sudo sshd -t              # valida sintaxis antes de reiniciar
sudo systemctl restart ssh
```

> Ojo: en Ubuntu 22.04 revisar también `/etc/ssh/sshd_config.d/*.conf`
> (p. ej. `50-cloud-init.conf` puede re-habilitar `PasswordAuthentication`).
> La directiva que gana es la **primera** que sshd lee.

**Antes de cerrar la sesión**, probar desde el host que la llave sigue entrando:
`ssh sysadmin@10.0.50.10`. Si la llave falla y ya se deshabilitó la contraseña,
queda solo `virsh console` como acceso de rescate.

## Evidencia para la Unidad II

Este cambio es evidencia calificable. Capturar **antes y después**:

1. **Antes:** `sshd -T | grep -E 'passwordauthentication|permitrootlogin'` en cada VM.
2. **Antes:** intento de login por contraseña exitoso (demostrar que estaba abierto).
3. Aplicar el cambio.
4. **Después:** mismo `sshd -T | grep ...` mostrando `no` en ambas directivas.
5. **Después:** intento de login por contraseña rechazado
   (`Permission denied (publickey)`), y login con llave funcionando.
