import os, socket
from fastapi import FastAPI
from fastapi.staticfiles import StaticFiles
from fastapi.responses import JSONResponse
from prometheus_fastapi_instrumentator import Instrumentator
import psycopg2

DATABASE_URL = os.environ.get("DATABASE_URL", "postgresql://port_app:CAMBIAR_ESTA_CLAVE@10.0.50.30:5432/portafolio")
NODE = socket.gethostname()

app = FastAPI(title="Portafolio")

@app.get("/health")
def health():
    return {"status": "ok", "node": NODE}

@app.get("/api/clientes")
def clientes():
    try:
        conn = psycopg2.connect(DATABASE_URL, connect_timeout=3)
        cur = conn.cursor()
        cur.execute("SELECT id, nombre FROM clientes ORDER BY id")
        rows = [{"id": r[0], "nombre": r[1]} for r in cur.fetchall()]
        conn.close()
        return {"node": NODE, "clientes": rows}
    except Exception as e:
        return JSONResponse(status_code=503, content={"node": NODE, "error": str(e)})

Instrumentator().instrument(app).expose(app)
app.mount("/", StaticFiles(directory="static", html=True), name="static")
