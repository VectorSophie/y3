# Y3 Web IDE Revamp Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship the v1.5 web-IDE slice of the Y3 dimensional-revision spec — shareable permalinks, in-browser step controls, and a real visual identity — replacing the current generic dark-panel-with-cyan-accent look.

**Architecture:** `src/web/styles.css` gets a full token-driven rewrite (blueprint/drafting palette — chosen because Yi Sang, Y3's namesake, was a licensed architectural draftsman who published poems as literal blueprints; also a deliberate move off the "near-black + single accent" look the IDE currently has, which is one of the three generic AI-design defaults). `src/web/App.tsx` gets a new `permalink.ts` collaborator for URL sharing, restructured layout (title bar + instrument-row runtime panel), step-by-step controls, and a restyled three.js scene (wireframe cells, grid floor, dashed trail).

**Design tokens:**
- Color: `--bp-ground: #0d2b4e` (cyanotype blue background), `--bp-ground-deep: #081d38` (panel background), `--bp-line: #6fb8e0` (hairline/active), `--bp-line-dim: #2f5578` (inactive hairline), `--bp-paper: #eef3f6` (primary text), `--bp-signal: #f2a541` (pointer/active accent), `--bp-danger: #e0574c` (errors)
- Type: IBM Plex Sans KR (display/UI copy, has real Korean glyph coverage) + IBM Plex Mono (coordinates/stack/trace data) — one family pairing, not a grab-bag
- Layout: title bar (blueprint title-block) + two-pane body (editor / 3D+instruments), sharp corners throughout (no border-radius — blueprints don't have rounded corners), runtime state as a horizontal instrument-callout row instead of a stacked list
- Signature: the three.js pointer trail renders as a dashed construction-line (like a draftsman's guide line), not solid dots, on a faint cyan grid-paper floor

**Tech Stack:** React, three.js, Monaco, Vite, Vitest.

---

### Task 1: Fonts and design tokens

**Files:**
- Modify: `package.json` (new dependencies)
- Modify: `src/main.tsx`
- Modify: `src/web/styles.css`

- [ ] **Step 1: Install font packages**

Run: `npm install @fontsource/ibm-plex-sans-kr @fontsource/ibm-plex-mono`
Expected: both added to `package.json` dependencies.

- [ ] **Step 2: Import fonts in the app entry point**

In `src/main.tsx`, add font imports before the existing `styles.css` import:

```tsx
import React from "react";
import ReactDOM from "react-dom/client";
import { App } from "./web/App";
import "@fontsource/ibm-plex-sans-kr/400.css";
import "@fontsource/ibm-plex-sans-kr/600.css";
import "@fontsource/ibm-plex-mono/400.css";
import "@fontsource/ibm-plex-mono/500.css";
import "./web/styles.css";
```

- [ ] **Step 3: Replace `src/web/styles.css` with the token-driven blueprint stylesheet**

Replace the entire file contents with:

```css
:root {
  color-scheme: dark;
  --bp-ground: #0d2b4e;
  --bp-ground-deep: #081d38;
  --bp-line: #6fb8e0;
  --bp-line-dim: #2f5578;
  --bp-paper: #eef3f6;
  --bp-signal: #f2a541;
  --bp-danger: #e0574c;
  --bp-danger-ground: #3a1410;
  --bp-font-display: "IBM Plex Sans KR", "IBM Plex Sans", system-ui, sans-serif;
  --bp-font-mono: "IBM Plex Mono", ui-monospace, SFMono-Regular, Menlo, monospace;
}

* {
  box-sizing: border-box;
}

body {
  margin: 0;
  background: var(--bp-ground);
  color: var(--bp-paper);
  font-family: var(--bp-font-display);
}

.app-shell {
  display: flex;
  flex-direction: column;
  height: 100vh;
}

.title-bar {
  display: flex;
  align-items: baseline;
  gap: 0.75rem;
  padding: 0.6rem 1.1rem;
  border-bottom: 1px solid var(--bp-line-dim);
  background: var(--bp-ground-deep);
}

.title-bar .wordmark {
  font-family: var(--bp-font-mono);
  font-weight: 500;
  font-size: 1.1rem;
  letter-spacing: 0.08em;
  color: var(--bp-line);
}

.title-bar .tagline {
  font-size: 0.78rem;
  color: var(--bp-line-dim);
  text-transform: uppercase;
  letter-spacing: 0.06em;
}

.layout {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 1rem;
  flex: 1;
  min-height: 0;
  padding: 1rem;
}

.editor-panel,
.viewer-panel {
  border: 1px solid var(--bp-line-dim);
  border-radius: 2px;
  background: var(--bp-ground-deep);
  display: flex;
  flex-direction: column;
  min-height: 0;
}

.editor-panel header {
  padding: 0.75rem 1rem;
  border-bottom: 1px solid var(--bp-line-dim);
}

.editor-panel h1 {
  margin: 0;
  font-size: 0.95rem;
  font-weight: 600;
  letter-spacing: 0.02em;
}

.editor-panel p {
  margin: 0.35rem 0 0;
  color: var(--bp-line);
  font-size: 0.8rem;
}

.editor {
  flex: 1;
  min-height: 0;
  background-image: linear-gradient(var(--bp-line-dim) 1px, transparent 1px);
  background-size: 100% 19px;
  background-color: var(--bp-ground-deep);
}

.controls {
  padding: 0.75rem;
  border-top: 1px solid var(--bp-line-dim);
  display: flex;
  flex-wrap: wrap;
  gap: 0.5rem;
}

button {
  border: 1px solid var(--bp-line);
  background: transparent;
  color: var(--bp-paper);
  border-radius: 2px;
  padding: 0.4rem 0.75rem;
  font-family: var(--bp-font-display);
  font-size: 0.75rem;
  font-weight: 600;
  text-transform: uppercase;
  letter-spacing: 0.06em;
  cursor: pointer;
  transition: background-color 120ms ease, color 120ms ease;
}

button:hover:not(:disabled) {
  background: var(--bp-line);
  color: var(--bp-ground-deep);
}

button:focus-visible {
  outline: 2px solid var(--bp-signal);
  outline-offset: 2px;
}

button:disabled {
  opacity: 0.35;
  cursor: not-allowed;
}

.scene {
  flex: 1;
  min-height: 0;
  border-bottom: 1px solid var(--bp-line-dim);
}

.scene.is-revealing {
  animation: sheet-reveal 500ms ease-out;
}

@keyframes sheet-reveal {
  from {
    filter: brightness(1.8);
    opacity: 0.4;
  }
  to {
    filter: brightness(1);
    opacity: 1;
  }
}

@media (prefers-reduced-motion: reduce) {
  .scene.is-revealing {
    animation: none;
  }
}

.instrument-row {
  display: grid;
  grid-auto-flow: column;
  grid-auto-columns: 1fr;
  overflow-x: auto;
}

.instrument {
  padding: 0.6rem 0.85rem;
  border-right: 1px solid var(--bp-line-dim);
}

.instrument:last-child {
  border-right: none;
}

.instrument .label {
  display: block;
  font-size: 0.65rem;
  text-transform: uppercase;
  letter-spacing: 0.08em;
  color: var(--bp-line);
  margin-bottom: 0.2rem;
}

.instrument .value {
  font-family: var(--bp-font-mono);
  font-size: 0.85rem;
  color: var(--bp-paper);
  white-space: nowrap;
}

.error {
  margin: 0;
  padding: 0.75rem;
  border-top: 1px solid var(--bp-danger);
  color: var(--bp-paper);
  background: var(--bp-danger-ground);
  font-family: var(--bp-font-mono);
  font-size: 0.8rem;
  white-space: pre-wrap;
}

@media (max-width: 860px) {
  .layout {
    grid-template-columns: 1fr;
    grid-template-rows: 1fr 1fr;
  }
}
```

- [ ] **Step 4: Verify the build still compiles**

Run: `npm run typecheck`
Expected: no errors (this task only touches CSS/imports, not TSX logic).

- [ ] **Step 5: Commit**

```bash
git add package.json package-lock.json src/main.tsx src/web/styles.css
git commit -m "feat: add blueprint design tokens and IBM Plex fonts"
```

---

### Task 2: Layout restructure (title bar + instrument row)

**Files:**
- Modify: `src/web/App.tsx`

- [ ] **Step 1: Add the title bar and switch the runtime panel to an instrument row**

In `src/web/App.tsx`, replace the JSX returned from `App()` (everything from `return (` to the matching closing `);`) with:

```tsx
  return (
    <div className="app-shell">
      <header className="title-bar">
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
            <button onClick={parseAndRun}>Validate &amp; Run</button>
            <button onClick={startPlayback} disabled={trace.length === 0}>
              Animate
            </button>
            <button onClick={stepBackward} disabled={trace.length === 0 || traceIndex === 0}>
              Step back
            </button>
            <button onClick={stepForward} disabled={trace.length === 0 || traceIndex >= trace.length - 1}>
              Step forward
            </button>
            <button
              onClick={() => {
                stopPlayback();
                setTraceIndex(0);
              }}
              disabled={trace.length === 0}
            >
              Reset
            </button>
            <button onClick={handleShare} disabled={trace.length === 0}>
              {shareCopied ? "Link copied" : "Share"}
            </button>
          </div>
          {errorText ? <pre className="error">{errorText}</pre> : null}
        </section>

        <section className="viewer-panel">
          <div ref={sceneContainerRef} className={`scene${isRevealing ? " is-revealing" : ""}`} />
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
    </div>
  );
```

This references `stepBackward`, `stepForward`, `handleShare`, `shareCopied`, and `isRevealing`, which don't exist yet — that's expected, they're added in Tasks 3–5. The component won't compile until then; that's fine, this task is a pure JSX-structure change and the remaining tasks complete it.

- [ ] **Step 2: Commit**

```bash
git add src/web/App.tsx
git commit -m "refactor: restructure IDE layout with title bar and instrument row"
```

(This commit intentionally leaves the build red — Tasks 3–5 add the missing handlers/state. If your workflow requires green commits, squash Tasks 2–5 into one commit at the end instead.)

---

### Task 3: Shareable permalinks

**Files:**
- Create: `src/web/permalink.ts`
- Test: `tests/permalink.test.ts`
- Modify: `src/web/App.tsx`

- [ ] **Step 1: Write the failing tests**

Create `tests/permalink.test.ts`:

```typescript
import { describe, expect, it } from "vitest";
import { buildShareUrl, extractSourceFromSearch } from "../src/web/permalink";

describe("permalink", () => {
  it("builds a share URL with the source in the src query param", () => {
    const result = buildShareUrl("https://example.com/y3/", "값은 1이다");
    const url = new URL(result);
    expect(url.origin + url.pathname).toBe("https://example.com/y3/");
    expect(url.searchParams.get("src")).toBe("값은 1이다");
  });

  it("preserves other existing query params", () => {
    const result = buildShareUrl("https://example.com/y3/?theme=dark", "출력은 값이다");
    const url = new URL(result);
    expect(url.searchParams.get("theme")).toBe("dark");
    expect(url.searchParams.get("src")).toBe("출력은 값이다");
  });

  it("extracts source from a query string", () => {
    const search = "?src=%EA%B0%92%EC%9D%80%201%EC%9D%B4%EB%8B%A4";
    expect(extractSourceFromSearch(search)).toBe("값은 1이다");
  });

  it("returns null when no src param is present", () => {
    expect(extractSourceFromSearch("")).toBeNull();
  });
});
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `npm test`
Expected: FAIL — `src/web/permalink.ts` does not exist yet (module not found).

- [ ] **Step 3: Implement `src/web/permalink.ts`**

```typescript
export function buildShareUrl(currentUrl: string, source: string): string {
  const url = new URL(currentUrl);
  url.searchParams.set("src", source);
  return url.toString();
}

export function extractSourceFromSearch(search: string): string | null {
  const params = new URLSearchParams(search);
  return params.get("src");
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `npm test`
Expected: PASS

- [ ] **Step 5: Wire the share button and initial-load decode into `src/web/App.tsx`**

Add the import near the top of `src/web/App.tsx`, alongside the existing `../core` import:

```tsx
import { buildShareUrl, extractSourceFromSearch } from "./permalink";
```

Change the `source` state initializer so a `src` query param overrides the default example. Replace:

```tsx
  const [source, setSource] = useState(DEFAULT_SOURCE);
```

with:

```tsx
  const [source, setSource] = useState(() => extractSourceFromSearch(window.location.search) ?? DEFAULT_SOURCE);
```

Update the Monaco editor's initial `value` (in the `monaco.editor.create` call) from `DEFAULT_SOURCE` to `source`, and remove `source` from that effect's dependency concerns by reading it once at mount time — since the effect already runs only once (`[]` dependency array), just change the literal:

```tsx
    editorRef.current = monaco.editor.create(editorContainerRef.current, {
      value: source,
      language: "plaintext",
      fontSize: 14,
      minimap: { enabled: false },
      automaticLayout: true,
      theme: "vs-dark",
    });
```

Add `shareCopied` state near the other `useState` calls:

```tsx
  const [shareCopied, setShareCopied] = useState(false);
```

Add a `handleShare` function alongside `parseAndRun`/`startPlayback`:

```tsx
  const handleShare = async () => {
    const url = buildShareUrl(window.location.href, source);
    try {
      await navigator.clipboard.writeText(url);
      setShareCopied(true);
      window.setTimeout(() => setShareCopied(false), 2000);
    } catch {
      window.prompt("Copy this link:", url);
    }
  };
```

- [ ] **Step 6: Run tests and typecheck**

Run: `npm test && npm run typecheck`
Expected: PASS, no type errors. (App.tsx will still fail typecheck until Tasks 4–5 add `stepBackward`/`stepForward`/`isRevealing` — that's expected per Task 2's note. If executing tasks in strict order, typecheck stays red until Task 5 lands; skip the App.tsx-wide typecheck gate until then and rely on the isolated `permalink.test.ts` pass for this task's own verification.)

- [ ] **Step 7: Commit**

```bash
git add src/web/permalink.ts tests/permalink.test.ts src/web/App.tsx
git commit -m "feat: add shareable permalinks via src query param"
```

---

### Task 4: In-browser step controls

**Files:**
- Modify: `src/web/App.tsx`

- [ ] **Step 1: Add `stepForward`/`stepBackward` handlers**

In `src/web/App.tsx`, add these functions alongside `startPlayback`:

```tsx
  const stepForward = () => {
    stopPlayback();
    setTraceIndex((prev) => Math.min(prev + 1, trace.length - 1));
  };

  const stepBackward = () => {
    stopPlayback();
    setTraceIndex((prev) => Math.max(prev - 1, 0));
  };
```

These are already referenced by the JSX from Task 2 (`Step back`/`Step forward` buttons), so no further JSX changes are needed here.

- [ ] **Step 2: Run typecheck**

Run: `npm run typecheck`
Expected: `stepForward`/`stepBackward`/`handleShare`/`shareCopied` are now defined; only `isRevealing` (Task 5) remains undefined.

- [ ] **Step 3: Commit**

```bash
git add src/web/App.tsx
git commit -m "feat: add step-forward/step-backward controls to the web IDE"
```

---

### Task 5: 3D scene restyle — wireframe cells, grid floor, dashed trail, run animation

**Files:**
- Modify: `src/web/App.tsx`

- [ ] **Step 1: Restyle `createThreeScene` — cyanotype background and grid floor**

In `src/web/App.tsx`, replace the body of `createThreeScene` (the scene/camera/renderer/lights setup, before `const root = new THREE.Group();`) with:

```typescript
function createThreeScene(canvas: HTMLDivElement) {
  const scene = new THREE.Scene();
  scene.background = new THREE.Color("#0d2b4e");
  scene.fog = new THREE.Fog(0x0d2b4e, 18, 40);

  const camera = new THREE.PerspectiveCamera(70, canvas.clientWidth / canvas.clientHeight, 0.1, 1000);
  camera.position.set(6, 8, 10);
  camera.lookAt(0, 0, 0);

  const renderer = new THREE.WebGLRenderer({ antialias: true });
  renderer.setSize(canvas.clientWidth, canvas.clientHeight);
  canvas.innerHTML = "";
  canvas.appendChild(renderer.domElement);

  const light = new THREE.DirectionalLight(0xeaf4fb, 1.1);
  light.position.set(8, 12, 8);
  scene.add(light);
  scene.add(new THREE.AmbientLight(0x6fb8e0, 0.45));

  const floor = new THREE.GridHelper(40, 40, 0x6fb8e0, 0x2f5578);
  floor.position.y = -3;
  scene.add(floor);

  const root = new THREE.Group();
  scene.add(root);

  const pointerMesh = new THREE.Mesh(
    new THREE.SphereGeometry(0.25, 20, 20),
    new THREE.MeshStandardMaterial({ color: 0xf2a541, emissive: 0xf2a541, emissiveIntensity: 0.4 }),
  );
  scene.add(pointerMesh);

  const trail = new THREE.Group();
  scene.add(trail);
```

Keep the rest of `createThreeScene` (the `animate` loop, `onResize`, and `return { scene, root, trail, pointerMesh, dispose }`) unchanged.

- [ ] **Step 2: Restyle program cells as wireframe boxes**

Replace `drawProgramCells`:

```typescript
function drawProgramCells(group: THREE.Group, program: Program) {
  group.clear();

  const boxGeometry = new THREE.BoxGeometry(0.85, 0.85, 0.85);
  const material = new THREE.MeshBasicMaterial({ color: 0x6fb8e0, wireframe: true, transparent: true, opacity: 0.55 });

  for (const cell of program.cells.values()) {
    const cube = new THREE.Mesh(boxGeometry, material);
    cube.position.set(cell.x * 1.2, -cell.y * 1.2, cell.z * 1.2);
    group.add(cube);
  }
}
```

- [ ] **Step 3: Restyle the trail as a dashed construction line**

Replace `addTrailMarker` with a function that maintains a running line of trail points instead of discrete spheres:

```typescript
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
```

- [ ] **Step 4: Track accumulated trail points and wire the new trail renderer**

In the `App()` component, add a ref to accumulate trail points near the other refs:

```tsx
  const trailPointsRef = useRef<THREE.Vector3[]>([]);
```

In the effect that redraws on `[program]` change, clear the accumulated points alongside the trail:

```tsx
  useEffect(() => {
    if (!sceneRef.current || !program) {
      return;
    }
    drawProgramCells(sceneRef.current.root, program);
    trailPointsRef.current = [];
    sceneRef.current.trail.clear();
  }, [program]);
```

In the effect that reacts to `[currentTrace]`, replace the `addTrailMarker` call with point accumulation and a call to `updateTrailLine`:

```tsx
  useEffect(() => {
    if (!sceneRef.current || !currentTrace) {
      return;
    }

    sceneRef.current.pointerMesh.position.set(
      currentTrace.pos.x * 1.2,
      -currentTrace.pos.y * 1.2,
      currentTrace.pos.z * 1.2,
    );

    trailPointsRef.current.push(
      new THREE.Vector3(currentTrace.pos.x * 1.2, -currentTrace.pos.y * 1.2, currentTrace.pos.z * 1.2),
    );
    if (trailPointsRef.current.length > 60) {
      trailPointsRef.current.shift();
    }
    updateTrailLine(sceneRef.current.trail, trailPointsRef.current);
  }, [currentTrace]);
```

Remove the now-unused `addTrailMarker` function.

- [ ] **Step 5: Add the run-reveal animation trigger**

Add `isRevealing` state near the other `useState` calls:

```tsx
  const [isRevealing, setIsRevealing] = useState(false);
```

In `parseAndRun`, trigger the reveal after a successful parse (inside the `try` block, right after `setTrace(executed.trace);`):

```tsx
      setTrace(executed.trace);
      setIsRevealing(true);
      window.setTimeout(() => setIsRevealing(false), 500);
```

- [ ] **Step 6: Run typecheck and tests**

Run: `npm run typecheck && npm test`
Expected: PASS — all previously-undefined JSX references (`stepBackward`, `stepForward`, `handleShare`, `shareCopied`, `isRevealing`) are now defined, and no test regressions (the core test suite doesn't touch `src/web/`).

- [ ] **Step 7: Commit**

```bash
git add src/web/App.tsx
git commit -m "feat: restyle 3D scene with wireframe cells, grid floor, and dashed trail"
```

---

### Task 6: Manual visual verification

- [ ] **Step 1: Start the dev server**

Run: `npm run dev`
Note the local URL printed (typically `http://localhost:5173`).

- [ ] **Step 2: Open it in a browser and check the golden path**

Load the dev URL, confirm:
- Title bar shows "Y3" wordmark and tagline with no layout overflow
- Editor panel and viewer panel render side by side with sharp corners and the blueprint palette (no leftover slate/cyan colors from the old theme)
- Clicking "Validate & Run" on the default example runs successfully, the instrument row populates, and the scene briefly brightens (reveal animation) then settles
- "Step forward"/"Step back" move the pointer one trace entry at a time and correctly disable at the trace boundaries
- "Share" copies a URL containing `?src=...`; pasting that URL in a new tab loads the same source into the editor
- Resize the window below 860px width and confirm the layout stacks vertically instead of overflowing

- [ ] **Step 3: Fix any visual issues found, then re-run Task 6 Step 2**

If anything looks off (text contrast, overlapping elements, animation jank), fix it directly in `src/web/styles.css` or `src/web/App.tsx` and re-verify. Do not proceed to commit until the golden path above holds.

- [ ] **Step 4: Final commit if fixes were made**

```bash
git add src/web/styles.css src/web/App.tsx
git commit -m "fix: visual polish from manual IDE verification"
```

(Skip this step if Step 3 required no changes.)
