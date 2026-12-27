# Scan server

Little Flask server the app uploads scans to, plus a site where you log in and look at / download your scans. Runs on one free e2-micro on GCP, no domain, HTTPS straight on the IP.

How it all works is in `docs/Scan Server Notes.md`, this is just how to run it.

## Run it locally

```
cd server
python3 -m venv venv && . venv/bin/activate
pip install -r requirements.txt
SIGNUPS=open flask --app app run
```

`SIGNUPS=open` is so you can make an account locally. Site's at http://127.0.0.1:5000. Database and scans go in `server/data/` (gitignored). The app always talks to the GCP IP (`ScanServer.baseURL`) so local is just for the site and the tests.

## Tests

```
cd server
python3 -m unittest test_app -v
```

## Making the VM from scratch

Only needed if the project gets deleted. Free tier only covers an e2-micro in us-west1, us-central1 or us-east1 with a 30GB standard disk, so keep it to that.

```
gcloud projects create <project id>
gcloud billing projects link <project id> --billing-account=<billing account>
gcloud services enable compute.googleapis.com --project <project id>
gcloud config set project <project id>

gcloud compute addresses create scan-server-ip --region us-west1
gcloud compute firewall-rules create allow-http-https --allow tcp:80,tcp:443 --target-tags web
gcloud compute instances create scan-server --zone us-west1-b --machine-type e2-micro \
    --image-family debian-12 --image-project debian-cloud \
    --boot-disk-size 30GB --boot-disk-type pd-standard \
    --address <static ip> --tags web
```

Port 80 is only there so Let's Encrypt can check the IP is ours when it hands out a cert, the server itself only listens on 443.

Then push the code (next section). If the IP changed, update `baseURL` in `ScanServer.swift` too.

## Pushing new code

From the repo root:

```
git archive --format=tar.gz -o /tmp/server.tgz HEAD server
gcloud compute scp /tmp/server.tgz server/setup.sh scan-server:/tmp/ --zone us-west1-b
gcloud compute ssh scan-server --zone us-west1-b --command "sudo sh /tmp/setup.sh <static ip>"
```

`setup.sh` is safe to run again, it keeps the database, scans, secret key and cert. First run also gets the cert and sets up the renew timer.

If there's anything on the server you care about, back up the database first:

```
gcloud compute ssh scan-server --zone us-west1-b --command "sudo -u scans cp /var/lib/scan-server/scans.db /var/lib/scan-server/scans.db.bak"
```

## Where stuff is on the VM

- `/opt/scan-server` code and venv
- `/var/lib/scan-server` database and scan files
- `/etc/scan-server` secret key and a copy of the cert
- `/opt/certbot` certbot from pip

Logs: `sudo journalctl -u scan-server`

## Sign ups

Closed by default so randoms can't make accounts and upload to the VM. To let someone sign up, add `SIGNUPS=open` to `/etc/scan-server/env` and `sudo systemctl restart scan-server`, then take it back out after.

## Cert

Let's Encrypt IP certs only last 6 days. `certbot-renew.timer` checks twice a day and renews when it's close, then `renew-hook.sh` copies the new cert over and restarts the server. Test it with `sudo /opt/certbot/bin/certbot renew --dry-run`.
