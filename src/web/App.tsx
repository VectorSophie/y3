import { useEffect, useMemo, useRef, useState } from "react";
import * as monaco from "monaco-editor";
import * as THREE from "three";
import { OrbitControls } from "three/examples/jsm/controls/OrbitControls.js";
import { parseProgram, runProgramWithTrace, type Program, type StepTrace } from "../v1/core";
import { buildShareUrl, extractSourceFromSearch } from "./permalink";

const DEFAULT_SOURCE = `@layer 0
값은 1이다
조건이면 위로
아니다 아래로

@layer 1
출력은 "T"이다

@layer -1
출력은 "F"이다`;

function createThreeScene(canvas: HTMLDivElement) {
  const scene = new THREE.Scene();
  scene.background = new THREE.Color("#0a0c10");
  scene.fog = new THREE.Fog(0x0a0c10, 16, 42);

  const camera = new THREE.PerspectiveCamera(65, canvas.clientWidth / canvas.clientHeight, 0.1, 1000);
  camera.position.set(6, 8, 10);
  camera.lookAt(0, 0, 0);

  const renderer = new THREE.WebGLRenderer({ antialias: true });
  renderer.setSize(canvas.clientWidth, canvas.clientHeight);
  canvas.innerHTML = "";
  canvas.appendChild(renderer.domElement);

  const controls = new OrbitControls(camera, renderer.domElement);
  controls.enableDamping = true;
  controls.dampingFactor = 0.08;
  controls.minDistance = 4;
  controls.maxDistance = 40;
  controls.target.set(0, 0, 0);

  const light = new THREE.DirectionalLight(0xd7e6f2, 0.9);
  light.position.set(8, 12, 8);
  scene.add(light);
  scene.add(new THREE.AmbientLight(0x3a4a5c, 0.7));

  const floor = new THREE.GridHelper(60, 24, 0x2a3542, 0x181d24);
  floor.position.y = -3;
  scene.add(floor);

  const root = new THREE.Group();
  scene.add(root);

  const pointerMesh = new THREE.Mesh(
    new THREE.SphereGeometry(0.25, 20, 20),
    new THREE.MeshStandardMaterial({ color: 0xf2a541, emissive: 0xf2a541, emissiveIntensity: 0.5 }),
  );
  scene.add(pointerMesh);

  const trail = new THREE.Group();
  scene.add(trail);

  let animationFrameId: number;
  const animate = () => {
    controls.update();
    renderer.render(scene, camera);
    animationFrameId = requestAnimationFrame(animate);
  };
  animate();

  const onResize = () => {
    const width = canvas.clientWidth;
    const height = canvas.clientHeight;
    renderer.setSize(width, height);
    camera.aspect = width / height;
    camera.updateProjectionMatrix();
  };

  window.addEventListener("resize", onResize);

  const zoomBy = (factor: number) => {
    const offset = camera.position.clone().sub(controls.target);
    offset.multiplyScalar(factor);
    camera.position.copy(controls.target).add(offset);
    controls.update();
  };

  return {
    scene,
    root,
    trail,
    pointerMesh,
    zoomIn: () => zoomBy(0.8),
    zoomOut: () => zoomBy(1.25),
    resetView: () => {
      camera.position.set(6, 8, 10);
      controls.target.set(0, 0, 0);
      controls.update();
    },
    dispose: () => {
      cancelAnimationFrame(animationFrameId);
      window.removeEventListener("resize", onResize);
      controls.dispose();
      renderer.dispose();
      canvas.innerHTML = "";
    },
  };
}

const cellBoxGeometry = new THREE.BoxGeometry(0.85, 0.85, 0.85);
const cellMaterial = new THREE.MeshStandardMaterial({
  color: 0x2f4d63,
  emissive: 0x1a2a36,
  transparent: true,
  opacity: 0.85,
});

function drawProgramCells(group: THREE.Group, program: Program) {
  group.clear();

  for (const cell of program.cells.values()) {
    const cube = new THREE.Mesh(cellBoxGeometry, cellMaterial);
    cube.position.set(cell.x * 1.2, -cell.y * 1.2, cell.z * 1.2);
    group.add(cube);
  }
}

function updateTrailLine(trail: THREE.Group, points: THREE.Vector3[]) {
  trail.clear();
  if (points.length < 2) {
    return;
  }

  const geometry = new THREE.BufferGeometry().setFromPoints(points);
  const material = new THREE.LineDashedMaterial({ color: 0xf2a541, dashSize: 0.18, gapSize: 0.12 });
  const line = new THREE.Line(geometry, material);
  line.computeLineDistances();
  trail.add(line);
}

export function App() {
  const editorContainerRef = useRef<HTMLDivElement | null>(null);
  const sceneContainerRef = useRef<HTMLDivElement | null>(null);
  const editorRef = useRef<monaco.editor.IStandaloneCodeEditor | null>(null);
  const sceneRef = useRef<ReturnType<typeof createThreeScene> | null>(null);
  const timerRef = useRef<number | null>(null);
  const isRevealingTimerRef = useRef<number | null>(null);
  const shareCopiedTimerRef = useRef<number | null>(null);

  const [source, setSource] = useState(() => extractSourceFromSearch(window.location.search) ?? DEFAULT_SOURCE);
  const [program, setProgram] = useState<Program | null>(null);
  const [trace, setTrace] = useState<StepTrace[]>([]);
  const [traceIndex, setTraceIndex] = useState(0);
  const [errorText, setErrorText] = useState<string>("");
  const [shareCopied, setShareCopied] = useState(false);
  const [isRevealing, setIsRevealing] = useState(false);

  useEffect(() => {
    if (!editorContainerRef.current) {
      return;
    }

    editorRef.current = monaco.editor.create(editorContainerRef.current, {
      value: source,
      language: "plaintext",
      fontSize: 14,
      minimap: { enabled: false },
      automaticLayout: true,
      theme: "vs-dark",
    });

    const disposable = editorRef.current.onDidChangeModelContent(() => {
      const next = editorRef.current?.getValue() ?? "";
      setSource(next);
    });

    return () => {
      disposable.dispose();
      editorRef.current?.dispose();
      editorRef.current = null;
    };
  }, []);

  useEffect(() => {
    if (!sceneContainerRef.current) {
      return;
    }

    sceneRef.current = createThreeScene(sceneContainerRef.current);

    return () => {
      sceneRef.current?.dispose();
      sceneRef.current = null;
    };
  }, []);

  const currentTrace = useMemo(() => trace[traceIndex] ?? null, [trace, traceIndex]);

  useEffect(() => {
    if (!sceneRef.current || !program) {
      return;
    }
    drawProgramCells(sceneRef.current.root, program);
    sceneRef.current.trail.clear();
  }, [program]);

  useEffect(() => {
    if (!sceneRef.current || !currentTrace) {
      return;
    }

    sceneRef.current.pointerMesh.position.set(
      currentTrace.pos.x * 1.2,
      -currentTrace.pos.y * 1.2,
      currentTrace.pos.z * 1.2,
    );

    // Derived fresh from [trace, traceIndex] rather than accumulated via a
    // mutating ref, so stepping back or resetting shows the trail up to the
    // current point instead of a stray line jumping back across old ground.
    const visited = trace.slice(0, traceIndex + 1).slice(-60);
    const points = visited.map((step) => new THREE.Vector3(step.pos.x * 1.2, -step.pos.y * 1.2, step.pos.z * 1.2));
    updateTrailLine(sceneRef.current.trail, points);
  }, [currentTrace, trace, traceIndex]);

  const stopPlayback = () => {
    if (timerRef.current !== null) {
      window.clearInterval(timerRef.current);
      timerRef.current = null;
    }
  };

  const parseAndRun = () => {
    stopPlayback();
    setTrace([]);
    setTraceIndex(0);
    setErrorText("");

    try {
      const parsed = parseProgram(source);
      setProgram(parsed);
      const executed = runProgramWithTrace(parsed);
      setTrace(executed.trace);
      if (isRevealingTimerRef.current !== null) {
        window.clearTimeout(isRevealingTimerRef.current);
      }
      setIsRevealing(true);
      isRevealingTimerRef.current = window.setTimeout(() => setIsRevealing(false), 500);
    } catch (error) {
      setProgram(null);
      if (error instanceof Error) {
        setErrorText(error.message);
      } else {
        setErrorText("Unknown error");
      }
    }
  };

  const startPlayback = () => {
    stopPlayback();
    timerRef.current = window.setInterval(() => {
      setTraceIndex((prev) => {
        if (prev + 1 >= trace.length) {
          stopPlayback();
          return prev;
        }
        return prev + 1;
      });
    }, 500);
  };

  const stepForward = () => {
    stopPlayback();
    setTraceIndex((prev) => Math.min(prev + 1, trace.length - 1));
  };

  const stepBackward = () => {
    stopPlayback();
    setTraceIndex((prev) => Math.max(prev - 1, 0));
  };

  const handleShare = async () => {
    const url = buildShareUrl(window.location.href, source);
    try {
      await navigator.clipboard.writeText(url);
      if (shareCopiedTimerRef.current !== null) {
        window.clearTimeout(shareCopiedTimerRef.current);
      }
      setShareCopied(true);
      shareCopiedTimerRef.current = window.setTimeout(() => setShareCopied(false), 2000);
    } catch {
      window.prompt("Copy this link:", url);
    }
  };

  return (
    <div className="app-shell">
      <header className="title-bar">
        <span className="traffic-lights">
          <span className="dot dot-red" />
          <span className="dot dot-yellow" />
          <span className="dot dot-green" />
        </span>
        <span className="wordmark">Y3</span>
        <span className="tagline">strict 3D spatial execution — dimensional revision</span>
      </header>
      <div className="layout">
        <section className="editor-panel">
          <header>
            <h1>Source</h1>
            <p>One line, one cell. Strict Korean-token grammar.</p>
          </header>
          <div ref={editorContainerRef} className="editor" />
          <div className="controls">
            <button onClick={parseAndRun}>▶ Validate &amp; Run</button>
            <button onClick={startPlayback} disabled={trace.length === 0}>
              ⏵ Animate
            </button>
            <button onClick={stepBackward} disabled={trace.length === 0 || traceIndex === 0}>
              ⏮ Step back
            </button>
            <button onClick={stepForward} disabled={trace.length === 0 || traceIndex >= trace.length - 1}>
              ⏭ Step forward
            </button>
            <button
              onClick={() => {
                stopPlayback();
                setTraceIndex(0);
              }}
              disabled={trace.length === 0}
            >
              ↺ Reset
            </button>
            <button onClick={handleShare} disabled={trace.length === 0}>
              {shareCopied ? "✓ Link copied" : "⛓ Share"}
            </button>
          </div>
          {errorText ? <pre className="error">{errorText}</pre> : null}
        </section>

        <section className="viewer-panel">
          <header>
            <h1>3D Trace</h1>
            <div className="camera-controls">
              <button onClick={() => sceneRef.current?.zoomIn()} title="Zoom in" aria-label="Zoom in">
                +
              </button>
              <button onClick={() => sceneRef.current?.zoomOut()} title="Zoom out" aria-label="Zoom out">
                −
              </button>
              <button onClick={() => sceneRef.current?.resetView()} title="Reset camera">
                ⤾ Reset view
              </button>
            </div>
          </header>
          <div ref={sceneContainerRef} className={`scene${isRevealing ? " is-revealing" : ""}`} />
          <p className="scene-hint">Drag to orbit · scroll to zoom</p>
          <div className="instrument-row">
            <div className="instrument">
              <span className="label">Position</span>
              <span className="value">
                {currentTrace ? `${currentTrace.pos.x},${currentTrace.pos.y},${currentTrace.pos.z}` : "—"}
              </span>
            </div>
            <div className="instrument">
              <span className="label">Direction</span>
              <span className="value">
                {currentTrace ? `${currentTrace.dir.dx},${currentTrace.dir.dy},${currentTrace.dir.dz}` : "—"}
              </span>
            </div>
            <div className="instrument">
              <span className="label">Stack</span>
              <span className="value">{currentTrace ? `[${currentTrace.stack.join(",")}]` : "[]"}</span>
            </div>
            <div className="instrument">
              <span className="label">Memory</span>
              <span className="value">
                {currentTrace ? `${currentTrace.memoryPointer}:${currentTrace.memoryValue}` : "0:0"}
              </span>
            </div>
            <div className="instrument">
              <span className="label">Output</span>
              <span className="value">{currentTrace ? currentTrace.output : ""}</span>
            </div>
            <div className="instrument">
              <span className="label">Step</span>
              <span className="value">
                {currentTrace ? `${currentTrace.step}/${trace.length}` : `0/${trace.length}`}
              </span>
            </div>
          </div>
        </section>
      </div>
      <footer className="status-bar">
        <span className="status-dot" data-active={trace.length > 0} />
        <span>{trace.length > 0 ? "Ready" : "Idle"}</span>
        <span className="status-sep">·</span>
        <span>Y3 v2</span>
      </footer>
    </div>
  );
}
