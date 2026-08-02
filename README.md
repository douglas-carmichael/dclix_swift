# DCLixKit

A Swift translation of the Python DCLix shell, reduced to the parts a
VMS-accurate DCL simulator doesn't usually have — and shaped so an existing
simulator can adopt it without touching its own domain model.

The reference host is
[elevatorSystem](https://github.com/douglas-carmichael/elevatorSystem),
which already contains a very accurate OpenVMS DCL engine: 57 verbs, the
EDT screen editor, MAIL, HELP with a real `.HLP` database, MONITOR, a
DECforms `DIAGNOSE` menu, command procedures with symbols and `F$`
lexicals. What it doesn't have is the *system* side of OpenVMS — SYSUAF
and AUTHORIZE, SYSGEN parameters, batch and print queues, accounting,
cluster membership, ACLs — or any of the layered-product language
compilers. DCLix has all of that. This package brings it across.

```
                  host app                  another host app
              ┌──────────────┐             ┌──────────────┐
              │  DCLEngine   │             │  DCLEngine   │   ← untouched
              │ its own verbs│             │ its own verbs│     simulations
              └──────┬───────┘             └──────┬───────┘
                     │  DCLixHost                 │
                     └──────────┬─────────────────┘
                                ▼
                          ┌───────────┐
                          │ DCLixKit  │  SYSMAN · AUTHORIZE · queues
                          │           │  cluster · ACLs · accounting
                          │           │  15 language interpreters
                          └───────────┘
```

## The rule

**DCLixKit never overrides the host.** `DCLix.handle(_:)` returns
`.notHandled` for every verb the engine already implements, so it can only
be reached from the `default:` arm of `execute()` — the place that would
otherwise print `%DCL-W-IVVERB`.

For `SHOW` and `SET` the guarantee is structural: the host declares its own
keyword table through `dclixReservedKeywords(for:)` and DCLixKit declines
every name on it, abbreviations included. A host's accurate VSI displays
— `SHOW CLUSTER`, `SHOW USERS`, `SHOW CONNECTIONS`, `SHOW PROTECTION` —
keep rendering exactly as they do now.

Integration adds no stored property, no `LiveMode` case and no change to
any existing verb in `DCLEngine.swift`. The host's domain simulation is not
involved at any point; this package doesn't import it and can't see it.

Where DCLixKit prints its own reports it follows the standard VSI layouts —
`SHOW CLUSTER` draws the real SYSTEMS / MEMBERS class boxes,
`SHOW USERS` the real `OpenVMS User Processes at …` block — so nothing in
the shell reads like a different product.

## What it adds

### Layered-product languages

| Verb | Type | Language |
|---|---|---|
| `FORTRAN` | `.FOR` | VAX FORTRAN 77 |
| `COBOL` | `.COB` | VAX COBOL (WORKING-STORAGE + PROCEDURE) |
| `BASIC` | `.BAS` | VAX BASIC (line-numbered) |
| `PASCAL` | `.PAS` | VAX Pascal |
| `C` | `.C` | VAX C |
| `CXX` | `.CXX` | VAX C++ (with `cout <<`) |
| `ADA` | `.ADA` | Ada 83/95 tutor |
| `BLISS` | `.B32` | BLISS-32 tutor |
| `PLI` | `.PLI` | PL/I tutor |
| `MUMPS` | `.MPS` | MUMPS (M) |
| `RATFOR` | `.RAT` | RATFOR → FORTRAN preprocessor |
| `CORAL` | `.COR` | CORAL 66 tutor |
| `DIBOL` | `.DBL` | DIBOL with mini-Datacom files |
| `MACRO` | `.MAR` | VAX MACRO-32 assembler |
| `AMACRO` | `.MAR` | Alpha MACRO assembler |

Sources live in the host's existing `.COM` store, so `DIRECTORY`, `TYPE`
and `EDIT` see `HELLO.FOR` beside `STARTUP.COM`:

```
$ EDIT HELLO.FOR
$ FORTRAN HELLO.FOR
%FORTRAN-S-COMPILING, compiling HELLO.FOR
%FORTRAN-S-EXECUTING, executing HELLO.FOR

Hello from VAX FORTRAN
...
%FORTRAN-S-COMPLETED, program completed
```

Every interpreter is sandboxed: `system()`, `popen()`, the `exec` family,
`CALL SYSTEM`, `LIB$SPAWN`, MUMPS `XECUTE` / `OPEN` / `Z*` are refused
before a program starts, expressions go through a recursive-descent parser
with no `eval` anywhere, and a statement budget stops a runaway loop
instead of freezing the terminal.

### System management

| Command | What it does |
|---|---|
| `SYSMAN` | `SYSMAN>` — parameters, startup, queues, cluster-wide `DO` |
| `AUTHORIZE` / `UAF` | SYSUAF accounts, privileges, quotas, identifiers |
| `SYSMGR` | the DECforms front end to all of it |
| `CLUSTERUI` | live cluster membership, votes, quorum, lock manager |
| `SHOW QUEUE` / `SHOW ENTRY` | batch and print queues |
| `SHOW SECURITY` / `SET SECURITY` | UIC protection and ACLs |
| `SET QUEUE` / `SET ENTRY` | start, stop, hold, release |
| `SET PROCESS/PRIVILEGE` | enable and disable privileges |
| `MCR` | the RSX route into AUTHORIZE / SYSMAN / SYSGEN |

`SHOW` and `SET` keywords are offered only where the host has none. Both
apps already own `SHOW CLUSTER`, `SHOW USERS`, `SHOW CONNECTIONS` and
`SHOW PROTECTION`, and those keep rendering the app's own accurate VSI
displays -- DCLixKit refuses to answer them (see **The rule** above).

State persists as JSON beside the host's COM store, shared by every DCL
window and telnet session in the app — a job submitted in one is visible in
another, and an account added through AUTHORIZE is there after a relaunch.

### DECforms panels

Interactive system management is presented the way a VMS-accurate engine
already presents its own full-screen utilities: a 78-column frame in thin box-drawing
glyphs, a reverse-video title bar painted on the interior only, every row
positioned absolutely with CUP so nothing scrolls into scrollback, the
alternate screen buffer entered and left around the form, a type-to-find
field, and the same navigation keys (arrows, PF-keys, DEL, Ctrl/U, Ctrl/Z).

```
┌────────────────────────────────────────────────────────────────────────────┐
│                     SYSTEM MANAGEMENT UTILITIES  V1.2                      │
│                     VSI OpenVMS V9.2-3  -  node VMSSIM                     │
│                      Select an image and press RETURN                      │
├────────────────────────────────────────────────────────────────────────────┤
│                                                                            │
│ ▶ AUTHORIZE        User authorization file -- accounts, privileges, quotas │
│   SYSGEN           System parameters -- SYSGEN values and startup files    │
│   JBC$QUEUE        Batch and print queues -- jobs, entries, queue state    │
│   SHOW_CLUSTER     Cluster -- nodes, votes, quorum, lock manager           │
│   ACCOUNTING       System accounting journal -- process and job records    │
│   SET_SECURITY     Object security -- UIC protection and ACLs              │
│   SHOW_USERS       Interactive users -- sessions across every terminal     │
│                                                                            │
├────────────────────────────────────────────────────────────────────────────┤
│  Arrows select  ·  RETURN runs  ·  Ctrl/Z exits                            │
└────────────────────────────────────────────────────────────────────────────┘
```

### The cluster view is the real cluster

`SHOW CLUSTER` and its DECforms panel are driven by the app's own
transport — the same Bonjour link the host already uses to find other app
instances and headless cluster-daemon nodes. DCLixKit does no networking of
its own; it reshapes what the app already has.

Start a daemon beside the app:

```bash
cd ClusterDaemon && swift run clusterd --nodes 2
```

and its nodes appear as cluster members, with the figures they actually
broadcast on the `stats` message:

```
Node        State    Type       Votes  CPUs  Memory(MB)  Uptime
──────────────────────────────────────────────────────────────────
VMSSIM      MEMBER   FULL       3      12%   44% used      5 08:51:11
SIMPC1      MEMBER   SATELLITE  1      61%   30% used      0 00:03:20
SIMPC2      MEMBER   SATELLITE  1      5%    18% used      0 00:03:20

3 member(s) reported by the peer transport (Bonjour / ClusterDaemon)
```

* Quorum is recomputed as daemons start and stop.
* A peer that goes away becomes `FAILED`, not removed — it rejoins with
  the same identity when the daemon comes back.
* The seeded demo members retire the moment a real peer is seen, so a live
  cluster is never padded with nodes that don't exist.
* Per-node detail shows the peer id, address, CPU, memory, buffered and
  direct I/O rates, lock rate and process count, plus the objects that
  node owns.
* `SHOW CLUSTER/TRAFFIC` and `/LOCKS` aggregate the members' real rates;
  `/CONNECTIONS` reports LAN rather than a CI, because a Bonjour peer is
  genuinely reached over the LAN.

A seven-character daemon label keeps its node number rather than its stem
when it is cut to the six characters SCSNODE allows, so `SIMPCC1` and
`SIMPCC2` become `SIMPC1` and `SIMPC2` instead of colliding into one row.

### Bilingual, throughout

Everything DCLixKit prints exists in English and French: the DECforms
panels, every report and column heading, the HELP bodies, the SYSMAN and
AUTHORIZE help topics, the interpreter compile/run framing, and the
descriptive half of every `%FACILITY-x-IDENT,` message. It follows the
host's `AppLanguage` automatically and re-reads it on every command, so a
runtime switch takes effect on the next line.

The rule is the one a bilingual VMS simulator states in its own string
table: **identifiers never move, prose always does.**

```
$ SHOW QUEUE                          $ SHOW QUEUE
Batch queue SYS$BATCH, idle, on       File de traitement par lots
VMSSIM::                              SYS$BATCH, au repos, sur VMSSIM::

  NIGHTLY   SMITH   1002  Pending       NIGHTLY   SMITH   1002  En attente

$ SET QUEUE NOSUCH$Q/STOP             $ SET QUEUE NOSUCH$Q/STOP
%JBC-W-NOSUCHQUE, no such queue -     %JBC-W-NOSUCHQUE, file inexistante -
NOSUCH$Q                              NOSUCH$Q
```

`%JBC-W-NOSUCHQUE,`, `SYS$BATCH`, `SMITH`, `1002`, `SET QUEUE`, `/STOP`
and the VMS date stamp are byte-identical in both. Only what a human
reads changes — so an operator can still type what they see, and a
command procedure behaves the same in either mode.

A host that wants different wording overrides any single key through its
own string table; keys with no entry use the package's text.

The line-mode `UAF>` and `SYSMAN>` subshells are still there — that is what
a system manager types, and command procedures depend on it.
`AUTHORIZE/INTERFACE=CHARACTER` opens the character-cell utility;
`UAF SHOW SMITH` runs one command and returns.

## Build and try it

No dependencies, Foundation only, builds offline:

```bash
swift build
swift test          # 134 tests, ~2 seconds
swift run dclix-repl
swift run dclix-repl --fr     # or `SET LANGUAGE FR` at the prompt
```

`dclix-repl` is a bare DCL prompt that implements *nothing* itself — every
line goes to `DCLix.handle` — so it doubles as proof the package is
self-contained. It seeds a sample program in five languages:

```
$ FORTRAN HELLO.FOR
$ BASIC HELLO.BAS
$ SHOW CLUSTER
$ SHOW QUEUE
$ SYSMAN
SYSMAN> SHOW MEMORY
SYSMAN> EXIT
```

## Adding it to an app

See [docs/integration.md](docs/integration.md) for what it takes — one
bridge file, two one-line fall-throughs in `DCLEngine.swift`, one branch in
the line discipline, and one `packages:` block in `project.yml`.
`DCLEngine`'s own declarations are unchanged.

In the reference host, `SELFTEST` reports 154/154 verbs passing after
integration — no regression against its pre-integration total.

### HELP

Every added command has a topic in the OpenVMS `.HLP` house style — a
gloss, a `Format:` section, parameters, qualifiers and examples — merged
into the app's existing library so `SHOW` and `SET` keep their own text
and gain subtopics:

```
$ HELP FORTRAN
$ HELP LANGUAGES
$ HELP SHOW QUEUE
$ HELP AUTHORIZE Identifiers
$ HELP SYSMAN DO
```

## Layout

```
Sources/DCLixKit/
  DCLix.swift              the facade a host talks to
  DCLixServices.swift      every subsystem, built once per session
  Core/                    status values, VMS time, command parsing,
                           the safe expression parser, PBKDF2/SHA-256,
                           JSON persistence, text formatting
  Host/                    DCLixHost + machine statistics
  FileSystem/              VMS file specs, version resolution, ACLs
  System/                  UAF, AUTHORIZE, SYSMAN, SYSGEN, queues,
                           accounting, cluster, sessions, privileges
  Forms/                   the DECforms renderer and the panels
  Localization/            the EN/FR string table
  Help/                    the .HLP library and its merge
  Languages/               the fifteen interpreters
  Lexicals/                the F$ functions a host usually lacks
Tests/DCLixKitTests/       134 tests
docs/                      integration guide and the Python→Swift map
```

## Relationship to the Python DCLix

[docs/parity.md](docs/parity.md) maps every Python module to what became of
it, and records the handful of places this translation deliberately behaves
better than the original (a `FOR` loop that shouldn't run at all, a COBOL
`PERFORM` that has to return to its caller, cluster figures that don't
re-randomise between two consecutive `SHOW`s).
