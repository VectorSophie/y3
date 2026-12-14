# Contributing

Build, tests and conventions: [docs/development.md](docs/development.md).

- **Changes:** a branch and a pull request against `main`, in small, reviewable commits.
  Keep file moves apart from behaviour changes.
- **The language:** a change in `src/` comes with a test that fails without it, and with
  the specification in `docs/spec/` that describes it. The three engines must still agree
  (`npm test` runs the differential tests).
- **Sentences:** Y3 takes its meaning from Korean grammar, not from translated keywords:
  particles are roles, endings are kinds. A new form says which construction it reads,
  and non-canonical spellings are lint, not errors.
- **The IDE:** display transformations never change an executable coordinate, and the
  desktop never re-implements what the TypeScript core already decides. Check visual
  changes in the running application against `reference/`.
- **Claims:** documentation states what was run or measured, and what was not.

Contributions are under the MIT License.
