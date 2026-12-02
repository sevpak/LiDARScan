# Scan Server Notes

Walkthrough of the scan server and the app code that talks to it. Goes in the order a scan travels: signing in, uploading, showing up on the site, and getting pulled down to another phone. Then how it's hosted.

Same as the other notes, anything that isn't everyday Python or Swift gets defined where it comes up, and each piece says where it came from.

---

## Big picture

**Server (`server/`)**
- `app.py`: the whole server. One Flask app with two halves, an API under `/api/` that the phone uses and normal web pages for the browser.
- `templates/` and `static/`: the site's pages, CSS and the 3D viewer (`viewer.js`).
- `test_app.py`: tests.
- `setup.sh`, `scan-server.service`, `renew-hook.sh`: putting it on the VM and keeping it running.

**App**
- `ScanServer.swift` (new): signing in, uploading, pulling scans down.
- `SignInView.swift` (new): the sign in / sign up sheet.
- `ScanViewerView.swift`: Upload button.
- `ScanLibraryView.swift`: Download from account button.
- `ScanStore.swift`: small helper to get a scan's file from its name.

Scanning, meshing and the library all still work without signing in. Only upload and pull need an account.

Why one Flask app for both: the API and the site need the same database and the same files, so splitting them would just mean two things to deploy.

---

## 1. The server, `app.py`

### Flask and the app factory
**Flask** is a small Python web framework. You write a function and tag it with a URL, and Flask calls it when that URL gets a request.

Everything's inside `create_app(data_dir)`, which builds the app and hands it back. That's Flask's **app factory** pattern. The reason for it is the tests: each test makes its own app pointed at a temp folder, so tests never touch real data. The last line, `app = create_app(...)`, is the real one gunicorn runs.

Reference: [Flask, Application Factories](https://flask.palletsprojects.com/en/stable/patterns/appfactories/)

### Database
Python's built in `sqlite3`. **SQLite** is a database that's just one file, no separate database server to run. Three tables:
- `users`: id, email, password hash
- `tokens`: login tokens for the phone, which user each belongs to
- `scans`: id, whose it is, its name, when it was uploaded, whether it has a mesh

`UNIQUE(user_id, name)` means a user can't have two scans with the same name, that's what makes re-uploading replace instead of duplicate (section 1, Upload).

`AUTOINCREMENT` on the scans id means a removed scan's id never gets reused. Without it SQLite can hand the biggest freed up id to the next new row, so an old link could end up pointing at a different scan.

One connection per request, kept in Flask's `g` (a spot to stash things for the current request) and closed when the request ends.

References: [Python sqlite3](https://docs.python.org/3/library/sqlite3.html), [SQLite, AUTOINCREMENT](https://www.sqlite.org/autoinc.html), [Flask, Using SQLite 3 with Flask](https://flask.palletsprojects.com/en/stable/patterns/sqlite3/)

### Files on disk
The database only has the list. The actual files sit at `<data>/<user id>/<scan id>.scan|obj|stl`.

The path is only ever built from our own numbers, never a filename the phone sent. If it used the phone's filename, someone could send `../../something` and write outside the folder. Ids are just numbers so that can't happen.

### Passwords
Never stored as typed. `generate_password_hash` from werkzeug (comes with Flask) runs it through a slow one way hash with a random salt, and `check_password_hash` checks a login against it. Same password twice gives two different hashes, so the database alone doesn't give away anyone's password.

Reference: [Werkzeug, utilities](https://werkzeug.palletsprojects.com/en/stable/utils/) (`generate_password_hash` / `check_password_hash` are in the security section)

### Tokens (how the phone stays signed in)
Signing up or in through the API gives back a **token**, a long random string from `secrets.token_urlsafe(32)`. The phone sends it on every request in a header, `Authorization: Bearer <token>`, and `token_user()` looks up whose it is. Sign out deletes it.

`secrets` is Python's module for random stuff that has to be unguessable, unlike `random` which is predictable.

References: [Python secrets](https://docs.python.org/3/library/secrets.html), [RFC 6750](https://www.rfc-editor.org/rfc/rfc6750) for the Bearer header format

### Upload, `POST /api/scans`
The phone sends the scan's name and the files as a **multipart form**, the same format a browser uses to upload a file. Name is the scan's date filename like `2026-12-01T15-12-00Z`.

- Name already there for this user: reuse its id so the files get replaced. That's how uploading the same scan again doesn't make a copy, and how a mesh gets added after the points.
- Only files that got sent get written, so re-uploading just the points keeps the mesh that's already there.
- `MAX_CONTENT_LENGTH` is 200MB, just so one request can't fill the disk.

### List and download, `GET /api/scans`
List of the user's scans (id, name, has_mesh) for pulling to another phone, then each file from `/api/scans/<id>/file.<ext>`. Someone else's scan gives a 404, same as one that doesn't exist.

### The site
Logging in on the site uses a **session cookie** instead of a token. Flask signs the cookie with `SECRET_KEY` so it can't be faked. The key lives on the VM (not the repo) and stays the same across restarts so you don't get logged out every deploy.
- `SameSite=Lax` means the browser won't send the cookie on a form posted from some other site, so another site can't make you delete your scans.
- `Secure` means it's only sent over HTTPS.

Pages: sign up, log in, the library (`/`), one scan (`/scans/<id>`) with the viewer and download buttons, and Remove from site.

`my_scan()` is the one place that checks a scan is yours, every page about one scan goes through it.

**Remove from site** deletes the files and the row on the server only. The phone keeps its copy, so you can upload the same scan again for a demo.

References: [Flask, Sessions](https://flask.palletsprojects.com/en/stable/quickstart/#sessions), [MDN, Set-Cookie](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Set-Cookie) (the SameSite part)

---

## 2. The 3D viewer on the site, `viewer.js`

**three.js** is the usual library for 3D in the browser, it draws with WebGL. Loaded straight from a CDN with an import map in `scan.html`, so there's no build step.

- Points: fetches the `.scan` and reads it as a `Float32Array`. Same 16 byte padding as on the phone (x, y, z, padding), so it keeps 3 floats out of every 4. Cyan dots on grey like the app.
- Mesh: three.js's `OBJLoader` reads the `.obj`. Our OBJs don't have normals (the direction each triangle faces, needed for lighting), so it works them out.
- `OrbitControls` does the mouse: drag to spin, right drag to move, scroll to zoom. Same idea as `OrbitCamera` in the app.
- ARKit and three.js both use meters with y up, so nothing gets flipped.

References: [three.js docs](https://threejs.org/docs/) (`OBJLoader` and `OrbitControls` are both in there under addons)

---

## 3. Hosting

### The VM
One **e2-micro** on Google Cloud, which is in the always free tier (in us-west1, us-central1 or us-east1, with up to 30GB standard disk). Debian 12. Static IP so the address the app uses doesn't change.

Reference: [Google Cloud free tier](https://cloud.google.com/free/docs/free-cloud-features) (the Compute Engine part)

### HTTPS with no domain
Let's Encrypt gives out free certs for a bare IP now, they just only last about 6 days. Debian's certbot was too old for that so `setup.sh` installs the newest from pip. A systemd timer checks twice a day, and `renew-hook.sh` copies the new cert over and restarts the server.

Reference: [Let's Encrypt, profiles](https://letsencrypt.org/docs/profiles/) (the short lived one is what IP certs use)

### Running it
**gunicorn** runs the Flask app for real (Flask's own `flask run` is only for testing). It does HTTPS itself with the cert, so there's no nginx in front, one less thing to set up.

**systemd** keeps it running. `scan-server.service` starts it on boot and restarts it if it crashes. It runs as its own `scans` user, not root. Normally only root can use port 443, `AmbientCapabilities=CAP_NET_BIND_SERVICE` gives just that one permission.

References: [gunicorn settings](https://docs.gunicorn.org/en/stable/settings.html), [systemd.exec](https://www.freedesktop.org/software/systemd/man/latest/systemd.exec.html)

---

## 4. The app side, `ScanServer.swift`

### Signing in
`signUp` and `signIn` post the email and password as JSON and get the token back. Wrong password and email already used come back as their own errors so the sheet can say which.

The token goes in the **Keychain**, iOS's locked storage for passwords, instead of `UserDefaults` which is just a plain file. Saved as a generic password item.

Reference: [Apple, Keychain services](https://developer.apple.com/documentation/security/keychain-services)

### Uploading
`upload(scan:)` builds the multipart form by hand: each part gets a little header with its name, and parts are split by a random boundary line. Sends the `.scan`, plus `.obj` and `.stl` if the scan has them. URLSession has no built in multipart helper so this is the usual way to do it.

References: [Apple, URLSession](https://developer.apple.com/documentation/foundation/urlsession), [RFC 7578](https://www.rfc-editor.org/rfc/rfc7578) for the multipart format

### If the server forgets the token
Any 401 on a request that had the token clears it on the phone, so the sign in sheet shows up next time instead of failing forever.

### Pulling to another phone
`pullMissing()` gets the list and downloads every scan this phone doesn't have yet.
- Skips names that are empty, start with a `.`, or have a `/`, since the name becomes a filename on the phone.
- Downloads the mesh files first and the `.scan` last. The library only lists `.scan` files, so if it dies halfway the scan just doesn't show yet instead of showing up missing its mesh.
- Sets each file's modified date to the date in its name, since the library sorts by it.

Pulled scans don't have a `.frames` file, so they can be viewed but not remeshed.

### Screens
- `SignInView` only shows up when you tap upload or download while signed out, then carries on with what you tapped.
- Viewer has an Upload button (hidden while meshing).
- Library has Download from account and Sign out.

---

## 5. Tests

`server/test_app.py` makes a fresh app in a temp folder for each test. Covers sign up / log in, uploading and re-uploading, someone else's scan being a 404, pulling, the site pages, and Remove from site.

```
cd server
python3 -m unittest test_app -v
```

The Swift side got checked on the Mac by building `ScanServer.swift` with a small test against the live server (sign up, upload, pull into a second folder, sign out), then deleting the test account.
