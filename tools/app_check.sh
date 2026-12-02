#!/bin/sh
# builds the app's non-screen code (saving, titles, thumbnails, upload
# status) on the Mac and checks it without the phone. ./tools/app_check.sh
set -e
cd "$(dirname "$0")/.."
src=Lidar_Scan/Lidar_Scan
mkdir -p tools/build
swiftc -swift-version 5 -parse-as-library -o tools/build/app_check tools/app_check.swift \
    $src/ScanStore.swift $src/Thumbnail.swift $src/UploadStatus.swift
tools/build/app_check
