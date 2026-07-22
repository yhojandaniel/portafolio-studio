import os, re, json, socket, hashlib, hmac, base64, time, datetime, threading
import psycopg2
from fastapi import FastAPI, Request, HTTPException, Depends, UploadFile, File
from fastapi.responses import JSONResponse, FileResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles
from prometheus_fastapi_instrumentator import Instrumentator
from pydantic import BaseModel

# Portafolio Studio — nodo ON-PREMISE (app1/app2, tras HAProxy).
#   - Lee y ESCRIBE directo en PostgreSQL (vm-db). Funciona sin internet.
#   - Guarda los archivos de los proyectos en el NAS (NFS de vm-nas sobre RAID1),
#     montado en los dos nodos: lo que sube app1 lo sirve app2 y viceversa.
#   - Los empleados presenciales crean/consultan registros en local (trabajo asíncrono);
#     bridge-sync.sh propaga esos datos al nodo cloud cuando hay enlace.
#   - Seguridad: mismo login que el cloud (PBKDF2 + sesión HMAC, cookie HttpOnly).
DATABASE_URL = os.environ.get("DATABASE_URL", "postgresql://port_app:CAMBIAR_ESTA_CLAVE@10.0.50.30:5432/portafolio")
NODE = socket.gethostname()
STATIC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "static")

# NAS: directorio compartido por NFS (vm-nas:/srv/nas/nfs/portafolio) montado en el
# contenedor. Si no está montado, la app sigue funcionando y el portal lo reporta.
FILES_DIR = os.environ.get("FILES_DIR", "/data/files")
MAX_UPLOAD_MB = int(os.environ.get("MAX_UPLOAD_MB", "50"))
META_FILE = ".portafolio-meta.json"   # quién subió cada archivo (oculto en el listado)
HW_FILE = ".hardware.json"            # estado del hardware del host (lo publica hw-agent.sh)
HW_FRESCO_S = int(os.environ.get("HW_FRESCO_SEGUNDOS", "30"))

SECRET = (os.environ.get("SESSION_SECRET") or "dev-insecure-change-me").encode()
COOKIE = "pf_session"
SESSION_TTL = 8 * 3600

# Usuarios demo (PBKDF2). En producción -> directorio LDAP de la sede (USERS_FILE).
FALLBACK_USERS = {
    "empleado": "200000$8b487b43ba2e41b4a381e2810dad1a8c$c786bdae97ee300e46864ab76209c5038bd1bb58dc8aa493fc925a78fcf08f9c",
    "admin": "200000$d505004fb5e9c17b123d3d1d78cd911c$d051586e533819cf86ce768b39fa5dcfbc8107117fc5a91615c847ada5467f6a",
}


def load_users():
    path = os.environ.get("USERS_FILE", "")
    if path:
        try:
            with open(path) as f:
                return json.load(f)
        except Exception:
            pass
    return FALLBACK_USERS


def verify_pw(stored, pw):
    try:
        iters, salt_hex, hash_hex = stored.split("$")
        dk = hashlib.pbkdf2_hmac("sha256", pw.encode(), bytes.fromhex(salt_hex), int(iters))
        return hmac.compare_digest(dk.hex(), hash_hex)
    except Exception:
        return False


def make_token(user):
    msg = f"{user}|{int(time.time()) + SESSION_TTL}".encode()
    sig = hmac.new(SECRET, msg, hashlib.sha256).digest()
    return base64.urlsafe_b64encode(msg + b"|" + sig).decode()


def read_token(tok):
    try:
        raw = base64.urlsafe_b64decode(tok.encode())
        user_b, exp_b, sig = raw.rsplit(b"|", 2)
        if not hmac.compare_digest(hmac.new(SECRET, user_b + b"|" + exp_b, hashlib.sha256).digest(), sig):
            return None
        if int(exp_b) < time.time():
            return None
        return user_b.decode()
    except Exception:
        return None


def current_user(request: Request):
    tok = request.cookies.get(COOKIE)
    user = read_token(tok) if tok else None
    if not user:
        raise HTTPException(status_code=401, detail="no autenticado")
    return user


def db():
    return psycopg2.connect(DATABASE_URL, connect_timeout=3)


# ---- Estado REAL del enlace con el exterior -------------------------------
# La sede pregunta a la puerta pública quién está atendiendo:
#   site == "sede"  -> el túnel está arriba y el remoto trabaja contra esta sede
#   site == "cloud" -> la puerta conmutó al respaldo de solo lectura (túnel caído)
#   sin respuesta   -> no hay salida a internet
# Se mide en un hilo aparte para no penalizar ninguna petición del portal.
PUERTA_URL = os.environ.get("PUERTA_URL", "https://jhojandje.duckdns.org/health")
SONDA_INTERVALO = int(os.environ.get("SONDA_INTERVALO", "10"))
SITE = "sede"

_enlace = {"via": None, "ts": 0.0, "error": None}


def _sondear_puerta():
    import urllib.request
    fallos = 0
    while True:
        try:
            # El tiempo de espera debe superar al de la puerta al conmutar al
            # respaldo (~6 s); si no, un corte del túnel se confundiría con una
            # pérdida de internet y se daría por caída toda la nube.
            with urllib.request.urlopen(PUERTA_URL, timeout=10) as r:
                datos = json.loads(r.read().decode())
            _enlace["via"] = datos.get("site") or "desconocido"
            _enlace["error"] = None
            fallos = 0
        except Exception as e:                      # sin internet, DNS, TLS, timeout…
            fallos += 1
            _enlace["error"] = type(e).__name__
            # Un solo fallo puede ser la ventana de conmutación: solo tras dos
            # intentos seguidos se declara que no hay salida a internet.
            if fallos >= 2:
                _enlace["via"] = None
        _enlace["ts"] = time.time()
        time.sleep(SONDA_INTERVALO)


def enlace_estado():
    via = _enlace["via"]
    edad = round(time.time() - _enlace["ts"]) if _enlace["ts"] else None
    return {
        "tunel": via == "sede",          # el remoto llega hasta aquí
        "via": via or "sin-salida",      # sede | cloud | sin-salida
        "puerta": PUERTA_URL,
        "medido_hace_s": edad,
        "error": _enlace["error"],
    }


app = FastAPI(title="Portafolio Studio — Sede")
threading.Thread(target=_sondear_puerta, daemon=True).start()


class Creds(BaseModel):
    username: str
    password: str


class NuevoCliente(BaseModel):
    nombre: str
    empresa: str | None = None
    contacto: str | None = None
    email: str | None = None
    telefono: str | None = None
    ciudad: str | None = None
    proyecto: str | None = None
    estado: str | None = None
    presupuesto: float | None = None


# Campos comerciales que agrega seed-clientes.sql. Si la BD todavía tiene el
# esquema mínimo (id, nombre), la app los omite en lugar de fallar.
DETALLE_COLS = ["empresa", "contacto", "email", "telefono", "ciudad",
                "proyecto", "estado", "presupuesto", "creado"]
_cols_cache = None


def cols_disponibles(cur):
    global _cols_cache
    if _cols_cache is None:
        cur.execute("SELECT column_name FROM information_schema.columns WHERE table_name = 'clientes'")
        presentes = {r[0] for r in cur.fetchall()}
        _cols_cache = ["id", "nombre"] + [c for c in DETALLE_COLS if c in presentes]
    return _cols_cache


def jsonable(v):
    if isinstance(v, (datetime.datetime, datetime.date)):
        return v.isoformat()
    if hasattr(v, "quantize"):        # Decimal (presupuesto)
        return float(v)
    return v


# ---- Autenticación --------------------------------------------------------
@app.post("/api/login")
def login(c: Creds):
    stored = load_users().get(c.username)
    if not stored or not verify_pw(stored, c.password):
        raise HTTPException(status_code=401, detail="credenciales inválidas")
    r = JSONResponse({"ok": True, "user": c.username})
    r.set_cookie(COOKIE, make_token(c.username), max_age=SESSION_TTL,
                 httponly=True, secure=True, samesite="lax", path="/")
    return r


@app.post("/api/logout")
def logout():
    r = JSONResponse({"ok": True})
    r.delete_cookie(COOKIE, path="/")
    return r


@app.get("/api/me")
def me(user: str = Depends(current_user)):
    return {"user": user}


# ---- Salud (pública: HAProxy httpchk) -------------------------------------
@app.get("/health")
def health():
    # "site" identifica de qué lado de la plataforma viene la respuesta: la sede lo
    # consulta a través de la puerta pública para saber si el túnel sigue en pie.
    return {"status": "ok", "site": SITE, "node": NODE}


# ---- Datos: PostgreSQL directo (protegido) --------------------------------
@app.get("/api/status")
def status(user: str = Depends(current_user)):
    try:
        conn = db()
        cur = conn.cursor()
        cur.execute("SELECT COUNT(*) FROM clientes")
        n = cur.fetchone()[0]
        conn.close()
        return {"mode": "on-premise", "db": "up",
                "source": "PostgreSQL (vm-db) directo", "registros": n,
                "nas": nas_estado(), "enlace": enlace_estado(),
                "hardware": hardware_estado(), "node": NODE}
    except Exception as e:
        return JSONResponse(status_code=503, content={
            "mode": "on-premise", "db": "down", "source": "BD no disponible",
            "error": str(e), "nas": nas_estado(), "enlace": enlace_estado(),
                "hardware": hardware_estado(), "node": NODE})


# El Arduino está enchufado al host de virtualización, no a estos servidores: el
# agente del host publica su presencia en el NAS y aquí solo se lee. Si el informe
# deja de actualizarse, se considera ausente en lugar de darlo por bueno para siempre.
def hardware_estado():
    try:
        with open(os.path.join(FILES_DIR, HW_FILE)) as f:
            datos = json.load(f)
        edad = time.time() - float(datos.get("ts", 0))
        fresco = edad <= HW_FRESCO_S
        return {"arduino": bool(datos.get("arduino")) and fresco,
                "puerto": datos.get("puerto"),
                "informado_hace_s": round(edad),
                "agente": "activo" if fresco else "sin informar"}
    except (OSError, ValueError, TypeError):
        return {"arduino": False, "puerto": None,
                "informado_hace_s": None, "agente": "sin agente"}


@app.get("/api/clientes")
def clientes(user: str = Depends(current_user)):
    try:
        conn = db()
        cur = conn.cursor()
        cols = cols_disponibles(cur)
        cur.execute("SELECT {} FROM clientes ORDER BY id".format(", ".join(cols)))
        rows = [{c: jsonable(v) for c, v in zip(cols, r)} for r in cur.fetchall()]
        conn.close()
        return {"source": "on-premise (directo)", "node": NODE,
                "campos": cols, "clientes": rows}
    except Exception as e:
        return JSONResponse(status_code=503, content={"node": NODE, "error": str(e)})


@app.post("/api/clientes")
def crear_cliente(c: NuevoCliente, user: str = Depends(current_user)):
    nombre = c.nombre.strip()
    if not nombre:
        raise HTTPException(status_code=400, detail="nombre vacío")
    try:
        conn = db()
        cur = conn.cursor()
        disponibles = cols_disponibles(cur)
        # solo se escriben los campos que existen en el esquema y vienen con valor
        extra = {k: v for k, v in c.dict().items()
                 if k != "nombre" and k in disponibles and v not in (None, "")}
        # id robusto ante esquemas con o sin secuencia (demo)
        cur.execute("SELECT COALESCE(MAX(id), 0) + 1 FROM clientes")
        nid = cur.fetchone()[0]
        cols = ["id", "nombre"] + list(extra)
        vals = [nid, nombre] + list(extra.values())
        cur.execute("INSERT INTO clientes ({}) VALUES ({})".format(
            ", ".join(cols), ", ".join(["%s"] * len(cols))), vals)
        conn.commit()
        conn.close()
        return {"ok": True, "id": nid, "nombre": nombre, "por": user, "node": NODE}
    except Exception as e:
        return JSONResponse(status_code=503, content={"error": str(e), "node": NODE})


# ---- Archivos: NAS compartido por NFS (protegido) --------------------------
# Los dos nodos montan el MISMO export de vm-nas, así que un archivo subido por
# app1 se descarga igual desde app2 (y desde el portal remoto vía el túnel).
def nombre_seguro(nombre):
    """Deja solo un nombre de archivo plano: sin rutas, sin ocultos, sin sorpresas."""
    base = os.path.basename((nombre or "").strip().replace("\\", "/"))
    base = re.sub(r"[^A-Za-z0-9._ ()\-]", "_", base).strip(" .")
    if not base or base.startswith("."):
        raise HTTPException(status_code=400, detail="nombre de archivo inválido")
    return base[:120]


def leer_meta():
    try:
        with open(os.path.join(FILES_DIR, META_FILE)) as f:
            return json.load(f)
    except (OSError, json.JSONDecodeError):
        return {}


def escribir_meta(meta):
    try:
        tmp = os.path.join(FILES_DIR, META_FILE + ".tmp")
        with open(tmp, "w") as f:
            json.dump(meta, f)
        os.replace(tmp, os.path.join(FILES_DIR, META_FILE))
    except OSError:
        pass          # el listado funciona igual sin metadatos


def nas_estado():
    montado = os.path.isdir(FILES_DIR)
    return {"ruta": FILES_DIR,
            "montado": montado,
            "escribible": bool(montado and os.access(FILES_DIR, os.W_OK)),
            "origen": "NFS vm-nas:/srv/nas/nfs (RAID1)",
            "max_mb": MAX_UPLOAD_MB}


@app.get("/api/archivos")
def listar_archivos(user: str = Depends(current_user)):
    est = nas_estado()
    if not est["montado"]:
        return JSONResponse(status_code=503, content={
            "node": NODE, "nas": est, "archivos": [],
            "error": "NAS no montado en este nodo"})
    meta = leer_meta()
    archivos = []
    for nombre in sorted(os.listdir(FILES_DIR)):
        ruta = os.path.join(FILES_DIR, nombre)
        if nombre.startswith(".") or not os.path.isfile(ruta):
            continue
        st = os.stat(ruta)
        info = meta.get(nombre, {})
        archivos.append({
            "nombre": nombre,
            "bytes": st.st_size,
            "modificado": datetime.datetime.fromtimestamp(
                st.st_mtime, datetime.timezone.utc).isoformat(timespec="seconds"),
            "subido_por": info.get("por"),
            "subido_desde": info.get("nodo"),
        })
    return {"node": NODE, "nas": est, "archivos": archivos}


@app.post("/api/archivos")
async def subir_archivo(file: UploadFile = File(...), user: str = Depends(current_user)):
    est = nas_estado()
    if not est["escribible"]:
        return JSONResponse(status_code=503, content={
            "error": "NAS no disponible para escritura en este nodo", "nas": est, "node": NODE})
    nombre = nombre_seguro(file.filename)
    destino = os.path.join(FILES_DIR, nombre)
    if os.path.exists(destino):     # no piso lo que ya está en el NAS
        raiz, ext = os.path.splitext(nombre)
        nombre = f"{raiz}-{int(time.time())}{ext}"
        destino = os.path.join(FILES_DIR, nombre)

    limite = MAX_UPLOAD_MB * 1024 * 1024
    escritos = 0
    parcial = destino + ".subiendo"
    try:
        with open(parcial, "wb") as out:
            while True:
                chunk = await file.read(1024 * 1024)
                if not chunk:
                    break
                escritos += len(chunk)
                if escritos > limite:
                    out.close()
                    os.remove(parcial)
                    raise HTTPException(status_code=413,
                                        detail=f"archivo mayor a {MAX_UPLOAD_MB} MB")
                out.write(chunk)
        os.replace(parcial, destino)
    except HTTPException:
        raise
    except OSError as e:
        if os.path.exists(parcial):
            os.remove(parcial)
        return JSONResponse(status_code=503, content={"error": str(e), "node": NODE})

    meta = leer_meta()
    meta[nombre] = {"por": user, "nodo": NODE, "ts": time.time()}
    escribir_meta(meta)
    return {"ok": True, "nombre": nombre, "bytes": escritos, "por": user, "node": NODE}


@app.get("/api/archivos/{nombre}")
def descargar_archivo(nombre: str, user: str = Depends(current_user)):
    ruta = os.path.join(FILES_DIR, nombre_seguro(nombre))
    if not os.path.isfile(ruta):
        raise HTTPException(status_code=404, detail="archivo no encontrado")
    return FileResponse(ruta, filename=os.path.basename(ruta),
                        media_type="application/octet-stream")


@app.delete("/api/archivos/{nombre}")
def borrar_archivo(nombre: str, user: str = Depends(current_user)):
    seguro = nombre_seguro(nombre)
    ruta = os.path.join(FILES_DIR, seguro)
    if not os.path.isfile(ruta):
        raise HTTPException(status_code=404, detail="archivo no encontrado")
    try:
        os.remove(ruta)
    except OSError as e:
        return JSONResponse(status_code=503, content={"error": str(e), "node": NODE})
    meta = leer_meta()
    meta.pop(seguro, None)
    escribir_meta(meta)
    return {"ok": True, "nombre": seguro, "por": user, "node": NODE}


# ---- Páginas --------------------------------------------------------------
@app.get("/login")
def login_page():
    return FileResponse(os.path.join(STATIC, "login.html"))


@app.get("/")
def root(request: Request):
    tok = request.cookies.get(COOKIE)
    if tok and read_token(tok):
        return FileResponse(os.path.join(STATIC, "index.html"))
    return RedirectResponse("/login", status_code=302)


# Recursos estáticos del portal (maqueta 3D de la red). Solo código de interfaz,
# sin datos: se sirve sin sesión, igual que la página de login.
app.mount("/static", StaticFiles(directory=STATIC), name="static")

# Métricas Prometheus (/metrics, público) — lo scrapea el stack de monitoreo.
Instrumentator().instrument(app).expose(app)
