/* red3d.js — Maqueta 3D de la topología, al estilo Packet Tracer.
 *
 * Sin librerías externas (funciona en la sede aunque no haya internet):
 * proyección 3D propia sobre canvas 2D, dispositivos dibujados como volúmenes
 * (router, switch, servidores, NAS, PC, nube) y cables con caída, etiquetas de
 * interfaz y testigos verdes de enlace activo.
 *
 * Uso:  RED3D.init({canvas: <canvas>, onSelect: fn})
 *       RED3D.setEstado({db:true, nas:true, tunel:false})
 */
(function (global) {
  "use strict";

  var C = {
    sede:  "#0f9d58", cloud: "#3b5bdb",
    cobre: "#b6c2d9", fibra: "#3b5bdb", tunel: "#f59e0b", off: "#6b7280",
    metal: "#5b6883", metal2: "#3f4a63", verde: "#22c55e", rojo: "#ef4444",
    usb: "#22d3ee",
  };

  // ---- Dispositivos -------------------------------------------------------
  // kind: router | switch | server | nas | pc | cloud
  var NODES = [
    { id:"gw",   g:"sede",  kind:"router", x: -35, z: 25, t:"Gateway KVM",  s:"10.0.50.1",
      det:"Puerta de enlace de la red del estudio (host de virtualización). Hace NAT hacia internet y origina el túnel SSH al nodo cloud." },
    { id:"sw",   g:"sede",  kind:"switch", x:-155, z: 20, t:"Switch LAN",   s:"virbr-port · 10.0.50.0/24",
      det:"Conmutador de la red interna: une gateway, servidores de aplicación, base de datos y NAS en el mismo dominio de difusión." },
    { id:"infra",g:"sede",  kind:"server", x:-265, z:-75, t:"vm-infra",    s:"HAProxy · .10",
      det:"Balanceador con TLS de la PKI propia. También DNS (bind9), DHCP, LDAP y FTPS. Reparte peticiones entre app1 y app2." },
    { id:"app1", g:"sede",  kind:"server", x:-170, z:-115, t:"vm-app1",      s:"FastAPI · .21",
      det:"Servidor de aplicación (portafolio-app:2.0). Lee y escribe en PostgreSQL y guarda archivos en el NAS." },
    { id:"app2", g:"sede",  kind:"server", x: -60, z:-100, t:"vm-app2",      s:"FastAPI · .22",
      det:"Servidor gemelo de app1. Si uno cae, HAProxy sigue atendiendo con el otro: alta disponibilidad." },
    { id:"db",   g:"sede",  kind:"server", x:-265, z: 105, t:"vm-db",        s:"PostgreSQL · .30",
      det:"Única fuente de verdad de la cartera. Solo acepta SQL desde app1/app2 y SSH desde vm-infra." },
    { id:"nas",  g:"sede",  kind:"nas",    x:-140, z: 150, t:"vm-nas",       s:"NFS + RAID1 · .40",
      det:"Almacenamiento en espejo (RAID1 md0). Exporta /srv/nas/nfs por NFSv4.2; app1 y app2 montan el mismo directorio." },

    { id:"mcu",  g:"sede",  kind:"mcu",    x: -35, z:175, t:"Arduino Nano",  s:"USB serie · botón de enlace",
      det:"Placa conectada al gateway por USB. Un contacto físico (D2–GND) corta y restablece el túnel con la nube, para demostrar el failover sin usar el teclado." },

    { id:"net",  g:"cloud", kind:"cloud",  x: 115, z: 25, t:"Internet",     s:"enlace público",
      det:"Red pública. La sede nunca expone servicios internos: la conexión siempre se inicia desde dentro hacia afuera." },
    { id:"ec2",  g:"cloud", kind:"server", x: 250, z:-65, t:"Nodo cloud",   s:"nginx + TLS · Elastic IP",
      det:"Puerta pública en AWS (HTTPS con Let's Encrypt). Reenvía por el túnel a la sede; si el túnel cae, conmuta al respaldo k3s." },
    { id:"k3s",  g:"cloud", kind:"server", x: 300, z: 70, t:"Respaldo k3s", s:"pod self-healing",
      det:"Réplica de solo lectura sobre Kubernetes (k3s). Se recrea sola si el pod muere y nunca escribe: sin datos en conflicto." },
    { id:"pc",   g:"cloud", kind:"pc",     x: 150, z:165, t:"Empleado remoto", s:"navegador · HTTPS",
      det:"Trabaja desde fuera con la misma plataforma y las mismas credenciales que el personal presencial." },
  ];

  // ---- Cableado -----------------------------------------------------------
  // tipo: cobre (LAN) | fibra (WAN) | tunel (lógico, arco)
  var LINKS = [
    { a:"gw",   b:"sw",   tipo:"cobre", ia:"eth0",  ib:"Gi0/1" },
    { a:"sw",   b:"infra",tipo:"cobre", ia:"Fa0/1", ib:"" },
    { a:"sw",   b:"app1", tipo:"cobre", ia:"Fa0/2", ib:"" },
    { a:"sw",   b:"app2", tipo:"cobre", ia:"Fa0/3", ib:"" },
    { a:"sw",   b:"db",   tipo:"cobre", ia:"Fa0/4", ib:"", vivo:function(e){ return e.db; } },
    { a:"sw",   b:"nas",  tipo:"cobre", ia:"Fa0/5", ib:"", vivo:function(e){ return e.nas; } },
    { a:"gw",   b:"mcu",  tipo:"usb",   ia:"USB",   ib:"", vivo:function(e){ return e.arduino; } },
    { a:"gw",   b:"net",  tipo:"fibra", ia:"wan0",  ib:"", vivo:function(e){ return e.internet; } },
    { a:"net",  b:"ec2",  tipo:"fibra", ia:"",      ib:"eth0" },
    { a:"pc",   b:"net",  tipo:"fibra", ia:"wlan0", ib:"" },
    { a:"ec2",  b:"k3s",  tipo:"cobre", ia:"cni0",  ib:"pod", vivo:function(e){ return !e.tunel; },
      lab:function(e){ return e.tunel ? "" : "respaldo en uso"; } },
    { a:"gw",   b:"ec2",  tipo:"tunel", ia:"", ib:"", arco:true,
      lab:function(e){ return e.tunel ? "túnel SSH -R 18000" : "túnel caído"; },
      vivo:function(e){ return e.tunel; } },
  ];

  var cv, ctx, W = 0, H = 0, dpr = 1;
  var rotY = -0.55, tilt = 0.55, zoom = 1, auto = true;
  // caidoLado: 'cloud' | 'sede' | null -> lado que se da por caído desde este nodo
  var estado = { db:true, nas:true, tunel:true, internet:true, arduino:false, caidoLado:null };
  var byId = {}, hits = [], sel = null, hover = null, t0 = performance.now();

  var spread = 1;
  NODES.forEach(function (n) { byId[n.id] = n; n._x = n.x; n._z = n.z; });

  function setSpread(s) {
    spread = s;
    NODES.forEach(function (n) { n.x = n._x * s; n.z = n._z * s; });
  }

  function P(p) {
    var c = Math.cos(rotY), s = Math.sin(rotY);
    var x = p.x * c - p.z * s, z = p.x * s + p.z * c;
    var k = zoom * Math.min(W, H * 1.7) / (700 * spread);
    return { x: W/2 + x*k, y: H/2 + (z*Math.sin(tilt) - (p.y||0)*Math.cos(tilt)) * k * 0.85, z: z, k: k };
  }

  function sh(hex, f) {
    var n = parseInt(hex.slice(1), 16);
    return "rgb(" + [16, 8, 0].map(function (o) {
      return Math.max(0, Math.min(255, Math.round(((n >> o) & 255) * f)));
    }).join(",") + ")";
  }

  function poly(pts, fill, stroke, lw) {
    ctx.beginPath();
    pts.forEach(function (p, i) { i ? ctx.lineTo(p.x, p.y) : ctx.moveTo(p.x, p.y); });
    ctx.closePath();
    if (fill) { ctx.fillStyle = fill; ctx.fill(); }
    if (stroke) { ctx.strokeStyle = stroke; ctx.lineWidth = lw || 1; ctx.stroke(); }
  }

  // caja 3D genérica centrada en (x,z), base y0, tamaño w×d×h
  function box(x, z, y0, w, d, h, col, brillo) {
    var hw = w/2, hd = d/2;
    var b = [{x:x-hw,y:y0,z:z-hd},{x:x+hw,y:y0,z:z-hd},{x:x+hw,y:y0,z:z+hd},{x:x-hw,y:y0,z:z+hd}].map(P);
    var t = [{x:x-hw,y:y0+h,z:z-hd},{x:x+hw,y:y0+h,z:z-hd},{x:x+hw,y:y0+h,z:z+hd},{x:x-hw,y:y0+h,z:z+hd}].map(P);
    for (var i = 0; i < 4; i++) {
      var j = (i+1) % 4;
      poly([b[i], b[j], t[j], t[i]], sh(col, (i % 2 ? 0.5 : 0.68) * brillo), "rgba(0,0,0,.35)");
    }
    poly(t, sh(col, 0.92 * brillo), "rgba(255,255,255,.28)");
    return { b:b, t:t };
  }

  function elipse(x, z, y, rx, rz, fill, stroke) {
    ctx.beginPath();
    for (var a = 0; a <= 32; a++) {
      var ang = a / 32 * 6.2832;
      var p = P({ x:x + Math.cos(ang)*rx, y:y, z:z + Math.sin(ang)*rz });
      a ? ctx.lineTo(p.x, p.y) : ctx.moveTo(p.x, p.y);
    }
    ctx.closePath();
    if (fill) { ctx.fillStyle = fill; ctx.fill(); }
    if (stroke) { ctx.strokeStyle = stroke; ctx.lineWidth = 1; ctx.stroke(); }
  }

  function led(x, z, y, on, ms, fase) {
    var p = P({ x:x, y:y, z:z });
    var parp = on ? (0.55 + 0.45 * Math.sin((ms + fase * 700) / 260)) : 0.25;
    ctx.globalAlpha = parp;
    ctx.fillStyle = on ? C.verde : C.rojo;
    ctx.beginPath(); ctx.arc(p.x, p.y, 1.9 * zoom, 0, 6.2832); ctx.fill();
    ctx.globalAlpha = 1;
  }

  function dibujaNodo(n, ms) {
    var brillo = sel === n.id ? 1.5 : hover === n.id ? 1.25 : 1;
    var col = n.g === "sede" ? C.metal : C.metal2;
    var alto = 0;

    // sombra proyectada en el suelo
    ctx.save(); ctx.globalAlpha = 0.22;
    elipse(n.x, n.z, 0, 40, 30, "#000", null);
    ctx.restore();

    if (n.kind === "router") {
      // cilindro achatado, como el router de Packet Tracer
      var y0 = 0, h = 20;
      var pasos = 24;
      for (var i = 0; i < pasos; i++) {
        var a0 = i/pasos*6.2832, a1 = (i+1)/pasos*6.2832;
        var q = [
          {x:n.x+Math.cos(a0)*38, y:y0,   z:n.z+Math.sin(a0)*30},
          {x:n.x+Math.cos(a1)*38, y:y0,   z:n.z+Math.sin(a1)*30},
          {x:n.x+Math.cos(a1)*38, y:y0+h, z:n.z+Math.sin(a1)*30},
          {x:n.x+Math.cos(a0)*38, y:y0+h, z:n.z+Math.sin(a0)*30},
        ].map(P);
        poly(q, sh(C.metal, (0.45 + 0.25*Math.abs(Math.cos(a0 + rotY))) * brillo), null);
      }
      elipse(n.x, n.z, h, 38, 30, sh(C.metal, 0.95*brillo), "rgba(255,255,255,.3)");
      // flechas de enrutamiento sobre la tapa
      var c0 = P({x:n.x, y:h, z:n.z});
      ctx.strokeStyle = "rgba(255,255,255,.75)"; ctx.lineWidth = 1.6;
      ctx.beginPath();
      ctx.moveTo(c0.x-9*zoom, c0.y+3*zoom); ctx.lineTo(c0.x+9*zoom, c0.y-3*zoom);
      ctx.moveTo(c0.x-9*zoom, c0.y-3*zoom); ctx.lineTo(c0.x+9*zoom, c0.y+3*zoom);
      ctx.stroke();
      alto = h;

    } else if (n.kind === "switch") {
      var hs = 13;
      box(n.x, n.z, 0, 96, 46, hs, col, brillo);
      // hilera de puertos con LED por puerto
      for (var p2 = 0; p2 < 6; p2++) {
        var px = n.x - 38 + p2 * 15;
        box(px, n.z - 15, hs, 9, 7, 2.5, "#1f2937", brillo);
        led(px, n.z - 15, hs + 4, true, ms, p2);
      }
      alto = hs;

    } else if (n.kind === "nas") {
      var hn = 40;
      box(n.x, n.z, 0, 52, 44, hn, col, brillo);
      // dos bandejas de disco (RAID1) al frente
      for (var b2 = 0; b2 < 2; b2++) {
        box(n.x, n.z + 23, 8 + b2 * 15, 40, 3, 11, "#111827", brillo);
        led(n.x + 14, n.z + 24, 13 + b2 * 15, true, ms, b2 + 3);
      }
      alto = hn;

    } else if (n.kind === "pc") {
      box(n.x, n.z, 0, 34, 26, 8, col, brillo);                 // base
      box(n.x, n.z - 4, 8, 44, 4, 30, "#111827", brillo);        // pantalla
      var s0 = P({ x:n.x, y:26, z:n.z - 6 });
      ctx.globalAlpha = 0.85; ctx.fillStyle = C.cloud;
      ctx.fillRect(s0.x - 16*zoom, s0.y - 9*zoom, 32*zoom, 15*zoom);
      ctx.globalAlpha = 1;
      alto = 38;

    } else if (n.kind === "cloud") {
      // nube en espacio de pantalla (siempre legible al rotar)
      var c1 = P({ x:n.x, y:52, z:n.z });
      var r = 22 * zoom;
      ctx.save();
      ctx.fillStyle = "rgba(59,91,219,.22)";
      ctx.strokeStyle = C.fibra; ctx.lineWidth = 1.6;
      [[-r*1.1, 4, r*0.78], [0, -r*0.42, r], [r*1.1, 4, r*0.8], [0, r*0.34, r*0.9]].forEach(function (o) {
        ctx.beginPath(); ctx.arc(c1.x + o[0], c1.y + o[1], o[2], 0, 6.2832); ctx.fill(); ctx.stroke();
      });
      ctx.restore();
      // mástil hasta el suelo
      var g0 = P({ x:n.x, y:0, z:n.z }), g1 = P({ x:n.x, y:30, z:n.z });
      ctx.strokeStyle = "rgba(148,163,184,.5)"; ctx.setLineDash([3,3]); ctx.lineWidth = 1;
      ctx.beginPath(); ctx.moveTo(g0.x, g0.y); ctx.lineTo(g1.x, g1.y); ctx.stroke();
      ctx.setLineDash([]);
      alto = 74;

    } else if (n.kind === "mcu") {
      var hp = 5;                                   // placa delgada
      box(n.x, n.z, 0, 46, 20, hp, "#1f6f4a", brillo);
      box(n.x - 14, n.z, hp, 12, 9, 4, "#111827", brillo);   // conector USB
      box(n.x + 4, n.z, hp, 10, 10, 3, "#0b1220", brillo);   // microcontrolador
      for (var pi = 0; pi < 7; pi++) {                       // tiras de pines
        var px2 = n.x - 18 + pi * 6;
        box(px2, n.z - 8, hp, 2.4, 2.4, 2, "#d4af37", brillo);
        box(px2, n.z + 8, hp, 2.4, 2.4, 2, "#d4af37", brillo);
      }
      led(n.x + 12, n.z, hp + 3, estado.arduino, ms, 1);     // testigo de la placa
      alto = hp + 4;

    } else { // server (torre rack)
      var hv = 48;
      box(n.x, n.z, 0, 40, 40, hv, col, brillo);
      for (var u = 0; u < 4; u++) {                       // bahías frontales
        box(n.x, n.z + 20, 6 + u * 10, 30, 2.5, 6, "#111827", brillo);
        led(n.x + 11, n.z + 21, 10 + u * 10, true, ms, u);
      }
      alto = hv;
    }

    // etiqueta (espacio de pantalla: nunca se voltea)
    var c = P({ x:n.x, y:alto + 20, z:n.z });
    ctx.textAlign = "center";
    ctx.font = "700 11px system-ui";
    ctx.fillStyle = getComputedStyle(cv).color;
    ctx.fillText(n.t, c.x, c.y - 6);
    ctx.font = "10px ui-monospace,monospace";
    ctx.globalAlpha = 0.62;
    ctx.fillText(n.s, c.x, c.y + 6);
    ctx.globalAlpha = 1;

    hits.push({ id:n.id, x:c.x, y:c.y + 16, r:44 * zoom });
  }

  // ---- Cables -------------------------------------------------------------
  function altura(n) {
    return n.kind === "cloud" ? 40 : n.kind === "switch" ? 10 :
           n.kind === "router" ? 12 : n.kind === "pc" ? 6 : 22;
  }

  // Un cable pertenece a un lado si sus dos extremos están ahí; si no, lo cruza.
  function ladoDe(l) {
    var ga = byId[l.a].g, gb = byId[l.b].g;
    return ga === gb ? ga : "mixto";
  }

  // Sin salida a internet, todo el lado contrario queda inalcanzable: sus enlaces
  // se pintan caídos junto con el WAN que los une.
  function cableVivo(l) {
    var lado = ladoDe(l), d = estado.caidoLado;
    if (l.tipo !== "tunel") {
      if (d === "cloud" && lado === "cloud") return false;
      if (d === "sede" && (lado === "sede" || lado === "mixto")) return false;
    }
    return l.vivo ? !!l.vivo(estado) : true;
  }

  function cable(l, ms) {
    var a = byId[l.a], b = byId[l.b];
    var vivo = cableVivo(l);
    var p0 = { x:a.x, y:altura(a), z:a.z }, p1 = { x:b.x, y:altura(b), z:b.z };
    var col = vivo ? (l.tipo === "tunel" ? C.tunel : l.tipo === "fibra" ? C.fibra
                    : l.tipo === "usb" ? C.usb : C.cobre)
                   : C.rojo;
    var sag = l.arco ? -150 : 16;   // el túnel sube (lógico); los cables cuelgan

    function pt(t) {
      return { x:p0.x + (p1.x - p0.x) * t,
               y:p0.y + (p1.y - p0.y) * t - Math.sin(Math.PI * t) * sag,
               z:p0.z + (p1.z - p0.z) * t };
    }

    ctx.save();
    ctx.lineCap = "round";
    if (!vivo || l.tipo !== "cobre") ctx.setLineDash(l.tipo === "tunel" ? [7,5] : l.tipo === "fibra" ? [9,4] : [4,4]);
    // trazo grueso oscuro + trazo de color = aspecto de cable con volumen
    [[l.tipo === "tunel" ? 4.6 : 4.0, "rgba(0,0,0,.35)"], [l.tipo === "tunel" ? 2.6 : 2.2, col]]
      .forEach(function (capa) {
        ctx.lineWidth = capa[0] * Math.min(1.4, zoom);
        ctx.strokeStyle = capa[1];
        ctx.globalAlpha = vivo ? (capa[1] === col ? 0.95 : 0.5) : 0.55;
        ctx.beginPath();
        for (var i = 0; i <= 30; i++) {
          var q = P(pt(i / 30));
          i ? ctx.lineTo(q.x, q.y) : ctx.moveTo(q.x, q.y);
        }
        ctx.stroke();
      });
    ctx.restore();

    // Testigos de enlace (verde = arriba, rojo = caído). Se separan del equipo para
    // que no queden ocultos tras la caja, y llevan contorno para destacar sobre el cable.
    var rt = 7.5 * Math.min(1.5, zoom);
    [0.26, 0.74].forEach(function (t) {
      var q = P(pt(t));
      ctx.beginPath();
      ctx.moveTo(q.x, q.y - rt);
      ctx.lineTo(q.x - rt * 0.86, q.y + rt * 0.62);
      ctx.lineTo(q.x + rt * 0.86, q.y + rt * 0.62);
      ctx.closePath();
      ctx.fillStyle = vivo ? C.verde : C.rojo;
      ctx.fill();
      ctx.strokeStyle = "rgba(0,0,0,.55)";
      ctx.lineWidth = 1.2;
      ctx.stroke();
    });

    // etiquetas de interfaz junto a cada extremo
    ctx.font = "9px ui-monospace,monospace";
    ctx.globalAlpha = 0.7; ctx.fillStyle = col; ctx.textAlign = "center";
    if (l.ia) { var qa = P(pt(0.11)); ctx.fillText(l.ia, qa.x, qa.y - 8); }
    if (l.ib) { var qb = P(pt(0.89)); ctx.fillText(l.ib, qb.x, qb.y - 8); }
    var etiqueta = (typeof l.lab === "function") ? l.lab(estado) : l.lab;
    if (etiqueta) { var qm = P(pt(0.5)); ctx.font = "700 10px ui-monospace,monospace"; ctx.fillText(etiqueta, qm.x, qm.y - 10); }
    ctx.globalAlpha = 1;

    // tráfico: puntos que recorren el cable cuando el enlace está activo
    if (vivo) {
      var vel = l.tipo === "tunel" ? 3600 : 2400;
      for (var k = 0; k < 2; k++) {
        var t2 = (((ms + k * vel / 2) % vel) / vel);
        var q2 = P(pt(t2));
        ctx.beginPath(); ctx.arc(q2.x, q2.y, 3 * Math.min(1.3, zoom), 0, 6.2832);
        ctx.fillStyle = "#fff"; ctx.globalAlpha = 0.9; ctx.fill();
        ctx.beginPath(); ctx.arc(q2.x, q2.y, 6 * Math.min(1.3, zoom), 0, 6.2832);
        ctx.fillStyle = col; ctx.globalAlpha = 0.3; ctx.fill();
        ctx.globalAlpha = 1;
      }
    }
  }

  function suelo(g) {
    var ns = NODES.filter(function (n) { return n.g === g; });
    var x0 = Math.min.apply(null, ns.map(function (n) { return n.x; })) - 75;
    var x1 = Math.max.apply(null, ns.map(function (n) { return n.x; })) + 75;
    var z0 = Math.min.apply(null, ns.map(function (n) { return n.z; })) - 70;
    var z1 = Math.max.apply(null, ns.map(function (n) { return n.z; })) + 70;
    var col = g === "sede" ? C.sede : C.cloud;
    var q = [{x:x0,y:0,z:z0},{x:x1,y:0,z:z0},{x:x1,y:0,z:z1},{x:x0,y:0,z:z1}].map(P);
    ctx.save();
    ctx.globalAlpha = 0.10; poly(q, col, null);
    ctx.globalAlpha = 0.5; ctx.setLineDash([6,4]); poly(q, null, col, 1.2);
    ctx.restore();
    // rejilla, como el fondo cuadriculado de un diagrama de red
    ctx.save(); ctx.globalAlpha = 0.12; ctx.strokeStyle = col; ctx.lineWidth = 1;
    for (var gx = x0; gx <= x1; gx += 40) {
      var s0 = P({x:gx,y:0,z:z0}), s1 = P({x:gx,y:0,z:z1});
      ctx.beginPath(); ctx.moveTo(s0.x,s0.y); ctx.lineTo(s1.x,s1.y); ctx.stroke();
    }
    for (var gz = z0; gz <= z1; gz += 40) {
      var r0 = P({x:x0,y:0,z:gz}), r1 = P({x:x1,y:0,z:gz});
      ctx.beginPath(); ctx.moveTo(r0.x,r0.y); ctx.lineTo(r1.x,r1.y); ctx.stroke();
    }
    ctx.restore();
    var c = P({ x:(x0+x1)/2, y:0, z:z1 });
    ctx.fillStyle = col; ctx.globalAlpha = 0.85;
    ctx.font = "700 10px ui-monospace,monospace"; ctx.textAlign = "center";
    ctx.fillText(g === "sede" ? "SEDE ON-PREMISE · 10.0.50.0/24" : "NUBE PÚBLICA · AWS", c.x, c.y + 16);
    ctx.globalAlpha = 1;
  }

  function frame(ms) {
    requestAnimationFrame(frame);
    if (auto) rotY += 0.0014;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, W, H);
    hits = [];
    var t = ms - t0;
    suelo("sede"); suelo("cloud");
    LINKS.forEach(function (l) { cable(l, t); });
    NODES.slice()
      .sort(function (a, b) { return P({x:a.x,y:0,z:a.z}).z - P({x:b.x,y:0,z:b.z}).z; })
      .forEach(function (n) { dibujaNodo(n, t); });
  }

  function resize() {
    dpr = Math.min(2, global.devicePixelRatio || 1);
    W = cv.clientWidth; H = cv.clientHeight;
    cv.width = W * dpr; cv.height = H * dpr;
  }

  function pick(ev) {
    var r = cv.getBoundingClientRect(), x = ev.clientX - r.left, y = ev.clientY - r.top, best = null;
    hits.forEach(function (h) {
      var d = Math.hypot(h.x - x, h.y - y);
      if (d < h.r && (!best || d < best.d)) best = { id:h.id, d:d };
    });
    return best && best.id;
  }

  var API = {
    init: function (o) {
      cv = o.canvas; ctx = cv.getContext("2d");
      API.onSelect = o.onSelect || function () {};
      resize();
      global.addEventListener("resize", resize);

      var drag = false, lx = 0, ly = 0, mov = 0;
      cv.addEventListener("pointerdown", function (e) {
        drag = true; mov = 0; lx = e.clientX; ly = e.clientY;
        cv.setPointerCapture(e.pointerId); auto = false;
      });
      cv.addEventListener("pointermove", function (e) {
        if (drag) {
          mov += Math.abs(e.clientX - lx) + Math.abs(e.clientY - ly);
          rotY -= (e.clientX - lx) * 0.008;
          tilt = Math.max(0.15, Math.min(1.1, tilt + (e.clientY - ly) * 0.004));
          lx = e.clientX; ly = e.clientY;
        } else {
          hover = pick(e); cv.style.cursor = hover ? "pointer" : "grab";
        }
      });
      cv.addEventListener("pointerup", function (e) {
        drag = false;
        if (mov < 6) { sel = pick(e); API.onSelect(sel ? byId[sel] : null); }
      });
      cv.addEventListener("wheel", function (e) {
        e.preventDefault();
        zoom = Math.max(0.5, Math.min(2.4, zoom * (e.deltaY > 0 ? 0.92 : 1.08)));
      }, { passive:false });

      cv.style.cursor = "grab";
      requestAnimationFrame(frame);
      return API;
    },
    setEstado: function (e) { for (var k in e) estado[k] = e[k]; },
    spread: setSpread,
    nodos: function () { return NODES; },
    select: function (id) { sel = id; API.onSelect(byId[id] || null); },
    resize: function () { if (cv) resize(); },
    auto: function (v) { auto = (v == null ? !auto : v); return auto; },
    reset: function () { rotY = -0.55; tilt = 0.55; zoom = 1; sel = null; API.onSelect(null); },
  };

  global.RED3D = API;
})(window);
