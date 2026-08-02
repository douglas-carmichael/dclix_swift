# Python DCLix → Swift DCLixKit

What became of each module of the Python DCLix shell, and why.

The selection rule throughout: **translate what a VMS-accurate DCL engine
lacks; skip what it already does better.** Those
engines have 57 verbs, a screen-mode EDT, MAIL with a persisted inbox, a
parsed `.HLP` help database, MONITOR, DECforms diagnostics, and command
procedures with symbols and lexicals. Re-implementing any of that from the
Python would have been a downgrade.

## Translated

| Python | Swift | Notes |
|---|---|---|
| `security/security.py` → `SafeExpressionParser` | `Core/SafeExpression.swift` | Recursive-descent, no `eval`. Extended with strings, comparisons, boolean and `.EQ.`-style operators, and a function table, so one evaluator serves all fifteen languages. |
| `uaf.py` | `System/UAF.swift` | All four privilege vectors, the ten PQL quotas, the eight audit flags, rate limiting, inactivity auto-disable, password policy. |
| `commands/authorize_utility.py` | `System/Authorize.swift` | Full `UAF>` verb set; the record display is laid out like the real utility rather than as a flat list. |
| `commands/sysman_utility.py` | `System/Sysman.swift` + `System/Sysgen.swift` | Adds the `PARAMETERS` / `STARTUP` / `IO` grouped verbs and `SET ENVIRONMENT` that real SYSMAN has. Twenty SYSGEN parameters with ranges, not six values. |
| `system/queue_manager.py` | `System/QueueManager.swift` | Queues become real objects, so `INITIALIZE/QUEUE`, `START/QUEUE` and `STOP/QUEUE` do something. Adds job claiming and completion for a host batch executor. |
| `system/accounting.py` | `System/Accounting.swift` | JSON-lines journal, brief and `/FULL` reports, `/SUMMARY=USER`. |
| `commands/cluster_manager.py` | `System/ClusterManager.swift` | Nodes, votes, quorum, the distributed lock manager, interconnect and traffic reports, an event log. `refreshFromPeers()` reconciles against the host's live peer list. |
| `filesystem/acl_manager.py` | `FileSystem/ACLManager.swift` | `ProtectionMask`, `ACLEntry`, and the real VMS access-check order (ACL first, then SYSTEM/OWNER/GROUP/WORLD, with BYPASS / READALL / SYSPRV short-circuits). |
| `filesystem/vfs.py` (`VMSFileSpec`, version resolution) | `FileSystem/VMSFileSpec.swift`, `FileSystem/DCLixFileSystem.swift` | Spec parsing, wildcards, version resolution and PURGE, layered over whatever flat store the host provides. |
| `session_tracker.py` | `System/SessionTracker.swift` | Cross-process `SHOW USERS`, with stale-session reaping. |
| `commands/lexical_functions.py` | `Lexicals/LexicalFunctions.swift` | Extended well past the Python's twelve: `F$PARSE`, `F$CVTIME`, `F$GETJPI`, `F$GETSYI`, `F$GETDVI`, `F$FILE_ATTRIBUTES`, `F$PRIVILEGE`, `F$SETPRV`, `F$FAO`, `F$MESSAGE`, `F$IDENTIFIER`, `F$CVSI`… Declines every name the host already answers. |
| `commands/language_commands.py` | `Languages/LanguageInterpreter.swift` | The catalogue, the `%LANG-S-COMPILING/EXECUTING/COMPLETED` frame, and the shared security screen. |
| `languages/basic_interpreter.py` | `Languages/BasicInterpreter.swift` | |
| `languages/fortran_interpreter.py` | `Languages/FortranInterpreter.swift` | |
| `languages/cobol_interpreter.py` | `Languages/CobolInterpreter.swift` | |
| `languages/pascal_interpreter.py` | `Languages/PascalInterpreter.swift` | Parses once into a statement tree instead of re-scanning a line array per iteration, so multi-line and multi-statement bodies work. |
| `languages/c_interpreter.py` | `Languages/CInterpreter.swift` | Lexer, parser, AST, functions, recursion, full `printf` conversions. |
| `languages/cpp_interpreter.py` | `Languages/CInterpreter.swift` (`CPlusPlusInterpreter`) | Shares the C core; rewrites `cout <<` chains into `printf`. |
| `languages/{ada,pl1,coral66,bliss}_interpreter.py` | `Languages/StructuredTutor*.swift`, `Languages/AlgolFamilyInterpreters.swift` | The four Python files are near-copies with keywords substituted; one engine plus four `StructuredDialect` tables replaces ~3,700 lines with ~900 and the same accepted syntax. |
| `languages/mumps_interpreter.py` | `Languages/MumpsInterpreter.swift` | Strict left-to-right evaluation (MUMPS has no operator precedence), dotted blocks, `^GLOBAL` trees, the `$`-intrinsic set. |
| `languages/ratfor_interpreter.py` | `Languages/RatforInterpreter.swift` | Translates to FORTRAN and runs it through `FortranInterpreter`, as the real preprocessor does. |
| `languages/dibol_interpreter.py` | `Languages/DibolInterpreter.swift` | RECORD/PROC divisions, fixed-width `A`/`D`/`L` fields, the mini-Datacom channel verbs over pipe-separated files. |
| `languages/macro_asm_common.py` | `Languages/MacroAssembler.swift` | |
| `languages/macro32_interpreter.py` | `Languages/MacroAssembler.swift` (`Macro32Interpreter`) | |
| `languages/alpha_macro_interpreter.py` | `Languages/MacroAssembler.swift` (`AlphaMacroInterpreter`) | |

## Deliberately not translated

| Python | Why |
|---|---|
| `dcl_parser.py`, `dcl_interface.py`, `dcl_script_engine.py`, `dcl_abbrev.py` | The host's `DCLEngine` **is** the DCL parser, dispatcher and procedure interpreter, and a more accurate one. Replacing it would undo the thing the package exists to preserve. |
| `commands/file_commands.py`, `system_commands.py`, `additional_commands.py`, `process_commands.py`, `device_commands.py`, `network_commands.py`, `user_commands.py`, `script_execution.py` | Verb-by-verb duplicates of what the engines already implement (`DIRECTORY`, `COPY`, `TYPE`, `MOUNT`, `SHOW`, `SET`, `SUBMIT`, `@file`, …). |
| `editors/*`, `commands/{editor_commands,simple_editor}.py` | The reference host ships a screen-mode EDT with keypad handling — well beyond the Python line editor. |
| `system/mail_manager.py` | The reference host has MAIL with a persisted inbox, a compose state machine and in-universe OPCOM notices. |
| `commands/cluster_ui.py` | Replaced by the DECforms `ClusterForm`, which matches the host's UI. |
| `login_handler.py`, `shell.py`, `dclix.py`, `shell_paths.py`, `system/paths.py` | Process-level plumbing for a standalone Python shell. The host app owns the session. |
| `system/state.py` | Its job (logical-name tables, symbols) belongs to the host; `DCLixHost` reads them instead of keeping a second copy. |
| `apply_standalone_patches.py`, `sync-from-server.sh` | Build tooling for the Python tree. |
| `commands/system_*/` data files | Sample `.COM` procedures and `.DAT` files; the apps seed their own. |

## Where this behaves better than the Python

Each of these is covered by a test.

| | Python | DCLixKit |
|---|---|---|
| `FOR I = 5 TO 1` in BASIC | runs the body once | doesn't run it (`testBasicEmptyForLoopDoesNotExecute`) |
| FORTRAN block `IF … ELSE … ENDIF` | falls through the ELSE arm | takes it (`testFortranElseArmIsTaken`) |
| COBOL `PERFORM para` | breaks out of the calling paragraph, so a mainline that performs three paragraphs runs only the first | returns to the caller (`testCobolPerformReturnsToTheCaller`) |
| COBOL `PERFORM … UNTIL/VARYING` | a stub that `break`s immediately | executes (`testCobolWorkingStorageAndPerform`) |
| Rights-identifier values | `hash(name)`, which Python salts per interpreter run — the value changes between sessions | a stable digest (`testIdentifierValueIsStableAcrossRuns`) |
| Remote cluster-node CPU / memory | `random` on every call, so two consecutive `SHOW CLUSTER`s disagree | real figures from the peers' own `stats` broadcast when a ClusterDaemon is running; otherwise derived from the node name and stable per minute (`ClusterPeerTests`, `testClusterReportsAreStable`) |
| Cluster membership | a fixed list seeded on first run | reconciled against the host's live Bonjour / ClusterDaemon transport on every query -- peers join, fail and rejoin, and quorum follows (`ClusterPeerTests`) |
| Password storage | bcrypt, plus a legacy bare-SHA-256 path | PBKDF2-HMAC-SHA-256 in pure Swift (no dependency), constant-time verify, legacy hashes still verified and upgraded on next login |
| A runaway program | relies on the operator pressing Ctrl-C, which a GUI terminal can't offer | a statement budget aborts with `%LANG-F-EXQUOTA` (`testRunawayLoopHitsTheStatementBudget`) |
| `SYSMAN` / `AUTHORIZE` | blocking `while True: input()` loops | inverted into `handle(line:)`, so they work inside an async GUI shell, and dry-run cleanly under SELFTEST |
| Language | English only | fully bilingual EN/FR -- reports, panels, HELP and the descriptive half of every message, with identifiers held language-neutral (`LocalizationTests`) |
| BASIC `PRINT "x"; N` | prints `x1` | prints `x 1 ` — VAX BASIC's signed numeric field |

## Notes on fidelity

- **Message text.** `%FACILITY-S-IDENT, text` strings follow the Python
  where it had one and OpenVMS where it didn't, so procedures that test
  `$STATUS` see plausible values. `DCLixStatus` derives a stable condition
  value from the facility/identifier pair with authentic severity bits.
- **Date format.** Everything goes through `VMSTime`, so `17-JUL-2025
  09:14:03.42` is byte-identical across every utility. The Python scatters
  `strftime` calls that don't always agree.
- **Persistence.** The Python writes `syduaf.dat`, `queues.json`,
  `cluster_state.json`, `active_sessions.json`, `accounting.jsonl`.
  DCLixKit writes the same shapes under different names
  (`SYSUAF.JSON`, `QUEUES.JSON`, …) because the field sets are typed rather
  than free-form dicts — close enough to read either by hand, not a
  drop-in swap.
- **Sandboxing.** The Python's `SecurityManager` guards a real Linux
  filesystem. There is nothing equivalent to guard here: DCLixKit reaches
  the disk only through `DCLixHost`, which a host backs with its own
  Application Support directory. What survived is the part that still
  matters — the per-language security screen and the no-`eval` rule.
