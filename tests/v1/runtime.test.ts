import { describe, expect, it } from "vitest";
import { createInitialState, parseProgram, runProgram, type Program } from "../../src/v1/core";

describe("runtime", () => {
  it("supports push/add/sub/pop and output stack", () => {
    const source = `@layer 0
값은 7이다
값은 2이다
값을 더한다
값은 3이다
값을 뺀다
값은 999이다
값을 버린다
출력은 값이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("6");
  });

  it("supports conditional true branch", () => {
    const source = `@layer 0
값은 1이다
조건이면 위로
아니다 아래로

@layer 1
값은 99이다
출력은 "T"이다

@layer -1
값은 99이다
출력은 "F"이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("T");
  });

  it("supports conditional false + else pair", () => {
    const source = `@layer 0
값은 0이다
조건이면 위로
아니다 아래로

@layer 1
값은 99이다
출력은 "T"이다

@layer -1
값은 99이다
값은 99이다
출력은 "F"이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("F");
  });

  it("supports output char", () => {
    const source = `@layer 0
출력은 "Z"이다`;
    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("Z");
  });

  it("halts on undefined coordinate", () => {
    const source = `@layer 0
값은 1이다
조건이면 위로
출력은 "A"이다

@layer 1
출력은 "B"이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.halted).toBe(true);
    expect(finalState.output).toBe("");
    expect(finalState.stepCount).toBe(2);
  });

  it("halts on bounds exit", () => {
    const source = `@layer 0
출력은 "A"이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.halted).toBe(true);
    expect(finalState.output).toBe("A");
    expect(finalState.stepCount).toBe(1);
  });

  it("halts at step limit", () => {
    const program: Program = {
      cells: new Map([
        [
          "0,0,0",
          {
            x: 0,
            y: 0,
            z: 0,
            instruction: { type: "NOOP" },
            raw: "NOOP",
            sourceLine: 1,
          },
        ],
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

    const initial = createInitialState();
    initial.dx = 0;
    initial.dy = 0;
    initial.dz = 0;

    const finalState = runProgram(program, initial);
    expect(finalState.halted).toBe(true);
    expect(finalState.stepCount).toBe(10000);
  });

  it("supports input instruction via initial input queue", () => {
    const source = `@layer 0
입력은 값이다
출력은 값이다`;

    const state = createInitialState({ input: [42] });
    const finalState = runProgram(parseProgram(source), state);
    expect(finalState.output).toBe("42");
  });

  it("supports relative rotation and portal jump", () => {
    const source = `@layer 0
방향을 오른쪽으로 회전한다
이동은 (0,2,0)로
출력은 "R"이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("R");
  });

  it("supports sparse memory operations", () => {
    const source = `@layer 0
칸 값을 하나 늘린다
칸 값을 하나 늘린다
칸을 오른쪽으로 이동한다
칸 값을 하나 늘린다
칸 값을 가져온다
출력은 값이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("1");
  });

  it("supports memory zero-conditional branch", () => {
    const source = `@layer 0
칸 값이 0이면 위로
아니다 아래로

@layer 1
출력은 "Z"이다

@layer -1
출력은 "N"이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("Z");
  });

  it("supports custom max step option", () => {
    const program: Program = {
      cells: new Map([
        [
          "0,0,0",
          {
            x: 0,
            y: 0,
            z: 0,
            instruction: { type: "NOOP" },
            raw: "NOOP",
            sourceLine: 1,
          },
        ],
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

    const initial = createInitialState();
    initial.dx = 0;
    initial.dy = 0;
    initial.dz = 0;

    const finalState = runProgram(program, initial, { maxSteps: 12 });
    expect(finalState.stepCount).toBe(12);
  });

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

  it("divides negative operands by truncating toward zero, not flooring", () => {
    const source = `@layer 0
값은 0이다
값은 7이다
값을 뺀다
값은 2이다
값을 나눈다
출력은 값이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("-3");
  });

  it("computes modulo of a negative operand following the dividend's sign", () => {
    const source = `@layer 0
값은 0이다
값은 7이다
값을 뺀다
값은 2이다
값의 나머지를 구한다
출력은 값이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("-1");
  });

  it("supports greater-than conditional branch", () => {
    // The two 값은 99이다 lines in each destination layer are padding, not data:
    // 값이 크면 fires at y=2 (after two pushes), so the branch target must also
    // sit at y=2 for the pointer to land on a defined cell instead of halting.
    const source = `@layer 0
값은 9이다
값은 3이다
값이 크면 위로
아니다 아래로

@layer 1
값은 99이다
값은 99이다
출력은 "T"이다

@layer -1
값은 99이다
값은 99이다
출력은 "F"이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("T");
  });

  it("supports greater-than conditional false branch via 아니다", () => {
    // 아니다 sits at y=3 here (one row below 값이 크면), so its branch target
    // needs three padding lines, not two - copying the true-branch test's
    // two-line padding would silently land on an undefined cell instead.
    const source = `@layer 0
값은 3이다
값은 9이다
값이 크면 위로
아니다 아래로

@layer 1
값은 99이다
값은 99이다
값은 99이다
출력은 "T"이다

@layer -1
값은 99이다
값은 99이다
값은 99이다
출력은 "F"이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("F");
  });

  it("supports equal conditional branch", () => {
    const source = `@layer 0
값은 5이다
값은 5이다
값이 같으면 위로
아니다 아래로

@layer 1
값은 99이다
값은 99이다
출력은 "T"이다

@layer -1
값은 99이다
값은 99이다
출력은 "F"이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("T");
  });

  it("supports x-branching now that lanes are authorable", () => {
    // 조건이면 오른쪽으로 sits at y=1 (after the single 값은 1이다 push), and an
    // x-direction branch preserves the pointer's current y-row when it lands -
    // exactly like z-branching does for @layer. So each lane's real output line
    // needs one padding line first to also sit at y=1, or the pointer arrives on
    // an undefined cell and halts silently instead of reaching 출력은.
    const source = `@layer 0
값은 1이다
조건이면 오른쪽으로
아니다 왼쪽으로

@lane 1
값은 99이다
출력은 "R"이다

@lane -1
값은 99이다
출력은 "L"이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("R");
  });

  it("wraps around bounds instead of halting when topology is wrap", () => {
    const source = `@topology wrap
@layer 0
출력은 "A"이다`;

    const finalState = runProgram(parseProgram(source), createInitialState(), { maxSteps: 5 });
    expect(finalState.output).toBe("AAAAA");
    expect(finalState.halted).toBe(true);
    expect(finalState.stepCount).toBe(5);
  });

  it("wraps a multi-cell range, not just the degenerate single-cell case", () => {
    // range=1 (a single cell) makes wrapCoordinate always return `min`, which
    // would still pass even with `value % range` instead of the correct
    // rebased `(value - min) % range` formula. A 3-row range exercises the
    // real modulo math and the min-rebasing it depends on.
    const source = `@topology wrap
@layer 0
출력은 "0"이다
출력은 "1"이다
출력은 "2"이다`;

    const finalState = runProgram(parseProgram(source), createInitialState(), { maxSteps: 7 });
    expect(finalState.output).toBe("0120120");
    expect(finalState.stepCount).toBe(7);
  });

  it("composes @repeat, @lane, and a comparison conditional in one program", () => {
    // @repeat pushes 1 then 2; 값이 크면 pops a=2 (top), b=1 (next) - b>a is
    // 1>2, false, so 아니다 fires and branches 왼쪽으로 onto @lane -1.
    const source = `@layer 0
@repeat 2=값은 {i}이다
값이 크면 오른쪽으로
아니다 왼쪽으로

@lane 1
값은 99이다
값은 99이다
값은 99이다
출력은 "R"이다

@lane -1
값은 99이다
값은 99이다
값은 99이다
출력은 "L"이다`;

    const finalState = runProgram(parseProgram(source));
    expect(finalState.output).toBe("L");
  });
});
