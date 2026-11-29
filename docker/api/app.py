"""API backend EduTech Campus."""
import os

import psycopg2
from flask import Flask, jsonify

app = Flask(__name__)


def connexion():
    return psycopg2.connect(
        host=os.environ["DB_HOST"],
        dbname=os.environ["DB_NAME"],
        user=os.environ["DB_USER"],
        password=os.environ["DB_PASSWORD"],
        connect_timeout=3,
    )


@app.get("/sante")
def sante():
    try:
        conn = connexion()
        with conn.cursor() as cur:
            cur.execute("SELECT 1")
        conn.close()
        return jsonify(statut="ok", base="ok")
    except psycopg2.Error:
        return jsonify(statut="degrade", base="injoignable"), 503


@app.get("/cours")
def cours():
    conn = connexion()
    with conn.cursor() as cur:
        cur.execute("SELECT id, code, titre FROM cours ORDER BY code")
        lignes = cur.fetchall()
    conn.close()
    return jsonify([{"id": i, "code": c, "titre": t} for i, c, t in lignes])
