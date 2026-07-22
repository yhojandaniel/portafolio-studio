-- seed-clientes.sql — Datos de demostración de la cartera de clientes (Portafolio Studio).
--
-- Amplía la tabla `clientes` con los campos comerciales que muestra el portal
-- (empresa, contacto, correo, teléfono, ciudad, proyecto, estado, presupuesto)
-- y carga 20 clientes de ejemplo. Es idempotente: las columnas se añaden solo si
-- faltan y las filas se insertan solo si el correo no existe todavía, así que se
-- puede correr varias veces sin duplicar ni tocar los registros creados en la demo.
--
-- Ejecutar en vm-db:
--   psql -U port_app -d portafolio -f seed-clientes.sql
-- o desde el host con el script:  ./scripts/seed-demo-data.sh

BEGIN;

ALTER TABLE clientes ADD COLUMN IF NOT EXISTS empresa      TEXT;
ALTER TABLE clientes ADD COLUMN IF NOT EXISTS contacto     TEXT;
ALTER TABLE clientes ADD COLUMN IF NOT EXISTS email        TEXT;
ALTER TABLE clientes ADD COLUMN IF NOT EXISTS telefono     TEXT;
ALTER TABLE clientes ADD COLUMN IF NOT EXISTS ciudad       TEXT;
ALTER TABLE clientes ADD COLUMN IF NOT EXISTS proyecto     TEXT;
ALTER TABLE clientes ADD COLUMN IF NOT EXISTS estado       TEXT DEFAULT 'prospecto';
ALTER TABLE clientes ADD COLUMN IF NOT EXISTS presupuesto  NUMERIC(12,2);
ALTER TABLE clientes ADD COLUMN IF NOT EXISTS creado       TIMESTAMPTZ DEFAULT now();

-- Un cliente sin correo (los creados a mano en la demo) sigue siendo válido;
-- el índice único solo evita duplicar los del seed.
CREATE UNIQUE INDEX IF NOT EXISTS clientes_email_uniq ON clientes (email) WHERE email IS NOT NULL;

-- 20 clientes de demostración. El id se calcula sobre el máximo actual para
-- convivir con las altas hechas desde el portal (que usan MAX(id)+1).
INSERT INTO clientes (id, nombre, empresa, contacto, email, telefono, ciudad, proyecto, estado, presupuesto, creado)
SELECT (SELECT COALESCE(MAX(id), 0) FROM clientes) + s.n,
       s.nombre, s.empresa, s.contacto, s.email, s.telefono, s.ciudad,
       s.proyecto, s.estado, s.presupuesto, now() - (s.dias || ' days')::interval
FROM (VALUES
  ( 1,'Andina Café','Andina Café S.A.C.','Rosa Quispe','rosa.quispe@example.com','+51 962 118 402','Huánuco','Identidad de marca y empaques','activo',   8400.00, 118),
  ( 2,'Nova Textil','Nova Textil E.I.R.L.','Marco Villar','marco.villar@example.com','+51 987 445 210','Lima','Catálogo digital temporada 2026','activo',  12750.00, 104),
  ( 3,'Clínica San Rafael','Clínica San Rafael','Elena Ríos','elena.rios@example.com','+51 945 003 771','Huánuco','Sitio web y portal de citas','activo',  15200.00,  96),
  ( 4,'Tambo Andino Tours','Tambo Andino Tours','Julio Meza','julio.meza@example.com','+51 933 720 118','Cusco','Fotografía y video de destinos','entregado', 6900.00,  90),
  ( 5,'Ferretería El Roble','Ferretería El Roble S.R.L.','Nancy Palacios','nancy@example.com','+51 956 882 340','Tingo María','Tienda en línea y catálogo','activo',   9800.00,  83),
  ( 6,'BioSalud Laboratorios','BioSalud Laboratorios','Diego Cárdenas','d.cardenas@example.com','+51 921 660 519','Lima','Rediseño de marca corporativa','activo', 18400.00,  77),
  ( 7,'Colegio Los Cedros','I.E.P. Los Cedros','Patricia Núñez','patricia.nunez@example.com','+51 918 234 907','Huánuco','Intranet y boletín escolar','pausado', 5300.00,  71),
  ( 8,'Transportes Huallaga','Transportes Huallaga S.A.','Óscar Beltrán','obeltran@example.com','+51 977 145 688','Tingo María','Señalética y flota vehicular','entregado', 7600.00, 66),
  ( 9,'Panadería La Espiga','Panadería La Espiga','Carmen Lozano','carmen@example.com','+51 963 508 227','Huánuco','Menú digital y redes sociales','activo',   3200.00,  60),
  (10,'Estudio Jurídico Vega','Vega & Asociados','Ricardo Vega','rvega@example.com','+51 998 771 043','Lima','Sitio institucional y papelería','activo', 11100.00,  54),
  (11,'AgroSelva Export','AgroSelva Export S.A.C.','Lucía Fernández','lucia.f@example.com','+51 942 316 875','Pucallpa','Empaque de exportación y fichas','activo', 16800.00,  49),
  (12,'Gimnasio Titan','Titan Fitness Center','Bruno Salazar','bruno@example.com','+51 936 907 512','Huánuco','Campaña de captación y app web','prospecto', 4700.00,  43),
  (13,'Hotel Mirador Real','Hotel Mirador Real','Silvia Aguirre','reservas@example.com','+51 954 200 663','Huánuco','Reservas en línea y tour virtual','activo', 13400.00, 38),
  (14,'Constructora Pacífico','Constructora Pacífico S.A.','Hugo Zevallos','hzevallos@example.com','+51 911 458 226','Lima','Portafolio de obras y memoria anual','activo', 21500.00, 33),
  (15,'Óptica Visión Clara','Óptica Visión Clara','Milagros Ponce','milagros@example.com','+51 926 774 130','Huánuco','Fotografía de producto y e-commerce','entregado', 5900.00, 29),
  (16,'Radio Sierra FM','Radio Sierra 101.7 FM','Iván Espinoza','ivan@example.com','+51 909 663 448','Huánuco','Identidad sonora y streaming web','pausado', 6100.00,  24),
  (17,'Distribuidora Amazonía','Distribuidora Amazonía S.R.L.','Teresa Rojas','teresa.rojas@example.com','+51 973 129 604','Pucallpa','Catálogo B2B y fuerza de ventas','activo', 14900.00, 19),
  (18,'Veterinaria Patitas','Veterinaria Patitas','Alonso Ibáñez','alonso@example.com','+51 949 385 072','Huánuco','Marca, web y agenda de citas','prospecto', 4300.00,  14),
  (19,'Cooperativa Cacao Alto','Coop. Cacao Alto Huallaga','Fabiola Chávez','fabiola@example.com','+51 981 552 719','Tingo María','Etiquetas y storytelling de origen','activo', 10250.00, 9),
  (20,'MotoRepuestos Center','MotoRepuestos Center S.A.C.','Kevin Aliaga','kevin@example.com','+51 967 041 385','Huánuco','Tienda en línea y catálogo técnico','activo',  8900.00, 4)
) AS s(n, nombre, empresa, contacto, email, telefono, ciudad, proyecto, estado, presupuesto, dias)
WHERE NOT EXISTS (SELECT 1 FROM clientes c WHERE c.email = s.email);

-- Completa los registros mínimos que quedaron de las primeras pruebas (solo nombre)
-- para que la cartera se vea uniforme en la demo. Se respeta el nombre original y
-- solo se tocan filas todavía sin empresa.
UPDATE clientes SET empresa='Boutique Ana Modas', contacto='Ana Ramírez',
       email='ana.ramirez@example.com', telefono='+51 962 447 018', ciudad='Huánuco',
       proyecto='Sesión de fotos para catálogo', estado='activo', presupuesto=2800.00
 WHERE nombre='Ana' AND empresa IS NULL;

UPDATE clientes SET empresa='Cevichería Don Beto', contacto='Beto Salinas',
       email='contacto@example.com', telefono='+51 954 771 236', ciudad='Huánuco',
       proyecto='Carta digital y fotografía de platos', estado='entregado', presupuesto=2100.00
 WHERE nombre='Beto' AND empresa IS NULL;

UPDATE clientes SET empresa='Floristería Carla', contacto='Carla Medina',
       email='carla@example.com', telefono='+51 913 205 664', ciudad='Tingo María',
       proyecto='Identidad visual y tienda en línea', estado='activo', presupuesto=3600.00
 WHERE nombre='Carla' AND empresa IS NULL;

UPDATE clientes SET empresa='Consultora Remota S.A.C.', contacto='Equipo remoto del estudio',
       email='remoto@example.com', telefono='+51 900 118 552', ciudad='Trabajo remoto',
       proyecto='Alta registrada desde el nodo cloud (puente)', estado='prospecto', presupuesto=5000.00
 WHERE nombre LIKE 'Cliente Remoto%' AND empresa IS NULL;

COMMIT;

SELECT COUNT(*) AS clientes_totales,
       COUNT(*) FILTER (WHERE empresa IS NULL) AS sin_detalle
  FROM clientes;
