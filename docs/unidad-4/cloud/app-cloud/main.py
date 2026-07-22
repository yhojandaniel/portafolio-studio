import os, json, socket, sqlite3, datetime, hashlib, hmac, base64, time
from fastapi import FastAPI, Request, HTTPException, Depends
from fastapi.responses import JSONResponse, FileResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

# Variante CLOUD-PUENTE del Portafolio, con autenticación.
#   - Datos: JSON sincronizado desde la sede (vm-db) o fallback SQLite local.
#   - Seguridad: login con sesión firmada (HMAC), cookie HttpOnly/Secure,
#     contraseñas con PBKDF2-HMAC-SHA256 (salt por usuario).
DATA_DIR = os.environ.get("DATA_DIR", "/data")
JSON_PATH = os.path.join(DATA_DIR, "clientes.json")   # lo deja bridge-sync.sh
FILES_JSON = os.path.join(DATA_DIR, "archivos.json")  # inventario del NAS (sync)
DB_PATH = os.path.join(DATA_DIR, "portafolio.db")     # fallback local
STATIC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "static")
NODE = socket.gethostname()

SECRET = (os.environ.get("SESSION_SECRET") or "dev-insecure-change-me").encode()
COOKIE = "pf_session"
SESSION_TTL = 8 * 3600  # 8 horas

# Usuarios demo (PBKDF2). En producción vendrían del directorio LDAP de la sede
# (mismo puente): si existe /data/users.json lo usa; si no, estos de respaldo.
FALLBACK_USERS = {
    "empleado": "200000$8b487b43ba2e41b4a381e2810dad1a8c$c786bdae97ee300e46864ab76209c5038bd1bb58dc8aa493fc925a78fcf08f9c",
    "admin": "200000$d505004fb5e9c17b123d3d1d78cd911c$d051586e533819cf86ce768b39fa5dcfbc8107117fc5a91615c847ada5467f6a",
}


def load_users():
    try:
        with open(os.path.join(DATA_DIR, "users.json")) as f:
            return json.load(f)
    except (FileNotFoundError, json.JSONDecodeError):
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


def init_fallback_db():
    os.makedirs(DATA_DIR, exist_ok=True)
    conn = sqlite3.connect(DB_PATH)
    cur = conn.cursor()
    cur.execute("CREATE TABLE IF NOT EXISTS clientes (id INTEGER PRIMARY KEY, nombre TEXT)")
    cur.execute("SELECT COUNT(*) FROM clientes")
    if cur.fetchone()[0] == 0:
        cur.executemany(
            "INSERT INTO clientes (id, nombre) VALUES (?, ?)",
            [(1, "Ana Torres (fallback)"), (2, "Luis Perez (fallback)"), (3, "Maria Gomez (fallback)")],
        )
    conn.commit()
    conn.close()


app = FastAPI(title="Portafolio Studio")
init_fallback_db()


class Creds(BaseModel):
    username: str
    password: str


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


# ---- Salud (pública: liveness/readiness de k3s) ---------------------------
@app.get("/health")
def health():
    # "site":"cloud" delata que responde el respaldo: si la sede ve esto al consultar
    # la puerta pública, sabe que el túnel se cayó y la puerta conmutó aquí.
    return {"status": "ok", "site": "cloud", "node": NODE}


# ---- Datos (protegidos) ---------------------------------------------------
def _read_sync():
    try:
        with open(JSON_PATH) as f:
            payload = json.load(f)
        return payload.get("clientes", []), payload.get("synced_at")
    except (FileNotFoundError, json.JSONDecodeError):
        return None


# Si esta app responde, es porque nginx NO pudo usar el túnel (somos el respaldo).
# Aun así el JSON sincronizado puede ser reciente o llevar horas parado: pasado este
# umbral la copia se declara vieja en vez de fingir que la sede sigue conectada.
STALE_S = int(os.environ.get("SYNC_STALE_SECONDS", "150"))


@app.get("/api/status")
def status(user: str = Depends(current_user)):
    synced = _read_sync()
    if synced is not None:
        clientes, ts = synced
        age = None
        try:
            age = round((datetime.datetime.now(datetime.timezone.utc)
                         - datetime.datetime.fromisoformat(ts)).total_seconds())
        except Exception:
            pass
        fresco = age is not None and age <= STALE_S
        return {"bridge": "up" if fresco else "stale",
                "source": ("on-premise (vm-db)" if fresco
                           else "copia de la sede (sin sincronizar)"),
                "synced_at": ts, "age_seconds": age, "stale_after": STALE_S,
                "registros": len(clientes), "node": NODE}
    return {"bridge": "down", "source": "cloud-fallback (SQLite)", "node": NODE}


@app.get("/api/clientes")
def clientes(user: str = Depends(current_user)):
    synced = _read_sync()
    if synced is not None:
        rows, ts = synced
        return {"source": "on-premise (vm-db)", "synced_at": ts, "node": NODE, "clientes": rows}
    try:
        conn = sqlite3.connect(DB_PATH)
        cur = conn.cursor()
        cur.execute("SELECT id, nombre FROM clientes ORDER BY id")
        rows = [{"id": r[0], "nombre": r[1]} for r in cur.fetchall()]
        conn.close()
        return {"source": "cloud-fallback (SQLite)", "node": NODE, "clientes": rows}
    except Exception as e:
        return JSONResponse(status_code=503, content={"node": NODE, "error": str(e)})


# ---- Archivos del NAS (solo lectura en este nodo) -------------------------
# Con el enlace ARRIBA el remoto no llega aquí: la puerta nginx lo lleva por el
# túnel a la app de la sede, que sí escribe en el NAS (RAID1 de vm-nas).
# Este nodo es el FALLBACK: solo muestra el inventario que dejó bridge-sync.sh,
# porque sin enlace no hay forma de escribir en el NAS sin arriesgar dos verdades.
@app.get("/api/archivos")
def archivos(user: str = Depends(current_user)):
    try:
        with open(FILES_JSON) as f:
            payload = json.load(f)
        return {"node": NODE, "modo": "solo-lectura",
                "nas": {"montado": False, "escribible": False,
                        "origen": "inventario sincronizado desde la sede (vm-nas)",
                        "synced_at": payload.get("synced_at")},
                "archivos": payload.get("archivos", [])}
    except (FileNotFoundError, json.JSONDecodeError):
        return {"node": NODE, "modo": "solo-lectura",
                "nas": {"montado": False, "escribible": False,
                        "origen": "sin inventario (sede nunca sincronizada)"},
                "archivos": []}


@app.post("/api/archivos")
def subir_bloqueado(user: str = Depends(current_user)):
    # Regla single-writer: el NAS solo se escribe desde la sede.
    return JSONResponse(status_code=503, content={
        "error": "Enlace con la sede caído: el nodo de respaldo es de solo lectura. "
                 "El archivo se podrá subir cuando el enlace vuelva.",
        "node": NODE})


@app.get("/api/archivos/{nombre}")
def descarga_bloqueada(nombre: str, user: str = Depends(current_user)):
    return JSONResponse(status_code=503, content={
        "error": "El contenido vive en el NAS de la sede; con el enlace caído solo se "
                 "puede consultar el inventario.", "archivo": nombre, "node": NODE})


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
