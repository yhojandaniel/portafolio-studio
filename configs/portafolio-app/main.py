import os, json, socket, hashlib, hmac, base64, time
import psycopg2
from fastapi import FastAPI, Request, HTTPException, Depends
from fastapi.responses import JSONResponse, FileResponse, RedirectResponse
from prometheus_fastapi_instrumentator import Instrumentator
from pydantic import BaseModel

# Portafolio Studio — nodo ON-PREMISE (app1/app2, tras HAProxy).
#   - Lee y ESCRIBE directo en PostgreSQL (vm-db). Funciona sin internet.
#   - Los empleados presenciales crean/consultan registros en local (trabajo asíncrono);
#     bridge-sync.sh propaga esos datos al nodo cloud cuando hay enlace.
#   - Seguridad: mismo login que el cloud (PBKDF2 + sesión HMAC, cookie HttpOnly).
DATABASE_URL = os.environ.get("DATABASE_URL", "postgresql://port_app:CAMBIAR_ESTA_CLAVE@10.0.50.30:5432/portafolio")
NODE = socket.gethostname()
STATIC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "static")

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


app = FastAPI(title="Portafolio Studio — Sede")


class Creds(BaseModel):
    username: str
    password: str


class NuevoCliente(BaseModel):
    nombre: str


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
    return {"status": "ok", "node": NODE}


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
                "source": "PostgreSQL (vm-db) directo", "registros": n, "node": NODE}
    except Exception as e:
        return JSONResponse(status_code=503, content={
            "mode": "on-premise", "db": "down", "source": "BD no disponible",
            "error": str(e), "node": NODE})


@app.get("/api/clientes")
def clientes(user: str = Depends(current_user)):
    try:
        conn = db()
        cur = conn.cursor()
        cur.execute("SELECT id, nombre FROM clientes ORDER BY id")
        rows = [{"id": r[0], "nombre": r[1]} for r in cur.fetchall()]
        conn.close()
        return {"source": "on-premise (directo)", "node": NODE, "clientes": rows}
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
        # id robusto ante esquemas con o sin secuencia (demo)
        cur.execute("SELECT COALESCE(MAX(id), 0) + 1 FROM clientes")
        nid = cur.fetchone()[0]
        cur.execute("INSERT INTO clientes (id, nombre) VALUES (%s, %s)", (nid, nombre))
        conn.commit()
        conn.close()
        return {"ok": True, "id": nid, "nombre": nombre, "por": user, "node": NODE}
    except Exception as e:
        return JSONResponse(status_code=503, content={"error": str(e), "node": NODE})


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


# Métricas Prometheus (/metrics, público) — lo scrapea el stack de monitoreo.
Instrumentator().instrument(app).expose(app)
