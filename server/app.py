"""
Scan server. The app uploads scans here and the site lets you look at them
and download them. One Flask app does both, the API under /api/ for the
phone and normal pages for the browser.

    flask --app app run                           # local
    python3 -m unittest test_app -v               # tests

users, login tokens and the scan list live in SQLite, the actual files
sit on disk at <data>/<user id>/<scan id>.scan|obj|stl
"""

import os
import secrets
import sqlite3
from datetime import datetime, timedelta, timezone
from functools import wraps

from flask import (Flask, abort, g, jsonify, redirect, render_template, request,
                   send_file, session, url_for)
from werkzeug.security import check_password_hash, generate_password_hash

EXTS = ("scan", "obj", "stl")

SCHEMA = """
CREATE TABLE IF NOT EXISTS users (
    id INTEGER PRIMARY KEY,
    email TEXT UNIQUE NOT NULL,
    pw_hash TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS tokens (
    token TEXT PRIMARY KEY,
    user_id INTEGER NOT NULL
);
-- AUTOINCREMENT so a removed scan's id never gets handed to a new one
CREATE TABLE IF NOT EXISTS scans (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id INTEGER NOT NULL,
    name TEXT NOT NULL,
    uploaded_at TEXT NOT NULL,
    has_mesh INTEGER NOT NULL,
    title TEXT NOT NULL DEFAULT '',
    UNIQUE(user_id, name)
);
"""


def create_app(data_dir):
    app = Flask(__name__)
    # big meshes can be tens of MB, this is just so nobody fills the disk
    # with one request
    app.config["MAX_CONTENT_LENGTH"] = 200 * 1024 * 1024
    # closed unless SIGNUPS=open is in /etc/scan-server/env, so randoms
    # can't make accounts and fill the VM
    app.config["SIGNUPS_OPEN"] = os.environ.get("SIGNUPS") == "open"
    os.makedirs(data_dir, exist_ok=True)
    db_path = os.path.join(data_dir, "scans.db")
    with sqlite3.connect(db_path) as con:
        con.executescript(SCHEMA)
        # databases made before scans had titles get the column added, the
        # rows already there just end up untitled
        columns = [row[1] for row in con.execute("PRAGMA table_info(scans)")]
        if "title" not in columns:
            con.execute("ALTER TABLE scans ADD COLUMN title TEXT NOT NULL DEFAULT ''")

    # one connection per request, closed when the request ends
    def db():
        if "db" not in g:
            g.db = sqlite3.connect(db_path)
            g.db.row_factory = sqlite3.Row
        return g.db

    @app.teardown_appcontext
    def close_db(_):
        con = g.pop("db", None)
        if con is not None:
            con.close()

    # paths only ever come from our own ids, never from a filename the
    # phone sent, so nobody can sneak in a "../" path
    def scan_path(user_id, scan_id, ext):
        return os.path.join(data_dir, str(user_id), f"{scan_id}.{ext}")

    app.db, app.scan_path = db, scan_path

    # ---- API for the app ----

    def credentials():
        body = request.get_json(silent=True) or {}
        email = str(body.get("email", "")).strip().lower()
        password = str(body.get("password", ""))
        return email, password

    def new_token(user_id):
        token = secrets.token_urlsafe(32)
        db().execute("INSERT INTO tokens VALUES (?, ?)", (token, user_id))
        db().commit()
        return token

    # who the Authorization: Bearer <token> header belongs to, or None
    def token_user():
        header = request.headers.get("Authorization", "")
        if not header.startswith("Bearer "):
            return None
        row = db().execute("SELECT user_id FROM tokens WHERE token = ?", (header[7:],)).fetchone()
        return row["user_id"] if row else None

    @app.post("/api/signup")
    def api_signup():
        if not app.config["SIGNUPS_OPEN"]:
            return jsonify(error="sign ups are closed"), 403
        email, password = credentials()
        if not email or not password:
            return jsonify(error="email and password needed"), 400
        try:
            cur = db().execute("INSERT INTO users (email, pw_hash) VALUES (?, ?)",
                               (email, generate_password_hash(password)))
        except sqlite3.IntegrityError:
            return jsonify(error="email already used"), 409
        return jsonify(token=new_token(cur.lastrowid))

    @app.post("/api/login")
    def api_login():
        email, password = credentials()
        row = db().execute("SELECT id, pw_hash FROM users WHERE email = ?", (email,)).fetchone()
        if not row or not check_password_hash(row["pw_hash"], password):
            return jsonify(error="wrong email or password"), 401
        return jsonify(token=new_token(row["id"]))

    @app.post("/api/logout")
    def api_logout():
        header = request.headers.get("Authorization", "")
        db().execute("DELETE FROM tokens WHERE token = ?", (header[7:],))
        db().commit()
        return "", 204

    @app.post("/api/scans")
    def api_upload():
        user_id = token_user()
        if user_id is None:
            return jsonify(error="not signed in"), 401
        name = request.form.get("name", "").strip()
        if not name or "scan" not in request.files:
            return jsonify(error="need a name and a scan file"), 400

        # same name again means the same scan, reuse its id so the files
        # just get replaced. that's how a mesh gets added later
        row = db().execute("SELECT id FROM scans WHERE user_id = ? AND name = ?",
                           (user_id, name)).fetchone()
        if row:
            scan_id = row["id"]
        else:
            scan_id = db().execute(
                "INSERT INTO scans (user_id, name, uploaded_at, has_mesh) VALUES (?, ?, '', 0)",
                (user_id, name)).lastrowid

        os.makedirs(os.path.dirname(scan_path(user_id, scan_id, "scan")), exist_ok=True)
        # only overwrite what got sent, so a points only reupload keeps the
        # mesh that's already there
        for ext in EXTS:
            if ext in request.files:
                request.files[ext].save(scan_path(user_id, scan_id, ext))

        has_mesh = os.path.exists(scan_path(user_id, scan_id, "obj"))
        # the name you typed on the phone. just text in the database, never
        # part of a path. empty means untitled
        title = request.form.get("title", "").strip()[:100]
        db().execute("UPDATE scans SET uploaded_at = ?, has_mesh = ?, title = ? WHERE id = ?",
                     (datetime.now(timezone.utc).isoformat(), int(has_mesh), title, scan_id))
        db().commit()
        return jsonify(id=scan_id), 201

    # upload time as 2026-12-01T15:12:01Z for the phone. rounded up to the
    # next whole second, never down, since the phone checks if its mesh file
    # is newer than this and rounding down could make a mesh saved right
    # before the upload look newer than it
    def whole_second(stamp):
        t = datetime.fromisoformat(stamp)
        if t.microsecond:
            t = t.replace(microsecond=0) + timedelta(seconds=1)
        return t.strftime("%Y-%m-%dT%H:%M:%SZ")

    # for pulling scans down to another phone. the list, then each file
    @app.get("/api/scans")
    def api_list():
        user_id = token_user()
        if user_id is None:
            return jsonify(error="not signed in"), 401
        rows = db().execute("SELECT id, name, title, has_mesh, uploaded_at FROM scans WHERE user_id = ? ORDER BY name DESC",
                            (user_id,)).fetchall()
        return jsonify([{"id": r["id"], "name": r["name"], "title": r["title"],
                         "has_mesh": bool(r["has_mesh"]), "uploaded_at": whole_second(r["uploaded_at"])}
                        for r in rows])

    @app.get("/api/scans/<int:scan_id>/file.<ext>")
    def api_file(scan_id, ext):
        user_id = token_user()
        if user_id is None:
            return jsonify(error="not signed in"), 401
        # same as the site, someone else's scan is just a 404
        row = db().execute("SELECT id FROM scans WHERE id = ? AND user_id = ?", (scan_id, user_id)).fetchone()
        path = scan_path(user_id, scan_id, ext)
        if row is None or ext not in EXTS or not os.path.exists(path):
            return jsonify(error="not found"), 404
        return send_file(path)

    # ---- the site ----

    # sessions are a signed cookie, so the key has to stay the same across
    # restarts or everyone gets logged out. random fallback is fine locally
    app.secret_key = os.environ.get("SECRET_KEY") or os.urandom(32)
    app.config["SESSION_COOKIE_SAMESITE"] = "Lax"
    app.config["SESSION_COOKIE_SECURE"] = "SECRET_KEY" in os.environ

    # the scan, only if it belongs to whoever's logged in. someone else's
    # scan gets a 404 same as one that doesn't exist, so you can't tell
    # which ids are real
    def my_scan(scan_id):
        row = db().execute("SELECT * FROM scans WHERE id = ? AND user_id = ?",
                           (scan_id, session.get("user_id"))).fetchone()
        if row is None:
            abort(404)
        return row

    def login_required(view):
        @wraps(view)
        def wrapper(*args, **kwargs):
            if "user_id" not in session:
                return redirect(url_for("login"))
            return view(*args, **kwargs)
        return wrapper

    # the app names scans like 2026-12-01T15-12-00Z, turn that into
    # "Dec 1, 2026 3:12 PM UTC" like the in app library
    @app.template_filter("scan_date")
    def scan_date(name):
        try:
            d = datetime.strptime(name, "%Y-%m-%dT%H-%M-%SZ")
        except ValueError:
            return name
        return f"{d:%b} {d.day}, {d.year} {d.hour % 12 or 12}:{d:%M} {d:%p} UTC"

    def account_form(template, check):
        if request.method == "POST":
            email = request.form.get("email", "").strip().lower()
            password = request.form.get("password", "")
            user_id, error = check(email, password)
            if user_id:
                session.clear()
                session["user_id"], session["email"] = user_id, email
                return redirect(url_for("library"))
            return render_template(template, error=error, email=email)
        return render_template(template)

    @app.route("/signup", methods=["GET", "POST"])
    def signup():
        if not app.config["SIGNUPS_OPEN"]:
            abort(404)
        def check(email, password):
            if not email or not password:
                return None, "email and password needed"
            try:
                cur = db().execute("INSERT INTO users (email, pw_hash) VALUES (?, ?)",
                                   (email, generate_password_hash(password)))
            except sqlite3.IntegrityError:
                return None, "email already used"
            db().commit()
            return cur.lastrowid, None
        return account_form("signup.html", check)

    @app.route("/login", methods=["GET", "POST"])
    def login():
        def check(email, password):
            row = db().execute("SELECT id, pw_hash FROM users WHERE email = ?", (email,)).fetchone()
            if not row or not check_password_hash(row["pw_hash"], password):
                return None, "wrong email or password"
            return row["id"], None
        return account_form("login.html", check)

    @app.post("/logout")
    def logout():
        session.clear()
        return redirect(url_for("login"))

    @app.get("/")
    @login_required
    def library():
        rows = db().execute("SELECT * FROM scans WHERE user_id = ? ORDER BY name DESC",
                            (session["user_id"],)).fetchall()
        # point count is file size / 16, same as ScanStore.pointCount. a file
        # missing off disk just shows 0 instead of breaking the whole page
        def points(r):
            path = scan_path(r["user_id"], r["id"], "scan")
            return os.path.getsize(path) // 16 if os.path.exists(path) else 0
        scans = [dict(r, points=points(r)) for r in rows]
        return render_template("list.html", scans=scans)

    @app.get("/scans/<int:scan_id>")
    @login_required
    def scan_page(scan_id):
        return render_template("scan.html", scan=my_scan(scan_id))

    @app.get("/scans/<int:scan_id>/file.<ext>")
    @login_required
    def scan_file(scan_id, ext):
        scan = my_scan(scan_id)
        path = scan_path(scan["user_id"], scan_id, ext)
        if ext not in EXTS or not os.path.exists(path):
            abort(404)
        # ?dl=1 saves it with the scan's name, without it the viewer just
        # reads the bytes
        return send_file(path, as_attachment=request.args.get("dl") == "1",
                         download_name=f"{scan['name']}.{ext}")

    @app.post("/scans/<int:scan_id>/delete")
    @login_required
    def delete_scan(scan_id):
        scan = my_scan(scan_id)
        for ext in EXTS:
            path = scan_path(scan["user_id"], scan_id, ext)
            if os.path.exists(path):
                os.remove(path)
        db().execute("DELETE FROM scans WHERE id = ?", (scan_id,))
        db().commit()
        return redirect(url_for("library"))

    return app


app = create_app(os.environ.get("SCAN_DATA", "data"))
