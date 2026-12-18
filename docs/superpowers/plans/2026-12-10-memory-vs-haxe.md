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

**Where nothing is released.** In the wait server (`ServerCache.cacheMode`, set when the server takes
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

## Done: smaller data

The five items of the plan this section replaces, and one it did not have, in the order of what they
turned out to be worth. Numbers are for the HaxeUI program of the section above.

**The server's snapshot (not in the plan).** `Filters.saveClassState` copied every class for the
compilation server to restore: a record a local, a record and two array copies a field. It ran on
every compile, and only the wait server, the retyper and one display request ever restore. A single
compile now only marks the fields as processed. This and the next item: 404 to 363 MB at the peak on
.NET.

**`:realPath` on every local.** Still made for every local, as Haxe makes it, but one entry a name
and no longer one a variable (`RenameVarsRun.realPathEntry`); nothing writes into a metadata entry.

**Anonymous structures to classes.** `@:structInit` classes now: the typed tree's `TFuncArg`,
`TSwitchCase`, `TCatch`, `TObjectField` and its key, `MetadataEntry`; the HL generator's `HlField`,
`HlFieldProto`, `HlFunction`, its path, its register names and a proto's index entry; the parser's
`PlacedName`, `TypePath`, `PlacedTypePath`, `TypeHint`, `TypeParam`, `FunctionArg`, `Func`,
`PlacedAccess`, `EVar`, `ObjectField`, `SwitchCase`, `Catch`. Anonymous objects at the peak on .NET:
205,000 (40 MB) to under 74,000 (15 MB); what is left is mostly the syntax the release keeps. A
literal typed by nothing but itself needed its type written (an array of literals in front of
`concat`, a local array of literals); Haxe's own type check of the source finds every one in ten
seconds: `haxe -cp src -main hxc.Compiler --cpp out --no-output -D no_map_cache`.

**An object field's name origin.** `Ast.objectFieldNameOrigin` gave the parsed field itself as the
identity of its name, so a typed key and an anonymous type's field held the field's parsed value. It
is a marker made on first use, as a class field's already was.

**The HL generator's deferred optimiser.** With more than one thread the optimiser ran once, after
every function was generated, so every function's unoptimised code was alive at once. It now runs
whenever 100,000 instructions are pending (`HlFunctions.PENDING_OPS`), still over the worker threads:
39 MB at the peak on native, 7 MB on .NET. What the generator still adds on native (about 150 MB
of lines for a 2.8 MB file, against 40 MB on .NET) is hxcpp's object model and not the generator's
data: an enum value there is a 32-byte header and 16 bytes an argument, and `HXC_DBG_HEAPCENSUS_HL`
(a census from the generator's context at `hl:types`) shows nothing of the generator's own above
3 MB.

**Empty arrays, in part.** `hxc.core.Fixed<T>` is an array nothing writes to: an abstract over
`Array`, so it costs nothing at run time, and a push onto it, or passing it where an `Array` is
expected, does not compile. `TypeParams` and `TClassField.overloads` are of that type, and their empty
ones are one array each (`TypedTypeParam.none`, `TClassField.noOverloads`). About 5 MB on .NET.

**Left, with what each is worth.** Counts of empty arrays by holder, from the native census
(`HXC_DBG_HEAPCENSUS_OWNERS`), at `hl:types`; an empty array is 72 bytes on .NET and about 40 on hxcpp.

- Metadata lists: `TClassField.meta` 29,000, `TVar.meta` 27,000 (and 37,000 holding only their
  `:realPath`, which could then share one array a name), `TDef.meta` 12,000, `MetadataEntry.params`
  12,000. `Metadata` as `Fixed<MetadataEntry>` flags about 110 sites in the first round of the type
  check, mostly `[entry].concat(x.meta)`, which becomes `x.meta.after([entry])`. Sharing the empty ones
  at `mkField`, `allocVar`, `mkTypedef` and `mkClass` without the type (unsafe, measured only) gave 8 to
  9 MB on .NET together with the two done above.
- Type arguments: `FInstance` 43,000, `TType` 23,000, `TAbstract` 18,000, `TInst` 14,000. `TParams` as
  `Fixed<T>` flags 275 sites in the first round and many more behind them; not worth it.
- The .NET runtime's `Array` could start with one shared zero-length backing array an element type:
  32 of the 72 bytes for every empty array of every .NET program (about 15 MB here). The Mono
  reference assemblies the host is typed against have no `Array.Empty<T>`, and a Haxe class cannot
  hold a static of its type parameter, so this is a change to the .NET generator with its own tests.
- The .NET runtime's anonymous object (two float arrays, empty for almost every object): 48 bytes an
  object, now 3.5 MB here, since few anonymous objects are left.
- hxcpp's enum value carries its constructor's name (16 bytes) beside its index: about 2.2 million
  enum values here, 35 MB of lines. A change to hxcpp.

**Numbers.** As in the section above; "before" is its "after".

| | Heaps only, before | after | HaxeUI on Heaps, `--debug`, before | after |
| --- | --- | --- | --- | --- |
| .NET live at `filters:start` | 207 MB | 192 MB | 321 MB | 296 MB |
| .NET live at `destruction:done` | 224 MB | 178 MB | 344 MB | 281 MB |
| .NET live at `hl:types` | 266 MB | 206 MB | 404 MB | 322 MB |
| .NET peak working set | 685–720 MB | 618–625 MB | 810–871 MB | 821–828 MB |
| .NET peak committed | 744–759 MB | 634–638 MB | 973–1,007 MB | 814–817 MB |
| Native lines at `filters:start` | 415 MB | 400 MB | 635 MB | 621 MB |
| Native lines at `hl:types` | 558 MB | 495 MB | 835 MB | 741 MB |
| Native peak working set | 1,090–1,091 MB | 1,035 MB | 1,720–1,752 MB | 1,465–1,468 MB |
| Time, .NET / native | 4.6 / 4.7 s | 4.2–4.4 / 4.5 s | 8.1–8.5 / 8.5–8.8 s | 8.1–8.7 / 8.5–8.6 s |
| Haxe 4.3.7, peak working set and time | 314 MB, 3.1–3.2 s | | 444–450 MB, 5.6–5.7 s | |

The `.hl` of each program is the same file from both hosts before and after, and the HaxeUI one is
Haxe 4.3.7's. Own cases, the conformance suite, `tests/dotnet`, `tests/hl` and Haxe's unit suite ran
on the result under `HXC_DBG_DECLREADS`, and the .NET host builds itself to the same `hxc.dll` twice
(`update-bin.sh --bootstrap`).

**Found on the way.** A type error in a method body can go unreported: with an untyped
`[{name: ":noDoc", params: [], pos: p}].concat(...)` left in `Typeload.specializeGenericClass` after
`MetadataEntry` became a class, hxc printed nothing, left the method without a body and the .NET
generator stopped at "internal error: no method hxc.typing.Typeload.specializeGenericClass". Haxe
reports the line. Not looked into.

Fixed since, in 1dbc5cf7: a body typed on demand took on the state of the body that asked for it
(own cases `body-typed-on-demand`).

## Done: the rest of the empty arrays

Three of the items left above, 2026-12-14.

**Metadata lists.** `Metadata` is `Fixed<MetadataEntry>`, and every list without entries is
`MetadataEntry.none`: what the parser returns for no metadata, and what `mkField`, `mkClass`,
`mkTypedef` and a new `TVar` start with. Adding an entry assigns a new list
(`x.meta = x.meta.after([entry])`); the two places that pushed onto a list through another reference to
it (a global `@:build`-style metadata applied to a type, in `ModuleLoader`) assign too. A variable whose
only metadata is its `:realPath` shares that one-entry list with every variable of the same name.

**The .NET runtime's `Array`.** An array without storage holds its element type's one zero-length
array: `Array.__hx_empty`, a static marked `@:hxcPerInstantiation`. A static of a generic .NET class is
a field of each instantiation; hxc, like gencs, reaches every static through the `object`
instantiation, which makes it one for all, and a var with that mark is reached from an instance method
through the instantiation `this` is of (`TexprToIl.staticField`). `[]` now calls the constructor
without arguments where gencs writes `new Array<T>(new T[] {})`. No reference assembly is involved, so
the Mono ones the host is typed against are enough.

**The .NET runtime's anonymous object.** A table without entries is one of three shared zero-length
arrays on `DynamicObject` (`__hx_noHashes`, `__hx_noDynamics`, `__hx_noFloats`), in its constructor
without arguments and in an object declaration's code. An Int field is in the second pair of tables
with the Floats, so "empty for almost every object" above overstated it: about 1 MB here.

Cases: `empty-array-storage`, `empty-storage-is-shared` and `anonymous-object-empty-tables` in
`tests/dotnet`; the second reads the storage itself and fails on the compiler before the change.

| | Heaps only, before | after | HaxeUI on Heaps, `--debug`, before | after |
| --- | --- | --- | --- | --- |
| .NET live at `filters:start` | 192 MB | 183 MB | 305 MB | 290 MB |
| .NET live at `destruction:done` | 179 MB | 169 MB | 289 MB | 274 MB |
| .NET live at `hl:types` | 207 MB | 198 MB | 330 MB | 315 MB |
| .NET peak committed | 592 MB | 583 MB | 843 MB | 817 MB |
| Native lines at `filters:start` | 401 MB | 396 MB | 640 MB | 632 MB |
| Native lines at `hl:types` | 498 MB | 493 MB | 754 MB | 744 MB |
| Native peak working set | 1,000 MB | 1,000 MB | 1,390 MB | 1,374 MB |

One run each, pinned to the big cores. On .NET the metadata lists are 3 to 4 MB of the Heaps-only
gain, the arrays 5 MB and the objects 1 MB; the native compiler gains from the metadata lists alone.
Each `.hl` is the same file from both hosts before and after. Own cases and the conformance suite on
both hosts, `tests/hl` (`hl-output`, `hl-opt`, `hlc-output`) and `tests/dotnet` pass, and the .NET host builds itself to
the same `hxc.dll` twice.

**Still left.**

- Type arguments as `Fixed<T>`: as above, not worth it.
- An empty array that a member returns (`copy`, `filter`, `map`, `slice`, `concat` with no elements)
  still gets its own zero-length storage on .NET.
- hxcpp's enum value and its constructor's name. Not a change to hxcpp alone: every enum header that
  Haxe 4.3.7's C++ generator writes, and hxc's to match it, reads the field by name
  (`__ToString() const { return "Binop." + _hx_tag; }`), so removing it needs either a `#define` of
  that name or a generator that no longer writes what Haxe writes. The name could come from the class
  (`__GetClass()->mStatics[index]`; the list is in index order). The native compiler is also built
  with the machine's haxelib hxcpp (`Options.txt` in the build's `obj` names it), which every C++
  build on the machine uses, not with a checkout of its own.
