# Evidencia Semana 5 — DNS (bind9) + DHCP (isc-dhcp-server) en vm-infra

Fecha de prueba: 2026-07-17 (logs de las VMs en UTC: 2026-07-18 01:16)

## Arquitectura

- **vm-infra (10.0.50.10)**: bind9 autoritativo de `portafolio.local` +
  recursivo restringido a 10.0.50.0/24 (forwarders 8.8.8.8 / 1.1.1.1), e
  isc-dhcp-server sirviendo la subred con pool 10.0.50.100–200 y 5 reservas
  por MAC declaradas como política (las VMs del lab usan IP estática por
  netplan y no hacen DHCP Discover).
- **vm-cliente**: VM efímera de prueba (Ubuntu cloud image, 1G RAM) en
  portafolio-net **sin configuración de red** — todo lo recibe por DHCP.

## 1. DORA capturado en vm-infra (`journalctl -u isc-dhcp-server`)

```
jul 18 01:16:07 vm-infra dhcpd[2879]: DHCPDISCOVER from 52:54:00:43:df:a9 via enp1s0
jul 18 01:16:08 vm-infra dhcpd[2879]: DHCPOFFER on 10.0.50.100 to 52:54:00:43:df:a9 (vm-cliente) via enp1s0
jul 18 01:16:08 vm-infra dhcpd[2879]: DHCPREQUEST for 10.0.50.100 (10.0.50.10) from 52:54:00:43:df:a9 (vm-cliente) via enp1s0
jul 18 01:16:08 vm-infra dhcpd[2879]: DHCPACK on 10.0.50.100 to 52:54:00:43:df:a9 (vm-cliente) via enp1s0
```

Las cuatro fases del protocolo en vivo: Discover → Offer → Request → Ack.
La IP ofrecida (10.0.50.100) es la primera del pool dinámico — coherente con
un cliente sin reserva.

## 2. Concesión registrada (`/var/lib/dhcp/dhcpd.leases` en vm-infra)

```
lease 10.0.50.100 {
  starts 6 2026/07/18 01:16:08;
  ends 6 2026/07/18 02:16:08;
  cltt 6 2026/07/18 01:16:08;
  binding state active;
  next binding state free;
  rewind binding state free;
  hardware ethernet 52:54:00:43:df:a9;
```

Lease de 1 hora (default-lease-time 3600), estado `active`, MAC del cliente.

## 3. Vista desde vm-cliente

```
$ hostname
vm-cliente

$ ip -br a
enp1s0           UP             10.0.50.100/24 metric 100

$ ip r
default via 10.0.50.1 dev enp1s0 proto dhcp src 10.0.50.100 metric 100
10.0.50.0/24 dev enp1s0 proto kernel scope link src 10.0.50.100 metric 100

$ resolvectl status enp1s0
       DNS Servers: 10.0.50.10
        DNS Domain: portafolio.local
```

Los tres valores entregados por DHCP: IP del rango, gateway 10.0.50.1
(`option routers`), DNS 10.0.50.10 (`option domain-name-servers`) y sufijo
de búsqueda `portafolio.local` (`option domain-name`). `proto dhcp` en la
ruta confirma el origen.

## 4. Cadena completa DHCP → DNS

```
$ dig app1.portafolio.local +short     # resuelto por el DNS que entregó DHCP
10.0.50.21

$ dig google.com +short                # recursión + forwarders
142.251.0.102
142.251.0.138
```

El cliente obtuvo el DNS por DHCP, ese DNS es el bind9 propio, resuelve la
zona interna con autoridad y los dominios externos vía forwarders. Cadena
end-to-end funcionando.

## 5. Resolución interna verificada también desde las VMs estáticas

```
vm-db$ dig @10.0.50.10 nas.portafolio.local +short
10.0.50.40
```

## Estado al cierre de Semana 5

- bind9: zona `portafolio.local` serial 2026071801, 8 registros A,
  `named-checkconf` y `named-checkzone` OK, recursión limitada por ACL.
- isc-dhcp-server: `dhcpd -t` OK, escuchando en enp1s0, pool + 5 reservas.
- Pendiente siguiente (Semana 6): hardening SSH (ver
  `pendiente-hardening-ssh.md`) + usuarios/grupos + Samba en vm-nas.
