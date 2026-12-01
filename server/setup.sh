#!/bin/sh
# sets up (or updates) the scan server on a fresh Debian VM. run as root
# on the VM after copying server.tgz (git archive of server/) to /tmp:
#
#     sudo sh setup.sh <static ip>
#
# safe to run again to push new code, it keeps the database, scans, secret
# key and cert
set -e
IP=$1
[ -n "$IP" ] || { echo "usage: setup.sh <static ip>"; exit 1; }

apt-get update -qq
apt-get install -y -qq python3-venv

# the server runs as its own user with no login, not root
id scans >/dev/null 2>&1 || useradd --system --home /opt/scan-server --shell /usr/sbin/nologin scans
mkdir -p /opt/scan-server /var/lib/scan-server /etc/scan-server
chown scans /var/lib/scan-server

# code
rm -rf /tmp/server && tar xzf /tmp/server.tgz -C /tmp
cp -r /tmp/server/. /opt/scan-server/
python3 -m venv /opt/scan-server/venv
/opt/scan-server/venv/bin/pip install -q -r /opt/scan-server/requirements.txt

# secret key for login cookies, made once so restarts don't log everyone out
if [ ! -f /etc/scan-server/env ]; then
    echo "SECRET_KEY=$(python3 -c 'import secrets; print(secrets.token_hex(32))')" > /etc/scan-server/env
    echo "SCAN_DATA=/var/lib/scan-server" >> /etc/scan-server/env
    chmod 600 /etc/scan-server/env
fi

cp /opt/scan-server/scan-server.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable scan-server

# Debian's certbot is too old for IP certs, so use the newest one from pip
[ -x /opt/certbot/bin/certbot ] || { python3 -m venv /opt/certbot && /opt/certbot/bin/pip install -q certbot; }

# first cert. port 80 has to be free since certbot answers Let's Encrypt's
# check itself. the deploy hook copies the cert over and (re)starts the server
if [ ! -d /etc/letsencrypt/live ]; then
    /opt/certbot/bin/certbot certonly --standalone --non-interactive --agree-tos \
        --register-unsafely-without-email --preferred-profile shortlived \
        --ip-address "$IP" --deploy-hook /opt/scan-server/renew-hook.sh
fi

# pip certbot doesn't come with a renew timer like the Debian one, so make
# one. twice a day, certbot only actually renews when the cert is close to
# running out (IP certs only last 6 days)
cat > /etc/systemd/system/certbot-renew.service <<EOF
[Unit]
Description=Renew Let's Encrypt cert
[Service]
Type=oneshot
ExecStart=/opt/certbot/bin/certbot renew --quiet
EOF
cat > /etc/systemd/system/certbot-renew.timer <<EOF
[Unit]
Description=Renew Let's Encrypt cert twice a day
[Timer]
OnCalendar=*-*-* 00,12:00:00
RandomizedDelaySec=1h
Persistent=true
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now certbot-renew.timer

systemctl restart scan-server
systemctl --no-pager status scan-server | head -5
