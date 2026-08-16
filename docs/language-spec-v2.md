# Y3 Language Spec v2 (delta from v1)

All v1 grammar remains valid. This document covers only what's new.

## Directives

- `@lane <integer>`: switches the current x coordinate (the "choice" axis).
  Must follow a `@layer` declaration. Resets to `0` on every `@layer` switch.
  Gets its own row counter per (layer, lane) pair, exactly like `@layer` gets
  one per layer.
- `@repeat <count>=<instruction with {i}>`: expands to `count` sequential
  cells, substituting `{i}` with `1..count` in the instruction template.
  `count` must be between 1 and 10000. The template must resolve to valid
  existing instruction grammar after substitution (e.g. `값은 {i}이다`) -
  `@repeat` does not add any new instruction syntax.
- `@topology <halt|wrap>`: sets program-wide boundary behavior. `halt`
  (default) is v1's existing behavior - the pointer halts on leaving bounds.
  `wrap` re-enters the opposite side of the program's bounding box instead.
  **Limitation:** `wrap` re-enters the axis-aligned bounding box over *all*
  cells, not per-lane row/column boundaries. A program with unevenly-sized
  `@lane`s can still halt after a wrap if the wrapped coordinate lands on a
  row that has no cell in the lane it's currently in - wrap prevents leaving
  the overall bounding box, it doesn't guarantee every wrapped position has
  an authored cell underneath it.

## New instructions

### Arithmetic

Operand order matches `뺀다`: the value popped first (stack top) is the
right-hand operand, the value popped second is the left-hand operand.
`값은 6이다 / 값은 3이다 / 값을 나눈다` computes `6 ÷ 3`, not `3 ÷ 6`.

- `값을 곱한다` - multiply
- `값을 나눈다` - integer divide (truncating), throws on division by zero
- `값의 나머지를 구한다` - modulo, throws on modulo by zero

### Comparison branching

- `^값이\s+크면\s+(방향)$` - branches if the second-from-top stack value is
  greater than the top value (both popped)
- `^값이\s+같으면\s+(방향)$` - branches if they're equal (both popped)
- Both pair with `아니다 <방향>` exactly like `조건이면`/`칸 값이 0이면`

## x-axis semantics

x is no longer a vestigial always-zero coordinate - it's the "choice" axis.
`조건이면 오른쪽으로`/`왼쪽으로` (and the equivalent comparison/memory-zero
conditionals) now have somewhere real to go once the branch targets are
authored with `@lane 1` / `@lane -1`.
