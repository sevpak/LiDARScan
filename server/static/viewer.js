// 3D viewer for one scan. Shows the points from the .scan file, and the
// mesh from the .obj if there is one, with a Points / Mesh toggle. three.js
// does the drawing, OrbitControls does the mouse (left drag spins, right
// drag moves, scroll zooms, same idea as the app's orbit camera).
// ARKit and three.js both use meters with y up, so nothing gets flipped
import * as THREE from "three";
import { OrbitControls } from "three/addons/controls/OrbitControls.js";
import { OBJLoader } from "three/addons/loaders/OBJLoader.js";

const box = document.getElementById("viewer");
const { scanUrl, objUrl } = box.dataset;

const renderer = new THREE.WebGLRenderer({ antialias: true });
renderer.setPixelRatio(window.devicePixelRatio);
box.appendChild(renderer.domElement);

const scene = new THREE.Scene();
scene.background = new THREE.Color(0x808080); // grey void like the app
scene.add(new THREE.HemisphereLight(0xffffff, 0x444444, 2));
const sun = new THREE.DirectionalLight(0xffffff, 1.5);
scene.add(sun);

const camera = new THREE.PerspectiveCamera(50, 1, 0.001, 100);
const controls = new OrbitControls(camera, renderer.domElement);
controls.enableDamping = true;

const status = document.createElement("div");
status.className = "status";
status.textContent = "Loading…";
box.appendChild(status);

// keep the canvas the size of the box
new ResizeObserver(() => {
  const w = box.clientWidth, h = box.clientHeight;
  renderer.setSize(w, h);
  camera.aspect = w / h;
  camera.updateProjectionMatrix();
}).observe(box);

// .scan is the raw bytes of the app's [simd_float3]. simd_float3 is padded
// to 16 bytes, so it's x, y, z, padding over and over. keep the first 3 of
// every 4 floats
async function loadPoints() {
  const raw = new Float32Array(await (await fetch(scanUrl)).arrayBuffer());
  const n = raw.length / 4;
  const xyz = new Float32Array(n * 3);
  for (let i = 0; i < n; i++) {
    xyz[i * 3] = raw[i * 4];
    xyz[i * 3 + 1] = raw[i * 4 + 1];
    xyz[i * 3 + 2] = raw[i * 4 + 2];
  }
  const geometry = new THREE.BufferGeometry();
  geometry.setAttribute("position", new THREE.BufferAttribute(xyz, 3));
  // size is in meters since sizeAttenuation shrinks far dots, like the app
  const material = new THREE.PointsMaterial({ color: 0x00ffff, size: 0.004, sizeAttenuation: true });
  return new THREE.Points(geometry, material);
}

// our OBJs are just v and f lines, no normals, so work them out for the
// lighting
async function loadMesh() {
  const obj = await new OBJLoader().loadAsync(objUrl);
  const material = new THREE.MeshStandardMaterial({ color: 0xdddddd, roughness: 0.8, side: THREE.DoubleSide });
  obj.traverse((child) => {
    if (child.isMesh) {
      child.geometry.computeVertexNormals();
      child.material = material;
    }
  });
  return obj;
}

// point the camera at the middle of the scan from far enough back to see
// all of it
function frame(object) {
  const sphere = new THREE.Box3().setFromObject(object).getBoundingSphere(new THREE.Sphere());
  const r = sphere.radius || 0.1;
  controls.target.copy(sphere.center);
  camera.position.copy(sphere.center).add(new THREE.Vector3(0, r * 0.6, r * 2.2));
  sun.position.copy(camera.position);
  controls.update();
}

const shown = {};
let current = null;
let framed = false;

async function show(kind) {
  status.hidden = false;
  try {
    shown[kind] ??= await (kind === "points" ? loadPoints() : loadMesh());
  } catch (e) {
    status.textContent = `Couldn't load the ${kind}`;
    return;
  }
  status.hidden = true;
  if (current) scene.remove(current);
  current = shown[kind];
  scene.add(current);
  // only frame the first time so switching keeps your view
  if (!framed) {
    frame(current);
    framed = true;
  }
  for (const b of buttons) b.classList.toggle("on", b.dataset.kind === kind);
}

const buttons = [];
if (objUrl) {
  const bar = document.createElement("div");
  bar.className = "toggle";
  for (const [kind, label] of [["points", "Points"], ["mesh", "Mesh"]]) {
    const b = document.createElement("button");
    b.textContent = label;
    b.dataset.kind = kind;
    b.onclick = () => show(kind);
    bar.appendChild(b);
    buttons.push(b);
  }
  box.appendChild(bar);
}

renderer.setAnimationLoop(() => {
  controls.update();
  sun.position.copy(camera.position);
  renderer.render(scene, camera);
});

show("points");
