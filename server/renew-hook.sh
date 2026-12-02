#!/bin/sh
# certbot runs this every time it gets a new cert (every few days, IP certs
# only last 6). copies the cert somewhere the scans user can read it and
# restarts the server so it picks it up
set -e
install -o scans -m 600 "$RENEWED_LINEAGE/fullchain.pem" "$RENEWED_LINEAGE/privkey.pem" /etc/scan-server/
systemctl restart scan-server
