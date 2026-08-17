# Y3 Core Language v2 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship the v2 language-completeness slice of the Y3 dimensional-revision spec — arithmetic/comparison completeness, the `@lane` directive that finally makes x="choice" authorable, `@repeat` for numbered repetition, and `@topology wrap` — without touching the web IDE.

**Architecture:** All changes live in `src/core/` (types → parser → runtime), following the existing strict-regex-per-instruction pattern. No generic N-axis engine is introduced in this plan — x/y/z stay concrete fields, matching the scope note in the design spec (`docs/superpowers/specs/2026-08-14-y3-dimensional-revision-design.md`): the generic axis-table refactor is deferred until a 4th axis (w) actually needs it, per YAGNI.

**Tech Stack:** TypeScript, Vitest.

---

### Task 1: Arithmetic completeness (multiply / divide / modulo)

**Files:**
- Modify: `src/core/types.ts`
- Modify: `src/core/parser.ts`
- Modify: `src/core/runtime.ts`
- Test: `tests/parser.test.ts`, `tests/runtime.test.ts`

- [ ] **Step 1: Write the failing tests**

Append to `tests/runtime.test.ts` inside the `describe("runtime", ...)` block:

```typescript
  it("supports multiply/divide/modulo", () => {
    const source = `@layer 0
값은 6이다
값은 7이다
값을 곱한다
값은 5이다
값을 나눈다
값은 4이다
값의 나머지를 구한다
출력은 값이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("0");
  });

  it("throws on division by zero", () => {
    const source = `@layer 0
값은 5이다
값은 0이다
값을 나눈다`;

    expect(() => runProgram(parseProgram(source))).toThrowError(/division by zero/);
  });

  it("throws on modulo by zero", () => {
    const source = `@layer 0
값은 5이다
값은 0이다
값의 나머지를 구한다`;

    expect(() => runProgram(parseProgram(source))).toThrowError(/modulo by zero/);
  });
```

Append to `tests/parser.test.ts` inside the `describe("parser", ...)` block:

```typescript
  it("parses arithmetic completeness instructions", () => {
    const source = `@layer 0
값을 곱한다
값을 나눈다
값의 나머지를 구한다`;

    const program = parseProgram(source);
    expect(program.cells.size).toBe(3);
  });
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `npm test`
Expected: FAIL — `값을 곱한다` etc. throw `Y3ParseError: unknown sentence for strict grammar`.

- [ ] **Step 3: Add the instruction types**

In `src/core/types.ts`, add to the `Instruction` union (after the `"POP"` variant):

```typescript
  | { type: "MUL" }
  | { type: "DIV" }
  | { type: "MOD" }
```

- [ ] **Step 4: Add parser patterns**

In `src/core/parser.ts`, add near the existing `SUB_PATTERN`/`POP_PATTERN`:

```typescript
const MUL_PATTERN = /^값을\s+곱한다$/;
const DIV_PATTERN = /^값을\s+나눈다$/;
const MOD_PATTERN = /^값의\s+나머지를\s+구한다$/;
```

In `parseInstruction`, immediately after the existing `POP_PATTERN` check block:

```typescript
  if (MUL_PATTERN.test(text)) {
    return { type: "MUL" };
  }

  if (DIV_PATTERN.test(text)) {
    return { type: "DIV" };
  }

  if (MOD_PATTERN.test(text)) {
    return { type: "MOD" };
  }
```

- [ ] **Step 5: Implement runtime execution**

In `src/core/runtime.ts`, add cases to the `switch (cell.instruction.type)` block, immediately after the existing `"SUB"` case:

```typescript
    case "MUL": {
      const a = popOrThrow(nextState.stack);
      const b = popOrThrow(nextState.stack);
      nextState.stack.push(b * a);
      clearConditionFlag();
      break;
    }
    case "DIV": {
      const a = popOrThrow(nextState.stack);
      const b = popOrThrow(nextState.stack);
      if (a === 0) {
        throw new Y3RuntimeError("division by zero");
      }
      nextState.stack.push(Math.trunc(b / a));
      clearConditionFlag();
      break;
    }
    case "MOD": {
      const a = popOrThrow(nextState.stack);
      const b = popOrThrow(nextState.stack);
      if (a === 0) {
        throw new Y3RuntimeError("modulo by zero");
      }
      nextState.stack.push(b % a);
      clearConditionFlag();
      break;
    }
```

- [ ] **Step 6: Run tests to verify they pass**

Run: `npm test`
Expected: PASS (all tests including the 4 new ones)

- [ ] **Step 7: Commit**

```bash
git add src/core/types.ts src/core/parser.ts src/core/runtime.ts tests/parser.test.ts tests/runtime.test.ts
git commit -m "feat: add multiply/divide/modulo instructions"
```

---

### Task 2: Comparison conditionals (greater-than / equal)

**Files:**
- Modify: `src/core/types.ts`
- Modify: `src/core/parser.ts`
- Modify: `src/core/runtime.ts`
- Test: `tests/parser.test.ts`, `tests/runtime.test.ts`

- [ ] **Step 1: Write the failing tests**

Append to `tests/runtime.test.ts`:

```typescript
  it("supports greater-than conditional branch", () => {
    const source = `@layer 0
값은 9이다
값은 3이다
값이 크면 위로
아니다 아래로

@layer 1
출력은 "T"이다

@layer -1
출력은 "F"이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("T");
  });

  it("supports equal conditional branch", () => {
    const source = `@layer 0
값은 5이다
값은 5이다
값이 같으면 위로
아니다 아래로

@layer 1
출력은 "T"이다

@layer -1
출력은 "F"이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("T");
  });
```

Append to `tests/parser.test.ts`:

```typescript
  it("rejects invalid direction for comparison conditionals", () => {
    const source = `@layer 0
값이 크면 대각선으로`;

    expect(() => parseProgram(source)).toThrowError(/invalid direction/);
  });
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `npm test`
Expected: FAIL — `값이 크면 위로` throws `unknown sentence for strict grammar`.

- [ ] **Step 3: Add the instruction types**

In `src/core/types.ts`, add to the `Instruction` union (after `"ELSE"`):

```typescript
  | { type: "COND_GT"; direction: Vec3 }
  | { type: "COND_EQ"; direction: Vec3 }
```

- [ ] **Step 4: Add parser patterns and ELSE-pairing support**

In `src/core/parser.ts`, add near `COND_PATTERN`/`ELSE_PATTERN`:

```typescript
const COND_GT_PATTERN = /^값이\s+크면\s+(위로|아래로|왼쪽으로|오른쪽으로|앞으로|뒤로)$/;
const COND_GT_ANY_PATTERN = /^값이\s+크면\s+(.+)$/;
const COND_EQ_PATTERN = /^값이\s+같으면\s+(위로|아래로|왼쪽으로|오른쪽으로|앞으로|뒤로)$/;
const COND_EQ_ANY_PATTERN = /^값이\s+같으면\s+(.+)$/;
```

In `parseInstruction`, immediately after the existing `elseAnyMatch` block (before the `ROTATE_RIGHT_PATTERN` checks):

```typescript
  const condGtMatch = text.match(COND_GT_PATTERN);
  if (condGtMatch) {
    const directionToken = condGtMatch.at(1);
    if (!directionToken) {
      throw new Y3ParseError(lineNumber, text, "invalid direction for COND_GT");
    }
    return { type: "COND_GT", direction: parseDirectionOrThrow(directionToken, lineNumber, text, "COND_GT") };
  }

  const condGtAnyMatch = text.match(COND_GT_ANY_PATTERN);
  if (condGtAnyMatch) {
    throw new Y3ParseError(
      lineNumber,
      text,
      `invalid direction '${condGtAnyMatch[1]}'. Expected one of: ${VALID_DIRECTIONS.join(", ")}`,
    );
  }

  const condEqMatch = text.match(COND_EQ_PATTERN);
  if (condEqMatch) {
    const directionToken = condEqMatch.at(1);
    if (!directionToken) {
      throw new Y3ParseError(lineNumber, text, "invalid direction for COND_EQ");
    }
    return { type: "COND_EQ", direction: parseDirectionOrThrow(directionToken, lineNumber, text, "COND_EQ") };
  }

  const condEqAnyMatch = text.match(COND_EQ_ANY_PATTERN);
  if (condEqAnyMatch) {
    throw new Y3ParseError(
      lineNumber,
      text,
      `invalid direction '${condEqAnyMatch[1]}'. Expected one of: ${VALID_DIRECTIONS.join(", ")}`,
    );
  }
```

In `parseProgram`, update the ELSE-pairing validation (the block checking `instruction.type === "ELSE"`) to also accept the new conditional types as valid predecessors:

```typescript
    if (instruction.type === "ELSE") {
      const previous = lastInstructionByLayer.get(currentLayer);
      if (
        !previous ||
        (previous.type !== "COND" &&
          previous.type !== "MEMORY_COND_ZERO" &&
          previous.type !== "COND_GT" &&
          previous.type !== "COND_EQ")
      ) {
        throw new Y3ParseError(sourceLine, rawLine, "misplaced 아니다. It must immediately follow 조건이면 in same layer");
      }
    }
```

- [ ] **Step 5: Implement runtime execution**

In `src/core/runtime.ts`, add cases immediately after the existing `"ELSE"` case:

```typescript
    case "COND_GT": {
      const a = popOrThrow(nextState.stack);
      const b = popOrThrow(nextState.stack);
      if (b > a) {
        nextState.dx = cell.instruction.direction.dx;
        nextState.dy = cell.instruction.direction.dy;
        nextState.dz = cell.instruction.direction.dz;
        moveDx = nextState.dx;
        moveDy = nextState.dy;
        moveDz = nextState.dz;
        nextState.lastConditionWasTrue = true;
      } else {
        nextState.lastConditionWasTrue = false;
      }
      break;
    }
    case "COND_EQ": {
      const a = popOrThrow(nextState.stack);
      const b = popOrThrow(nextState.stack);
      if (b === a) {
        nextState.dx = cell.instruction.direction.dx;
        nextState.dy = cell.instruction.direction.dy;
        nextState.dz = cell.instruction.direction.dz;
        moveDx = nextState.dx;
        moveDy = nextState.dy;
        moveDz = nextState.dz;
        nextState.lastConditionWasTrue = true;
      } else {
        nextState.lastConditionWasTrue = false;
      }
      break;
    }
```

- [ ] **Step 6: Run tests to verify they pass**

Run: `npm test`
Expected: PASS

- [ ] **Step 7: Commit**

```bash
git add src/core/types.ts src/core/parser.ts src/core/runtime.ts tests/parser.test.ts tests/runtime.test.ts
git commit -m "feat: add greater-than/equal comparison conditionals"
```

---

### Task 3: `@lane` directive — x becomes authorable (choice axis)

Today every cell is hardcoded to `x: 0` at parse time — `조건이면 오른쪽으로`/`왼쪽으로` turn the pointer but there's never a cell to land on off the `x=0` line. `@lane <n>` is the authoring mechanism: it behaves exactly like `@layer` (switches the "current" coordinate, gets its own row counter) but on the x axis instead of z, scoped inside whichever layer is currently active.

**Files:**
- Modify: `src/core/parser.ts`
- Test: `tests/parser.test.ts`, `tests/runtime.test.ts`

- [ ] **Step 1: Write the failing tests**

Append to `tests/parser.test.ts`:

```typescript
  it("parses @lane to place cells off the x=0 line", () => {
    const source = `@layer 0
값은 1이다

@lane 1
값은 2이다
값은 3이다

@lane -1
값은 4이다`;

    const program = parseProgram(source);
    expect(program.cells.get("0,0,0")?.raw).toBe("값은 1이다");
    expect(program.cells.get("1,0,0")?.raw).toBe("값은 2이다");
    expect(program.cells.get("1,1,0")?.raw).toBe("값은 3이다");
    expect(program.cells.get("-1,0,0")?.raw).toBe("값은 4이다");
  });

  it("rejects @lane before first @layer", () => {
    const source = `@lane 1
값은 1이다`;

    expect(() => parseProgram(source)).toThrowError(/lane declared before first @layer/);
  });

  it("resets lane to 0 on each @layer switch", () => {
    const source = `@layer 0
@lane 1
값은 1이다

@layer 1
값은 2이다`;

    const program = parseProgram(source);
    expect(program.cells.get("1,0,0")?.raw).toBe("값은 1이다");
    expect(program.cells.get("0,0,1")?.raw).toBe("값은 2이다");
  });
```

Append to `tests/runtime.test.ts`:

```typescript
  it("supports x-branching now that lanes are authorable", () => {
    const source = `@layer 0
값은 1이다
조건이면 오른쪽으로
아니다 왼쪽으로

@lane 1
출력은 "R"이다

@lane -1
출력은 "L"이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("R");
  });
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `npm test`
Expected: FAIL — `@lane` is rejected as "unknown directive", and the x-branching test halts with empty output (no cell ever exists off `x=0`).

- [ ] **Step 3: Implement `@lane` in the parser**

In `src/core/parser.ts`, add the pattern near `LAYER_PATTERN`:

```typescript
const LANE_PATTERN = /^@lane\s+(-?\d+)\s*$/;
```

Replace the body of `parseProgram` with the version below (this consolidates cell-row bookkeeping into a `laneKey` helper shared by both `@layer` and `@lane`, and extracts an `appendCell` closure so Task 4's `@repeat` can reuse it):

```typescript
export function parseProgram(source: string): Program {
  const lines = source.split(/\r?\n/);
  const cells = new Map<string, Cell>();
  const macros = new Map<string, string>();
  const layerMetadata = new Map<number, string | null>();

  let currentLayer: number | null = null;
  let currentLane = 0;
  const rowIndexByLane = new Map<string, number>();
  const lastInstructionByLane = new Map<string, Instruction>();

  const laneKey = (layer: number, lane: number): string => `${layer}:${lane}`;

  const appendCell = (instruction: Instruction, raw: string, sourceLine: number, rawLine: string): void => {
    if (currentLayer === null) {
      throw new Y3ParseError(sourceLine, rawLine, "instruction before first @layer declaration");
    }

    const key = laneKey(currentLayer, currentLane);

    if (instruction.type === "ELSE") {
      const previous = lastInstructionByLane.get(key);
      if (
        !previous ||
        (previous.type !== "COND" &&
          previous.type !== "MEMORY_COND_ZERO" &&
          previous.type !== "COND_GT" &&
          previous.type !== "COND_EQ")
      ) {
        throw new Y3ParseError(sourceLine, rawLine, "misplaced 아니다. It must immediately follow 조건이면 in same layer");
      }
    }

    const y = rowIndexByLane.get(key) ?? 0;
    const cell: Cell = {
      x: currentLane,
      y,
      z: currentLayer,
      instruction,
      raw,
      sourceLine,
    };

    const cellKey = keyFor(cell.x, cell.y, cell.z);
    if (cells.has(cellKey)) {
      throw new Y3ParseError(sourceLine, rawLine, `duplicate cell coordinate detected at ${cellKey}`);
    }

    cells.set(cellKey, cell);
    rowIndexByLane.set(key, y + 1);
    lastInstructionByLane.set(key, instruction);
  };

  for (let index = 0; index < lines.length; index += 1) {
    const sourceLine = index + 1;
    const rawLine = lines[index] ?? "";
    const text = rawLine.trim();

    if (text.length === 0) {
      continue;
    }

    if (text.startsWith("@macro")) {
      const macroMatch = text.match(MACRO_PATTERN);
      if (!macroMatch) {
        throw new Y3ParseError(sourceLine, rawLine, "invalid macro format. Expected: @macro <name>=<instruction>");
      }

      const name = macroMatch.at(1);
      const body = macroMatch.at(2);
      if (!name || !body) {
        throw new Y3ParseError(sourceLine, rawLine, "invalid macro format");
      }

      parseInstruction(body.trim(), sourceLine);
      macros.set(name, body.trim());
      continue;
    }

    if (text.startsWith("@layer")) {
      const layerMatch = text.match(LAYER_PATTERN);
      if (!layerMatch) {
        throw new Y3ParseError(sourceLine, rawLine, "invalid layer format. Expected: @layer <integer> [label]");
      }

      const layerToken = layerMatch.at(1);
      if (!layerToken) {
        throw new Y3ParseError(sourceLine, rawLine, "invalid layer number");
      }

      currentLayer = Number(layerToken);
      currentLane = 0;
      const label = layerMatch.at(2) ?? null;
      layerMetadata.set(currentLayer, label);
      lastInstructionByLane.delete(laneKey(currentLayer, currentLane));
      continue;
    }

    if (text.startsWith("@lane")) {
      if (currentLayer === null) {
        throw new Y3ParseError(sourceLine, rawLine, "lane declared before first @layer");
      }

      const laneMatch = text.match(LANE_PATTERN);
      if (!laneMatch) {
        throw new Y3ParseError(sourceLine, rawLine, "invalid lane format. Expected: @lane <integer>");
      }

      const laneToken = laneMatch.at(1);
      if (!laneToken) {
        throw new Y3ParseError(sourceLine, rawLine, "invalid lane number");
      }

      currentLane = Number(laneToken);
      lastInstructionByLane.delete(laneKey(currentLayer, currentLane));
      continue;
    }

    if (currentLayer === null) {
      throw new Y3ParseError(sourceLine, rawLine, "instruction before first @layer declaration");
    }

    let resolvedText = text;
    if (resolvedText.startsWith("@")) {
      const useMatch = resolvedText.match(USE_MACRO_PATTERN);
      if (!useMatch) {
        throw new Y3ParseError(sourceLine, rawLine, "unknown directive. Expected @use <macroName>");
      }
      const macroName = useMatch.at(1);
      if (!macroName) {
        throw new Y3ParseError(sourceLine, rawLine, "invalid macro reference");
      }

      const macroBody = macros.get(macroName);
      if (!macroBody) {
        throw new Y3ParseError(sourceLine, rawLine, `unknown macro '${macroName}'`);
      }
      resolvedText = macroBody;
    }

    const instruction = parseInstruction(resolvedText, sourceLine);
    appendCell(instruction, resolvedText, sourceLine, rawLine);
  }

  if (cells.size === 0) {
    return {
      cells,
      layerMetadata,
      bounds: { minX: 0, maxX: 0, minY: 0, maxY: 0, minZ: 0, maxZ: 0 },
    };
  }

  const positions = [...cells.values()];
  const xs = positions.map((cell) => cell.x);
  const ys = positions.map((cell) => cell.y);
  const zs = positions.map((cell) => cell.z);

  return {
    cells,
    layerMetadata,
    bounds: {
      minX: Math.min(...xs),
      maxX: Math.max(...xs),
      minY: Math.min(...ys),
      maxY: Math.max(...ys),
      minZ: Math.min(...zs),
      maxZ: Math.max(...zs),
    },
  };
}
```

This removes the old `rowIndexByLayer`/`lastInstructionByLayer` maps entirely (superseded by the lane-keyed maps) and the inline cell-construction block (superseded by `appendCell`). Double-check the file no longer references `rowIndexByLayer` or `lastInstructionByLayer` anywhere after this edit.

- [ ] **Step 4: Run tests to verify they pass**

Run: `npm test`
Expected: PASS — including all pre-existing tests (this step is a refactor of `parseProgram`'s internals; no previously-passing test should change behavior since default lane is always `0`).

- [ ] **Step 5: Commit**

```bash
git add src/core/parser.ts tests/parser.test.ts tests/runtime.test.ts
git commit -m "feat: add @lane directive, making x the authorable choice axis"
```

---

### Task 4: `@repeat` numbered-repetition macro

**Files:**
- Modify: `src/core/parser.ts`
- Test: `tests/parser.test.ts`

- [ ] **Step 1: Write the failing tests**

Append to `tests/parser.test.ts`:

```typescript
  it("expands @repeat into N sequential cells with {i} substituted", () => {
    const source = `@layer 0
@repeat 3={i}이다`;

    const program = parseProgram(source);
    expect(program.cells.size).toBe(3);
    expect(program.cells.get("0,0,0")?.raw).toBe("1이다");
    expect(program.cells.get("0,1,0")?.raw).toBe("2이다");
    expect(program.cells.get("0,2,0")?.raw).toBe("3이다");
  });

  it("rejects @repeat with a count outside 1..10000", () => {
    const source = `@layer 0
@repeat 0={i}이다`;

    expect(() => parseProgram(source)).toThrowError(/repeat count must be between 1 and 10000/);
  });

  it("rejects @repeat whose template is not a single valid instruction", () => {
    const source = `@layer 0
@repeat 2=이건 말이 안 된다`;

    expect(() => parseProgram(source)).toThrowError(/unknown sentence for strict grammar/);
  });
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `npm test`
Expected: FAIL — `@repeat` is rejected as "unknown directive".

- [ ] **Step 3: Implement `@repeat` in the parser**

In `src/core/parser.ts`, add the pattern near `MACRO_PATTERN`:

```typescript
const REPEAT_PATTERN = /^@repeat\s+(\d+)\s*=\s*(.+)$/;
```

In `parseProgram`'s main loop, add a branch right after the existing `@macro` block (before the `@layer` check):

```typescript
    if (text.startsWith("@repeat")) {
      const repeatMatch = text.match(REPEAT_PATTERN);
      if (!repeatMatch) {
        throw new Y3ParseError(sourceLine, rawLine, "invalid repeat format. Expected: @repeat <count>=<instruction with {i}>");
      }

      const countToken = repeatMatch.at(1);
      const template = repeatMatch.at(2);
      if (!countToken || !template) {
        throw new Y3ParseError(sourceLine, rawLine, "invalid repeat format");
      }

      const count = Number(countToken);
      if (count < 1 || count > 10000) {
        throw new Y3ParseError(sourceLine, rawLine, "repeat count must be between 1 and 10000");
      }

      for (let i = 1; i <= count; i += 1) {
        const substituted = template.trim().split("{i}").join(String(i));
        const instruction = parseInstruction(substituted, sourceLine);
        appendCell(instruction, substituted, sourceLine, rawLine);
      }
      continue;
    }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `npm test`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add src/core/parser.ts tests/parser.test.ts
git commit -m "feat: add @repeat numbered-repetition macro"
```

---

### Task 5: `@topology wrap` directive

**Files:**
- Modify: `src/core/types.ts`
- Modify: `src/core/parser.ts`
- Modify: `src/core/runtime.ts`
- Test: `tests/parser.test.ts`, `tests/runtime.test.ts`

- [ ] **Step 1: Write the failing tests**

Append to `tests/parser.test.ts`:

```typescript
  it("defaults topology to halt", () => {
    const source = `@layer 0
값은 1이다`;

    const program = parseProgram(source);
    expect(program.topology).toBe("halt");
  });

  it("parses @topology wrap", () => {
    const source = `@topology wrap
@layer 0
값은 1이다`;

    const program = parseProgram(source);
    expect(program.topology).toBe("wrap");
  });

  it("rejects invalid @topology value", () => {
    const source = `@topology sideways
@layer 0
값은 1이다`;

    expect(() => parseProgram(source)).toThrowError(/invalid topology/);
  });
```

Append to `tests/runtime.test.ts`:

```typescript
  it("wraps around bounds instead of halting when topology is wrap", () => {
    const source = `@topology wrap
@layer 0
출력은 "A"이다`;

    const finalState = runProgram(parseProgram(source), createInitialState(), { maxSteps: 5 });
    expect(finalState.output).toBe("AAAAA");
    expect(finalState.halted).toBe(true);
    expect(finalState.stepCount).toBe(5);
  });
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `npm test`
Expected: FAIL — `program.topology` is `undefined`, and `@topology` is rejected as unknown directive.

- [ ] **Step 3: Add the type field**

In `src/core/types.ts`, add `topology` to the `Program` type:

```typescript
export type Program = {
  cells: Map<string, Cell>;
  layerMetadata: Map<number, string | null>;
  topology: "halt" | "wrap";
  bounds: {
    minX: number;
    maxX: number;
    minY: number;
    maxY: number;
    minZ: number;
    maxZ: number;
  };
};
```

- [ ] **Step 4: Implement `@topology` in the parser**

In `src/core/parser.ts`, add the pattern near `LAYER_PATTERN`:

```typescript
const TOPOLOGY_PATTERN = /^@topology\s+(halt|wrap)\s*$/;
```

In `parseProgram`, declare `let topology: "halt" | "wrap" = "halt";` alongside `currentLayer`/`currentLane`, and add a branch in the main loop right after the `@repeat` block:

```typescript
    if (text.startsWith("@topology")) {
      const topologyMatch = text.match(TOPOLOGY_PATTERN);
      if (!topologyMatch) {
        throw new Y3ParseError(sourceLine, rawLine, "invalid topology. Expected: @topology <halt|wrap>");
      }
      topology = topologyMatch.at(1) as "halt" | "wrap";
      continue;
    }
```

Add `topology` to both `return` statements at the end of `parseProgram` (the empty-cells early return and the final return):

```typescript
  if (cells.size === 0) {
    return {
      cells,
      layerMetadata,
      topology,
      bounds: { minX: 0, maxX: 0, minY: 0, maxY: 0, minZ: 0, maxZ: 0 },
    };
  }
```

```typescript
  return {
    cells,
    layerMetadata,
    topology,
    bounds: {
      minX: Math.min(...xs),
      maxX: Math.max(...xs),
      minY: Math.min(...ys),
      maxY: Math.max(...ys),
      minZ: Math.min(...zs),
      maxZ: Math.max(...zs),
    },
  };
```

- [ ] **Step 5: Implement wrap behavior in the runtime**

In `src/core/runtime.ts`, add a helper near the top (after `rotateDown`):

```typescript
function wrapCoordinate(value: number, min: number, max: number): number {
  const range = max - min + 1;
  return min + (((value - min) % range) + range) % range;
}
```

In `step()`, immediately after the block that applies auto-move (`if (shouldAutoMove) { nextState.x += moveDx; ... }`), add:

```typescript
  if (shouldAutoMove && program.topology === "wrap") {
    nextState.x = wrapCoordinate(nextState.x, program.bounds.minX, program.bounds.maxX);
    nextState.y = wrapCoordinate(nextState.y, program.bounds.minY, program.bounds.maxY);
    nextState.z = wrapCoordinate(nextState.z, program.bounds.minZ, program.bounds.maxZ);
  }
```

- [ ] **Step 6: Update existing test fixtures**

The two hand-built `Program` fixtures in `tests/runtime.test.ts` ("halts at step limit" and "supports custom max step option") construct `Program` object literals directly and must now include `topology: "halt"` to satisfy the type. Add `topology: "halt",` to both fixtures, e.g.:

```typescript
    const program: Program = {
      cells: new Map([
        /* ... unchanged ... */
      ]),
      layerMetadata: new Map([[0, null]]),
      topology: "halt",
      bounds: {
        minX: 0,
        maxX: 0,
        minY: 0,
        maxY: 0,
        minZ: 0,
        maxZ: 0,
      },
    };
```

- [ ] **Step 7: Run tests to verify they pass**

Run: `npm test`
Expected: PASS. Also run `npm run typecheck` to confirm no type errors from the `Program` shape change.

- [ ] **Step 8: Commit**

```bash
git add src/core/types.ts src/core/parser.ts src/core/runtime.ts tests/parser.test.ts tests/runtime.test.ts
git commit -m "feat: add @topology wrap directive for toroidal bounds"
```

---

### Task 6: Update documentation

**Files:**
- Create: `docs/language-spec-v2.md`
- Modify: `README.md`
- Modify: `docs/roadmap.md`

- [ ] **Step 1: Write the v2 spec delta doc**

Create `docs/language-spec-v2.md`:

```markdown
# Y3 Language Spec v2 (delta from v1)

All v1 grammar remains valid. This document covers only what's new.

## Directives

- `@lane <integer>`: switches the current x coordinate (the "choice" axis).
  Must follow a `@layer` declaration. Resets to `0` on every `@layer` switch.
  Gets its own row counter per (layer, lane) pair, exactly like `@layer` gets
  one per layer.
- `@repeat <count>=<instruction with {i}>`: expands to `count` sequential
  cells, substituting `{i}` with `1..count` in the instruction template.
  `count` must be between 1 and 10000.
- `@topology <halt|wrap>`: sets program-wide boundary behavior. `halt`
  (default) is v1's existing behavior — the pointer halts on leaving bounds.
  `wrap` re-enters the opposite side of the program's bounding box instead.

## New instructions

### Arithmetic

- `값을 곱한다` — multiply
- `값을 나눈다` — integer divide (truncating), throws on division by zero
- `값의 나머지를 구한다` — modulo, throws on modulo by zero

### Comparison branching

- `^값이\s+크면\s+(방향)$` — branches if the second-from-top stack value is
  greater than the top value (both popped)
- `^값이\s+같으면\s+(방향)$` — branches if they're equal (both popped)
- Both pair with `아니다 <방향>` exactly like `조건이면`/`칸 값이 0이면`

## x-axis semantics

x is no longer a vestigial always-zero coordinate — it's the "choice" axis.
`조건이면 오른쪽으로`/`왼쪽으로` (and the equivalent comparison/memory-zero
conditionals) now have somewhere real to go once the branch targets are
authored with `@lane 1` / `@lane -1`.
```

- [ ] **Step 2: Update README's documentation list**

In `README.md`, find the `## Documentation` section listing `docs/architecture.md`, `docs/language-spec-v0.md`, etc., and add:

```markdown
- `docs/language-spec-v2.md`
```

- [ ] **Step 3: Update the roadmap**

In `docs/roadmap.md`, move the delivered v2 items from "roadmap hints" into a new "Delivered in v2" section. Replace the file contents with:

```markdown
# Roadmap (Post-v1)

Delivered in v1:

1. Strict macro-like forms (`@macro`, `@use`)
2. Semantic layer labels (`@layer N [label]`)
3. Richer direction/composition rules (relative rotations + portal)
4. Turing-completeness oriented sparse memory model (`칸` instructions)

Delivered in v2:

1. Arithmetic completeness (`곱한다`/`나눈다`/`나머지를 구한다`)
2. Comparison conditionals (`값이 크면`/`값이 같으면`)
3. `@lane` — x becomes the authorable "choice" axis
4. `@repeat` — numbered-repetition macro
5. `@topology wrap` — toroidal bounds as an alternative to halt-at-bounds

The following remain roadmap hints (see
`docs/superpowers/specs/2026-08-14-y3-dimensional-revision-design.md` for the
fuller design):

1. Generic N-axis engine (deferred until a w-axis or further axis is
   actually implemented — v2 kept x/y/z concrete per YAGNI)
2. w-axis (time) — record/replay rewind
3. Possibility lanes (`가능성을 만든다`/`측정한다`) — fork/measure with
   copy-on-write, lockstep scheduling
4. Extended visualization grammar (semantic color channels)

## Non-goals retained

- no NLP parsing
- no flexible grammar/synonyms
- no horizontal inference without explicit syntax
- no indentation semantics
- no multi-stack machine
- no AI integration
- no optimizer passes
```

- [ ] **Step 4: Commit**

```bash
git add docs/language-spec-v2.md README.md docs/roadmap.md
git commit -m "docs: document v2 language additions"
```

---

### Final verification

- [ ] Run `npm test` — all tests pass
- [ ] Run `npm run typecheck` — no type errors
- [ ] Run `npm run validate -- examples/minimal.y3` and `npm run validate -- examples/branch-true.y3` — pre-existing examples still parse (confirms v1 backward compatibility)
