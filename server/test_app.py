"""
Tests for the scan server. Uses Flask's test client so nothing has to
actually be running, every test gets its own empty data folder.

    cd server && python3 -m unittest test_app -v
"""

import io
import os
import re
import sqlite3
import tempfile
import unittest
from datetime import datetime, timezone

from app import create_app

NAME = "2026-12-01T15-12-00Z"
SCAN = b"\x00" * 32  # 2 points, 16 bytes each


# shared setup and helpers, no tests of its own
class Base(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.app = create_app(self.dir)
        self.app.testing = True
        self.app.config["SIGNUPS_OPEN"] = True
        self.c = self.app.test_client()

    def rows(self, sql):
        con = sqlite3.connect(os.path.join(self.dir, "scans.db"))
        out = con.execute(sql).fetchall()
        con.close()
        return out

    def signup(self, email="a@b.com", password="pw"):
        r = self.c.post("/api/signup", json={"email": email, "password": password})
        return r.get_json()["token"]

    def upload(self, token, name=NAME, title=None, **files):
        data = {"name": name}
        if title is not None:
            data["title"] = title
        for key, body in files.items():
            data[key] = (io.BytesIO(body), f"x.{key}")
        return self.c.post("/api/scans", data=data, headers={"Authorization": f"Bearer {token}"})


class ApiTests(Base):
    def test_signup_login_token(self):
        self.assertTrue(self.signup())
        r = self.c.post("/api/login", json={"email": "a@b.com", "password": "pw"})
        self.assertEqual(r.status_code, 200)
        self.assertTrue(r.get_json()["token"])
        r = self.c.post("/api/login", json={"email": "a@b.com", "password": "nope"})
        self.assertEqual(r.status_code, 401)

    def test_duplicate_signup(self):
        self.signup("a@b.com")
        r = self.c.post("/api/signup", json={"email": " A@b.com ", "password": "pw"})
        self.assertEqual(r.status_code, 409)
        self.assertEqual(len(self.rows("SELECT * FROM users")), 1)

    def test_upload_then_add_mesh(self):
        t = self.signup()
        r1 = self.upload(t, scan=SCAN)
        self.assertEqual(r1.status_code, 201)
        r2 = self.upload(t, scan=SCAN, obj=b"v 0 0 0\n")
        self.assertEqual(r2.status_code, 201)
        self.assertEqual(r1.get_json()["id"], r2.get_json()["id"])
        rows = self.rows("SELECT user_id, id, has_mesh FROM scans")
        self.assertEqual(len(rows), 1)
        user_id, scan_id, has_mesh = rows[0]
        self.assertEqual(has_mesh, 1)
        self.assertTrue(os.path.exists(os.path.join(self.dir, str(user_id), f"{scan_id}.obj")))
        # points only reupload keeps the mesh
        self.upload(t, scan=SCAN)
        self.assertEqual(self.rows("SELECT has_mesh FROM scans")[0][0], 1)

    def test_upload_bad(self):
        t = self.signup()
        self.assertEqual(self.upload(t, obj=b"v 0 0 0\n").status_code, 400)
        self.assertEqual(self.upload(t, name="", scan=SCAN).status_code, 400)
        self.assertEqual(self.rows("SELECT * FROM scans"), [])
        user_dir = os.path.join(self.dir, "1")
        self.assertFalse(os.path.exists(user_dir) and os.listdir(user_dir))

    def test_bad_token(self):
        r = self.c.post("/api/scans", data={"name": NAME})
        self.assertEqual(r.status_code, 401)
        self.assertIsNotNone(r.get_json())
        r = self.upload("nope", scan=SCAN)
        self.assertEqual(r.status_code, 401)
        self.assertIsNotNone(r.get_json())
        t = self.signup()
        r = self.c.post("/api/logout", headers={"Authorization": f"Bearer {t}"})
        self.assertEqual(r.status_code, 204)
        self.assertEqual(self.upload(t, scan=SCAN).status_code, 401)


class PullTests(Base):
    def auth(self, token):
        return {"Authorization": f"Bearer {token}"}

    def listed(self, token):
        return self.c.get("/api/scans", headers=self.auth(token)).get_json()

    def test_list_has_title_and_time(self):
        t = self.signup()
        before = datetime.now(timezone.utc).replace(microsecond=0)
        self.upload(t, title="Desk lamp", scan=SCAN)
        item = self.listed(t)[0]
        self.assertEqual(item["title"], "Desk lamp")
        self.assertRegex(item["uploaded_at"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")
        when = datetime.strptime(item["uploaded_at"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        self.assertGreaterEqual(when, before)

    def test_uploaded_at_rounds_up(self):
        # the phone compares this with the mesh file's date, so it can't come
        # out earlier than the real upload time
        t = self.signup()
        self.upload(t, scan=SCAN)
        exact = self.rows("SELECT uploaded_at FROM scans")[0][0]
        exact = datetime.fromisoformat(exact)
        listed = datetime.strptime(self.listed(t)[0]["uploaded_at"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        self.assertGreaterEqual(listed, exact)

    def test_title_updates_on_reupload(self):
        t = self.signup()
        self.upload(t, title="a", scan=SCAN)
        self.upload(t, title="b", scan=SCAN)
        items = self.listed(t)
        self.assertEqual([i["title"] for i in items], ["b"])

    def test_title_weird_chars(self):
        t = self.signup()
        weird = '../"\U0001F642 x'
        scan_id = self.upload(t, title=weird, scan=SCAN).get_json()["id"]
        self.assertEqual(self.listed(t)[0]["title"], weird)
        self.assertEqual(os.listdir(os.path.join(self.dir, "1")), [f"{scan_id}.scan"])

    def test_untitled_is_empty(self):
        t = self.signup()
        self.upload(t, scan=SCAN)
        self.assertEqual(self.listed(t)[0]["title"], "")

    def test_migrates_old_db(self):
        # the live server has a scans table from before titles existed
        d = tempfile.mkdtemp()
        con = sqlite3.connect(os.path.join(d, "scans.db"))
        con.executescript("""
            CREATE TABLE scans (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL,
                name TEXT NOT NULL, uploaded_at TEXT NOT NULL, has_mesh INTEGER NOT NULL, UNIQUE(user_id, name));
            INSERT INTO scans (user_id, name, uploaded_at, has_mesh) VALUES (1, 'old', '2026-12-01T00:00:00+00:00', 0);
        """)
        con.commit()
        con.close()
        create_app(d)
        con = sqlite3.connect(os.path.join(d, "scans.db"))
        self.assertEqual(con.execute("SELECT name, title FROM scans").fetchall(), [("old", "")])
        con.close()

    def test_list_mine(self):
        ta, tb = self.signup("a@b.com"), self.signup("b@b.com")
        self.upload(ta, scan=SCAN, obj=b"v 0 0 0\n")
        self.upload(tb, name="other", scan=SCAN)
        r = self.c.get("/api/scans", headers=self.auth(ta))
        self.assertEqual(r.status_code, 200)
        self.assertEqual([(s["name"], s["has_mesh"]) for s in r.get_json()], [(NAME, True)])
        self.assertIn("id", r.get_json()[0])

    def test_download_mine(self):
        t = self.signup()
        scan_id = self.upload(t, scan=SCAN, obj=b"v 0 0 0\n").get_json()["id"]
        self.assertEqual(self.c.get(f"/api/scans/{scan_id}/file.scan", headers=self.auth(t)).data, SCAN)
        self.assertEqual(self.c.get(f"/api/scans/{scan_id}/file.obj", headers=self.auth(t)).data, b"v 0 0 0\n")
        # no stl uploaded
        self.assertEqual(self.c.get(f"/api/scans/{scan_id}/file.stl", headers=self.auth(t)).status_code, 404)

    def test_pull_other_user_404(self):
        ta, tb = self.signup("a@b.com"), self.signup("b@b.com")
        scan_id = self.upload(ta, scan=SCAN).get_json()["id"]
        self.assertEqual(self.c.get(f"/api/scans/{scan_id}/file.scan", headers=self.auth(tb)).status_code, 404)

    def test_pull_needs_token(self):
        t = self.signup()
        scan_id = self.upload(t, scan=SCAN).get_json()["id"]
        for url in ["/api/scans", f"/api/scans/{scan_id}/file.scan"]:
            r = self.c.get(url, headers=self.auth("nope"))
            self.assertEqual(r.status_code, 401, url)
            self.assertIsNotNone(r.get_json())


class ClosedSignupTests(Base):
    def test_signups_closed(self):
        self.app.config["SIGNUPS_OPEN"] = False
        r = self.c.post("/api/signup", json={"email": "a@b.com", "password": "pw"})
        self.assertEqual(r.status_code, 403)
        self.assertEqual(self.c.get("/signup").status_code, 404)
        self.assertEqual(self.c.post("/signup", data={"email": "a@b.com", "password": "pw"}).status_code, 404)
        self.assertNotIn("Sign up", self.c.get("/login").get_data(as_text=True))
        self.assertEqual(self.rows("SELECT * FROM users"), [])


class SiteTests(Base):
    # site signup through the form, then grab a token for that same user
    # through the API so we can upload as them
    def site_user(self, email):
        self.c.post("/logout")
        r = self.c.post("/signup", data={"email": email, "password": "pw"})
        self.assertEqual(r.status_code, 302)
        return self.c.post("/api/login", json={"email": email, "password": "pw"}).get_json()["token"]

    def test_site_login_and_list(self):
        t = self.site_user("a@b.com")
        self.upload(t, scan=SCAN)
        page = self.c.get("/").get_data(as_text=True)
        self.assertIn("Dec 1, 2026", page)
        self.assertIn("2 points", page)

    def test_list_requires_login(self):
        r = self.c.get("/")
        self.assertEqual(r.status_code, 302)
        self.assertIn("/login", r.headers["Location"])

    def test_site_dup_signup(self):
        self.site_user("a@b.com")
        self.c.post("/logout")
        r = self.c.post("/signup", data={"email": "a@b.com", "password": "pw"})
        self.assertIn("email already used", r.get_data(as_text=True))

    def test_other_user_cannot_see(self):
        ta = self.site_user("a@b.com")
        scan_id = self.upload(ta, scan=SCAN, obj=b"v 0 0 0\n", stl=b"x").get_json()["id"]
        self.site_user("b@b.com")
        for url in [f"/scans/{scan_id}", f"/scans/{scan_id}/file.scan",
                    f"/scans/{scan_id}/file.obj", f"/scans/{scan_id}/file.stl"]:
            self.assertEqual(self.c.get(url).status_code, 404, url)
        self.assertEqual(self.c.post(f"/scans/{scan_id}/delete").status_code, 404)
        self.assertTrue(os.path.exists(os.path.join(self.dir, "1", f"{scan_id}.scan")))
        self.assertNotIn("points", self.c.get("/").get_data(as_text=True))

    def test_download(self):
        t = self.site_user("a@b.com")
        scan_id = self.upload(t, scan=SCAN).get_json()["id"]
        r = self.c.get(f"/scans/{scan_id}/file.scan?dl=1")
        self.assertEqual(r.data, SCAN)
        self.assertIn(f"{NAME}.scan", r.headers["Content-Disposition"])
        self.assertEqual(self.c.get(f"/scans/{scan_id}").status_code, 200)

    def test_delete(self):
        t = self.site_user("a@b.com")
        scan_id = self.upload(t, scan=SCAN, obj=b"v 0 0 0\n").get_json()["id"]
        r = self.c.post(f"/scans/{scan_id}/delete")
        self.assertEqual(r.status_code, 302)
        self.assertEqual(self.rows("SELECT * FROM scans"), [])
        self.assertEqual(os.listdir(os.path.join(self.dir, "1")), [])

    def test_reupload_after_remove(self):
        # removing from the site and uploading the same scan again from the
        # phone brings it back, that's the demo
        t = self.site_user("a@b.com")
        scan_id = self.upload(t, scan=SCAN).get_json()["id"]
        self.c.post(f"/scans/{scan_id}/delete")
        self.assertEqual(self.upload(t, scan=SCAN).status_code, 201)
        self.assertIn("2 points", self.c.get("/").get_data(as_text=True))

    def test_ids_not_reused(self):
        # removing the newest scan and uploading a different one shouldn't
        # hand the new one the old id, or an old list would point at it
        t = self.site_user("a@b.com")
        old = self.upload(t, scan=SCAN).get_json()["id"]
        self.c.post(f"/scans/{old}/delete")
        new = self.upload(t, name="different", scan=SCAN).get_json()["id"]
        self.assertNotEqual(old, new)

    def test_list_survives_missing_file(self):
        # a .scan gone from disk shouldn't take the whole page down
        t = self.site_user("a@b.com")
        scan_id = self.upload(t, scan=SCAN).get_json()["id"]
        os.remove(os.path.join(self.dir, "1", f"{scan_id}.scan"))
        self.assertEqual(self.c.get("/").status_code, 200)

    def test_site_shows_title(self):
        t = self.site_user("a@b.com")
        self.upload(t, title="Desk lamp", scan=SCAN)
        self.upload(t, name="2026-11-30T08-00-00Z", scan=SCAN)
        page = self.c.get("/").get_data(as_text=True)
        self.assertIn("Desk lamp", page)
        self.assertIn("Dec 1, 2026", page)
        self.assertIn("Untitled scan", page)

    def test_bad_ext(self):
        t = self.site_user("a@b.com")
        scan_id = self.upload(t, scan=SCAN).get_json()["id"]
        self.assertEqual(self.c.get(f"/scans/{scan_id}/file.frames").status_code, 404)


if __name__ == "__main__":
    unittest.main()
