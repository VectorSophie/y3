# Security

Please report vulnerabilities privately, through GitHub's "Report a vulnerability" (the
Security tab of this repository), not in public issues. Include the commit, the
platform, the program and the steps to reproduce.

What a Y3 program can reach: the host's capabilities (stdout, stdin, files, clock and
foreign libraries), each of which a host can deny. Foreign libraries are WebAssembly
modules instantiated with no imports, loaded only from inside the project, and pinned
by hash in bytecode. Replay logs detect corruption but are not signed: they give
deterministic replay, not authentication. The details are in
[the systems boundary](docs/spec/systems-boundary.md).

The IDE loads the engine as a library, from its own folder, and runs the open program when
it changes. Neither opens a network port. `y3 lock` runs `git` to fetch what a manifest
names; nothing else does.
