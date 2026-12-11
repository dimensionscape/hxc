# hxc's memory against Haxe's: where it goes, and what is left to do

Measured 2026-12-10 on one HaxeUI and Heaps test program compiled for HashLink (`--hl`, `--debug`, about
2,200 classes, a 4.3 MB `.hl`). All numbers are one build, compile only.

## The three compilers

| | Peak working set | Peak committed | What it holds |
| --- | --- | --- | --- |
| Haxe 4.3.7 | 0.50 GB | 0.54 GB | OCaml major heap peaks at 534 MB (`OCAMLRUNPARAM=v=0x400`), garbage included |
| hxc on .NET | 1.16–1.20 GB | 1.4–1.7 GB | 553 MB live at its peak |
| hxc native (hxcpp) | 1.7–1.9 GB | 1.7–1.9 GB | 1,007 MB of Immix lines in use at its peak, 1.5 GB of blocks |

So there are two separate factors of about two:

1. **hxc holds more live data than Haxe.** On .NET, where the collector reports bytes, 553 MB against a
   Haxe heap that tops out at 534 MB with its garbage.
2. **Each runtime needs about twice the live data.** .NET's server collector keeps the working set at 2.1
   times the live bytes. hxcpp is worse twice over: its objects are larger and its heap is counted in
   128-byte lines (797 MB of lines for what is 446 MB of objects on .NET), and it then grows the heap to
   twice the lines in use.

## hxc's live heap by phase

After a forced collection at each point (`HXC_DBG_MEM=1`). .NET: live bytes. Native: lines in use / blocks.

| Point | .NET | Native |
| --- | --- | --- |
| parsed (the main module and what it imports) | 66 MB | 107 / 149 MB |
| typed (`filters:start`) | 446 MB | 797 / 1,120 MB |
| filters done (`destruction:done`) | 481 MB | 824 / 1,553 MB |
| HL types and functions built (`hl:types`) | 553 MB | 1,007 / 1,558 MB |
| `.hl` written | 484 MB | 997 / 1,531 MB |

Typing is 80% of it. The filters add 35 MB and the HL generator 70 MB (.NET) or 180 MB (native).

## What the typed heap is made of

From a heap dump of the .NET host at `filters:start` (the dump tool stops at 10 M objects, so 418 MB of
the 446 MB is in it):

| | MB | Objects |
| --- | --- | --- |
| Typed expressions (`TExpr`, `TExprExpr`, `TFieldAccess`, `TVar`, `TConstant`, `TFunc`) | 103 | 2.34 M |
| Haxe arrays: the `Array` objects 52, their stores 43 | 95 | 1.08 M arrays |
| Anonymous structures: the objects 23, their four slot arrays each about 42 | 65 | 0.33 M |
| Parsed syntax (`hxc.ast.*` without positions) | 52 | 1.48 M |
| Positions | 25 | 0.77 M |
| Types, fields, modules | 23 | 0.49 M |
| Strings | 17 | 0.11 M |
| Macro interpreter | 18 | 0.46 M |

Three things in it have no counterpart in Haxe:

- **The parsed syntax stays.** Haxe drops a field's parsed body once it is typed. In hxc every parsed
  declaration is reachable after typing, with the arrays, anonymous structures and positions that hang
  from it: 148 MB of the 362 MB the dump reaches. Dropping all of it at the end of typing was measured
  first, with a switch that is gone again (`HXC_DBG_DROPSYNTAX`): live 446 → 324 MB at the end of typing
  and 553 → 420 MB at the peak on .NET; on native 797 → 646 MB of lines, 1,558 → 1,304 MB of blocks, and
  the peak working set 1,884 → 1,686 MB. The `.hl` was the same file. A class now releases its own
  declaration when it is done: see "Done: the parsed syntax is released" below.
- **Empty arrays.** 536,000 of the 935,000 arrays are empty: 39 MB on .NET (72 bytes each), about
  20 MB of objects on hxcpp. An OCaml `[]` is free. The owners, largest first: `TClassField`
  (`overloads`, `params`, `meta`: 85,000), a type path's `tparams` and `tpackage` (70,000), `TVar.meta`
  (49,000), `FInstance`'s type parameters (28,000), a parsed field's `cffMeta` and `cffAccess` (25,000),
  `TDef` (25,000).
- **Anonymous structures.** 333,000 of them. On .NET each is a `DynamicObject` (64 bytes) with four
  arrays, about 195 bytes for two fields; on hxcpp 24 bytes plus 40 per field. An OCaml record is 8 bytes
  plus 8 per field. Most are parsed syntax (`PlacedName`, `TypePath`, `FunctionArg`, `Func`, `EVar`,
  `TypeHint`, `PlacedAccess`) and so go with the first item; the rest are `TFunc` arguments, switch cases,
  metadata entries and the HL generator's records.

Not different from Haxe, though it looks it: a typed `switch` keeps its parsed expression in `@:ast`
(Haxe does too), and RenameVars gives every local a `:realPath` entry (Haxe does too; in hxc it is five
objects a variable).

## What keeps the parsed syntax

Found by cutting references in the dump's object graph and counting what stays reachable. Four holders
keep the same declarations, so removing any one frees nothing:

| Holder | Kept through it once the others are cut |
| --- | --- |
| `Context.declOfType` (type path → declaration) | the index everything else derives from |
| `Context.fieldDeclCache` (typed field → parsed field) | a cache over `declOfType` |
| `TClassField.nameOrigin` (the parsed field as the identity of its name string) | every field's parsed body |
| `Context.classSlots` (finished build slots, each with its class's declaration) | 64 MB of 99 MB on a Heaps-only program |

With all four cut, 115 MB of the 148 MB goes. What is left is the `@:ast` switches (as in Haxe), the
source text cache and metadata.

## What was changed

- `Ast.fieldNameOrigin` returns a marker the parsed field makes on first use, not the field. The origin
  is only an identity (hl2c's type digest shares name strings by it), so a typed field no longer holds
  its parsed body through it.
- A finished `ClassSlot` drops its declaration. Finished slots stay in `Context.classSlots` until the
  next flush, which for a class loaded during body typing never comes.
- The HL generator's per-line debug position is a class (`HlDebugPos`), not an anonymous structure: the
  generator's own growth on .NET 69 → 58 MB, 6 MB of lines on native. Same `.hl`.
- `HXC_DBG_MEM` reports on the .NET host too (live bytes), with probes after parsing, after declaration
  resolution and through the HL generator. `HXC_DBG_PAUSE=<probe>` with `HXC_DBG_PAUSE_FILE` stops the
  compiler at a probe so a heap dump can be taken (`dotnet-gcdump collect -p <pid>`).
  `HXC_DBG_HEAPCENSUS_OWNERS` makes the reflective census count arrays by length and owner, and
  anonymous structures by their field names.
- `tools/dotnet-host/README.md` documents the .NET collector settings that trade time for memory:
  0.90 GB working set and 0.89 GB committed, from 1.16 and 1.64, for 13% more time.

The first two freed nothing on their own: `declOfType` and `fieldDeclCache` still held everything. The
release below is what makes them count.

## What was tried and left

- **.NET collector settings as a default.** `GCgen0MaxBudget`, `GCgen0size`, `GCgen1size`,
  `GCDTargetTCP` and `GCConserveMemory=7` change nothing while the collector picks its own heap count.
  A fixed heap count with a budget does (see the README), at 13–28% more time, so it stays opt-in.
  A hard limit (`GCHeapHardLimit`) of 768 MB runs out of memory in the HL generator.
- **hxcpp free-space target.** `HXC_DBG_GC=50` (free space half the heap, not all of it): peak 1.77–1.87
  → 1.63–1.68 GB for 4% more time; 30 is no better than 50. A smaller `HXCPP_MINIMUM_FREE_SPACE` alone
  changes nothing. The floor is the lines in use at the peak, about 1.0 GB, plus what is outside the
  blocks.

## Done: the parsed syntax is released

2026-12-11. A class lets its parsed declaration go during typing, once it is built and the last of its
bodies has typed (`TypeFields.releaseSyntax`). Outputs are byte-identical; what it is worth is in the
table at the end of this section.

**The accessors.** `Context.declOfType` and `Context.fieldDeclCache` are private (`decls`,
`fieldDecls`). Readers go through `declOf` / `declGet`, which take the reader's name; writers through
`declSet`; the per-field cache through `fieldDeclHit` / `fieldDeclSet`; the release through `declPeek`
and `declRelease`.

**The late readers.** `HXC_DBG_DECLREADS=<directory>` records every read made after the typing phase
(the filters' first stage mark): reader, hit or miss, phase, host or macro world and, on the .NET host,
the call stack. Over hxc's own cases, the conformance suite (2,447 cases, every target), the .NET
generator's cases, the HashLink cases, Haxe's unit suite for JS and HL and two Heaps programs, the list
is short:

| Reader | Called from | What it needed |
| --- | --- | --- |
| `TypeFields.forceClassFields` | the Exceptions filter (the modules of `haxe.Exception` and the target's wildcard types), `EvalMain.addTypes` (`Array`, for `--interp`), the interpreter's class initialisation in an `onGenerate` or `onAfterGenerate` macro | to type the bodies that are not typed yet: none, for a class that released |
| `TypeFields.findFieldDecl`, from `forceFieldBody` | `InlineConstructors`, on the constructor of a generic instance | nothing: such a class never had a declaration (a miss before and after) |

The filters' abstract-cast check, `ImportCheck`, the .NET generator (`CsLift`) and the `onGenerate`
macros of these suites type from typed expressions and ask for no declaration.

**What a released class keeps instead of the declaration.**

- `TClass.hxcDeclFields`: how many fields the declaration had (-1 while it is kept), which is all
  `declaredFieldShape` reads, and the mark every reader below tests first.
- `TClassField.hxcSyntaxBody`: the field's declaration had a body or a value, for
  `fieldHasSyntaxBody` (an abstract's body-less `@:op` function is told apart by it).
- `findFieldDecl`, `forceClassFields` and `installModuleFieldsInner` answer for a released class
  without a read: there is no body left to type and nothing left to install.

**When a class releases.** Its bodies are queued by `finalizeClass`; the last entry of that queue
(`pushRemainingBodies`) asks for the release. `TClass.hxcOpenBodies` counts the class's bodies being
typed at that moment (a flush from inside a body runs the queue), and the release waits for the last
of them to close. It then goes ahead only if

- the class is built, with no build macro pending, no fields deferred to one and no canceled build,
- it is not generic (`KGeneric`, `@:generic`) and has no `@:genericBuild`,
- its declaration did not fail to resolve,
- it is not a `@:structInit` class still without its constructor (the constructor is made from the
  declared default values),
- every field whose declaration has a body is typed, or is one that is never typed here: a macro in
  the host, a method of an extern that is not inline, an abstract method, an interface's.

An abstract's declaration goes with its implementation class's. Enum and typedef declarations, and
the classes the list above excludes, are kept: on the two programs measured that is 7 and 8 classes,
all generic. `HXC_DBG_SYNTAXKEPT=1` prints each class that asked and was kept, and why.

**Where nothing is released.** In the wait server (`TypeFields.keepSyntax`, set when the server takes
its first request, and `ServerCache.enabled`): its next compilation types from the declarations it
kept. For a display request. With `HXC_DBG_KEEPSYNTAX=1`.

**The check.** With `HXC_DBG_DECLREADS` set, a read or a write of a released declaration prints the
type, the reader and the stack and ends the compile with exit code 97. Without it such a reader finds
no declaration, as for a synthetic type, so a new reader of declarations has to be run under the
variable once. Every suite above ran under it with no such read.

**Numbers.** One build each, compile only, to HashLink; live heap from `HXC_DBG_MEM=1` (.NET: live
bytes; native: Immix lines in use), peaks from two runs without the probes, pinned to the big cores.

| | Heaps only, before | after | HaxeUI on Heaps, `--debug`, before | after |
| --- | --- | --- | --- | --- |
| .NET live at `filters:start` | 280 MB | 207 MB | 437 MB | 321 MB |
| .NET live at `destruction:done` | 305 MB | 224 MB | 471 MB | 344 MB |
| .NET live at `hl:types` | 347 MB | 266 MB | 531 MB | 404 MB |
| .NET peak working set | 732–748 MB | 650–654 MB | 1,138–1,165 MB | 966–976 MB |
| .NET peak committed | 733–756 MB | 657–704 MB | 1,279–1,296 MB | 1,092–1,122 MB |
| Native lines at `filters:start` | 500 MB | 415 MB | 779 MB | 636 MB |
| Native lines at `hl:types` | 654 MB | 558 MB | 989 MB | 835 MB |
| Native peak working set | 1,233–1,245 MB | 1,087–1,090 MB | 1,895–1,905 MB | 1,716–1,718 MB |
| Time, .NET / native | 5.6–5.7 / 5.8–7.5 s | 5.3–5.5 / 5.2–5.3 s | 8.3–8.9 / 8.9–9.0 s | 7.3–8.0 / 9.1–9.9 s |

The `.hl` of each program is the same file from both hosts before and after, and the HaxeUI one is
Haxe 4.3.7's. Haxe's unit suite compiles to the same `unit.js` and `unit.hl` before and after, the
build time it embeds apart. The program the first sections measured was not built again.

**Left.** The typed expression's own references to syntax (`@:ast` on a switch, as in Haxe), the source
text cache and metadata stay, as the cut experiment above predicted. A released class cannot be typed
again, which is why the server keeps everything; releasing there would need the cached module's
declarations to be parsed again on reuse.

## Plan: smaller data

In the order of what they are worth on this build. Each is mechanical and wide rather than hard.

- **Anonymous structures to classes** for the records there are most of: `PlacedName` (57 uses of the
  type, 134 of `cffName` alone), `TypePath`, `FunctionArg`, `Func`, `EVar`, `TypeHint`, `PlacedAccess`,
  `MetadataEntry`, `TFunc`'s arguments, `HlField`. A `@:structInit` class keeps the literals compiling.
  Up to 65 MB on .NET at the end of typing (15%), less once the parsed syntax is released; on hxcpp each
  goes from 24 + 40 per field to 16 + 8 per field.
- **Empty arrays.** 39 MB on .NET (9%). A shared empty array is only safe where nothing pushes onto it,
  and metadata arrays are pushed onto (`c.meta.unshift`, `a.meta.push`), so the fields have to become
  nullable or be set through a function, owner by owner: `TClassField.overloads` and `params` first,
  then `TVar.meta`, then the parser's `tparams`, `tpackage`, `cffMeta`.
- **The .NET runtime's anonymous object.** Two of its four arrays are for float fields and are empty for
  almost every object. Zero-length arrays cannot be written to, so one shared pair would be safe: 48
  bytes an object, 17 MB here. It changes what the .NET target emits for every program, so it is a
  generator change with its own tests.
- **`:realPath` on every local.** As Haxe does, but five objects a variable (about 40 MB here on either
  host, added in the filters). Only the C++ generator, a macro reading a typed expression and the dumps
  read it; it could be made when asked for.
- **The HL generator on native.** It adds 180 MB of lines for a 4.3 MB file, three times what it adds on
  .NET. An instruction is an enum value of 32 bytes plus 16 an argument on hxcpp. Not looked into
  further; the reflective census started from the generator's context would say.
