# The engine as a library

`engine/native` builds the engine as a shared library (`y3_engine.dll`, `liby3_engine.so`)
with a C interface of seven functions, `y3_engine.h`. The IDE uses it through the Rust
crate `desktop/engine`. What crosses is text: a request and an answer, both JSON, in the
same protocol `y3 serve` speaks over standard input and output.

```c
int   y3_engine_abi(void);
int   y3_engine_start(void);
char *y3_engine_call(const char *request, size_t length, uint64_t ticket, size_t *answer_length);
void  y3_engine_free(char *answer);
void  y3_engine_cancel(uint64_t ticket);
void  y3_engine_stop(void);
```

## The contract

- **One thread owns the engine.** It starts the OCaml runtime and makes every call. A host
  gives it a thread and sends that thread messages, so a window never waits on the runtime
  or its collector, and no other thread has to be registered with it. A call from any other
  thread is refused with an error.
- **Memory.** Requests are copied in and answers copied out with `malloc`. An answer is the
  caller's until `y3_engine_free`. No OCaml value crosses.
- **Faults.** An exception in the engine, a stack overflow or exhausted memory is the answer
  `{"error": …}` to that request; the engine answers the next one. What is wrong with a
  *program* is not a fault: it is in the result, as diagnostics.
- **Cancelling.** Requests carry rising tickets. `y3_engine_cancel(n)`, from any thread,
  gives up on every request up to `n`, running or waiting, which then answer
  `{"cancelled": true}`. The engine looks between steps (of a run, of compiling, of solving),
  and while foreign code runs, by sampling that code's allocations.
- **Determinism.** The same requests give the same answers, whatever ran between; only the
  random part of new identities differs from one session to the next.

## Requests

`{"op": "…", …}`. Those a host needs:

| Request | Answers |
|---|---|
| `workspace.open` `{source, path}` | a handle for an open document, and its state |
| `workspace.text`, `.act` `{action}`, `.undo`, `.redo`, `.rename` | the state after: `source`, `tokens`, `view`, `canUndo`, `canRedo`; or `{refused}` |
| `workspace.check`, `.query` `{line, column}`, `.format` | diagnostics and tokens; hover, definition, references, completion; canonical text. Nothing runs |
| `workspace.close` | |
| `view` `{source, path}` | the view alone, for a document that is not open |

Every `workspace` request may carry the host's current `source`, which the engine takes
first: what is on screen is what is edited. A *view* (`engine/lib/view`) is planes and
cells with their mathematics as TeX, what each execution did, relations through time and
the solver's systems. It has no coordinates of the picture: those are `y3-scene`'s.

## Distribution

On Windows the library needs `libgmp-10.dll` (GMP, LGPL) beside it, as a separate file that
can be replaced; everything else it imports is part of Windows. `desktop/package.ps1` puts
them together with their licences ([development](../development.md#releases)).
