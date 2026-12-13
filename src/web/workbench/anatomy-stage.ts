import * as THREE from "three";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import { RoomEnvironment } from "three/examples/jsm/environments/RoomEnvironment.js";
import { EffectComposer } from "three/examples/jsm/postprocessing/EffectComposer.js";
import { RenderPass } from "three/examples/jsm/postprocessing/RenderPass.js";
import { GTAOPass } from "three/examples/jsm/postprocessing/GTAOPass.js";
import { OutputPass } from "three/examples/jsm/postprocessing/OutputPass.js";
import { HINGE, jawGeometry, ribsAt, sizeAt, skullGeometry, vertebraGeometry } from "./anatomy";

// ?anatomy: the bones alone, under studio light, for judging the anatomy itself.
export function mountAnatomyStage(host: HTMLElement): void {
  const renderer = new THREE.WebGLRenderer({ antialias: true, preserveDrawingBuffer: true });
  renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
  renderer.setSize(host.clientWidth, host.clientHeight);
  renderer.toneMapping = THREE.ACESFilmicToneMapping;
  renderer.toneMappingExposure = 0.8;
  host.appendChild(renderer.domElement);
  const scene = new THREE.Scene();
  scene.background = new THREE.Color(0x0b0b0c);
  scene.environment = new THREE.PMREMGenerator(renderer).fromScene(new RoomEnvironment(), 0.04).texture;
  scene.environmentIntensity = 0.55;
  const camera = new THREE.PerspectiveCamera(32, host.clientWidth / host.clientHeight, 0.1, 200);
  camera.position.set(6, 4, 9);
  const controls = new OrbitControls(camera, renderer.domElement);
  const key = new THREE.DirectionalLight(0xfff4e6, 1.6);
  key.position.set(4, 8, 5);
  scene.add(key);

  const ivory = new THREE.MeshPhysicalMaterial({ color: 0xd9d1c1, roughness: 0.48, clearcoat: 0.3, clearcoatRoughness: 0.45 });
  const skull = new THREE.Mesh(skullGeometry(), ivory);
  const jaw = new THREE.Mesh(jawGeometry(), ivory);
  const head = new THREE.Group();
  const hinge = new THREE.Group();
  hinge.position.set(...HINGE);
  jaw.position.set(-HINGE[0], -HINGE[1], -HINGE[2]);
  hinge.add(jaw);
  hinge.rotation.z = -0.55;
  head.add(skull, hinge);
  head.position.set(-1.2, 1.2, 0);
  scene.add(head);

  // A body along a coiling curve, vertebrae spaced along it.
  const curve = new THREE.CatmullRomCurve3(
    Array.from({ length: 40 }, (_, i) => {
      const t = i / 39;
      const a = t * Math.PI * 3.2;
      return new THREE.Vector3(Math.cos(a) * (2.4 - t), -t * 2.2 + 0.6, Math.sin(a) * (2.4 - t));
    }),
  );
  const geo = [0, 0.5, 1].map((r) => vertebraGeometry(r));
  const count = Math.floor(curve.getLength() / 0.19);
  const meshes = geo.map((g) => new THREE.InstancedMesh(g, ivory, count));
  const used = [0, 0, 0];
  const m = new THREE.Matrix4(), q = new THREE.Quaternion(), basis = new THREE.Matrix4();
  for (let i = 0; i < count; i++) {
    const u = i / count;
    const p = curve.getPointAt(u), t = curve.getTangentAt(u).negate();
    const side = new THREE.Vector3().crossVectors(new THREE.Vector3(0, 1, 0), t).normalize();
    const up = new THREE.Vector3().crossVectors(t, side).normalize();
    basis.makeBasis(t, up, side);
    q.setFromRotationMatrix(basis);
    const r = ribsAt(u), k = r > 0.75 ? 2 : r > 0.25 ? 1 : 0;
    const s = sizeAt(u) * 0.62;
    m.compose(p, q, new THREE.Vector3(s, s, s * (k === 1 ? 1 : 1)));
    meshes[k]!.setMatrixAt(used[k]!++, m);
  }
  meshes.forEach((mesh, k) => {
    mesh.count = used[k]!;
    scene.add(mesh);
  });
  const neck = curve.getPointAt(0);
  head.position.copy(neck).add(new THREE.Vector3(0.1, 0.05, 0));
  head.lookAt(neck.clone().add(curve.getTangentAt(0).negate()));
  head.rotateY(-Math.PI / 2);
  head.scale.setScalar(1.0);
  controls.target.set(0, -0.4, 0);
  if (new URLSearchParams(location.search).get("anatomy") === "skull") {
    meshes.forEach((mesh) => (mesh.visible = false));
    head.position.set(0, 0, 0);
    head.rotation.set(0, 0, 0);
    controls.target.set(0.9, -0.1, 0);
    camera.position.set(0.9, 0.2, 5.2);
  }
  (window as unknown as { stage: unknown }).stage = { camera, controls, head, renderer, scene };
  const composer = new EffectComposer(renderer);
  composer.addPass(new RenderPass(scene, camera));
  const ao = new GTAOPass(scene, camera, host.clientWidth, host.clientHeight);
  ao.updateGtaoMaterial({ radius: 0.35, distanceExponent: 1.5, thickness: 1, scale: 1.2 });
  composer.addPass(ao);
  composer.addPass(new OutputPass());
  const loop = () => {
    controls.update();
    composer.render();
    requestAnimationFrame(loop);
  };
  loop();
}
