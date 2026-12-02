#!/bin/sh
# builds the app's meshing code on the Mac so it can be checked without the
# phone. ./tools/mesh_check.sh test, or ./tools/mesh_check.sh X.frames out
set -e
cd "$(dirname "$0")/.."
src=Lidar_Scan/Lidar_Scan
mkdir -p tools/build
swiftc -O -swift-version 5 -parse-as-library -o tools/build/mesh_check tools/mesh_check.swift \
    $src/Frames.swift $src/ICP.swift $src/TSDF.swift $src/MarchingCubes.swift $src/MeshFile.swift
tools/build/mesh_check "$@"
