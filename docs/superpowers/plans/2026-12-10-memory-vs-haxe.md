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
  from it: 148 MB of the 362 MB the dump reaches. Releasing it at the end of typing was measured
  (`HXC_DBG_DROPSYNTAX=1`): live 446 → 324 MB at the end of typing and 553 → 420 MB at the peak on .NET;
  on native 797 → 646 MB of lines, 1,558 → 1,304 MB of blocks, and the peak working set 1,884 → 1,686 MB.
  The `.hl` was the same file.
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
  anonymous structures by their field names. `HXC_DBG_DROPSYNTAX` is the measurement above and nothing
  to build with.
- `tools/dotnet-host/README.md` documents the .NET collector settings that trade time for memory:
  0.90 GB working set and 0.89 GB committed, from 1.16 and 1.64, for 13% more time.

The first two free nothing yet: `declOfType` and `fieldDeclCache` still hold everything. They are the
part of the plan below that is safe on its own.

## What was tried and left

- **.NET collector settings as a default.** `GCgen0MaxBudget`, `GCgen0size`, `GCgen1size`,
  `GCDTargetTCP` and `GCConserveMemory=7` change nothing while the collector picks its own heap count.
  A fixed heap count with a budget does (see the README), at 13–28% more time, so it stays opt-in.
  A hard limit (`GCHeapHardLimit`) of 768 MB runs out of memory in the HL generator.
- **hxcpp free-space target.** `HXC_DBG_GC=50` (free space half the heap, not all of it): peak 1.77–1.87
  → 1.63–1.68 GB for 4% more time; 30 is no better than 50. A smaller `HXCPP_MINIMUM_FREE_SPACE` alone
  changes nothing. The floor is the lines in use at the peak, about 1.0 GB, plus what is outside the
  blocks.

## Plan: release the parsed syntax

Worth 27% of the live heap on .NET and about 200 MB of the native peak. Not a drop-in, because typing
does not end where the typing phase does: the filters force field bodies (`Exceptions`,
`InlineConstructors`, `Filters` at the abstract-cast check), `ImportCheck` loads modules, the .NET
generator types expressions (`CsLift`), and macros run in `onGenerate` and `onAfterGenerate`. Thirty of
the forty places that read `declOfType` take a missing entry for "a synthetic type" and go on, so a
release that is wrong would change behaviour without failing.

1. **One accessor.** Route every read of `declOfType` and `fieldDeclCache` through one function on
   `Context` (about forty call sites in `TypeResolve`, `TypeFields`, `EvalMacro`, `ModuleLoader`,
   `Fields`, `Typer`, `Compiler`).
2. **Find the late readers.** Under a debug variable the accessor records, by caller, every read after
   the typing phase's end. Run hxc's own cases, the conformance suite, and the large projects on every
   target. The list that comes back is what has to keep working.
3. **Give each late reader what it needs without the declaration.** Most need a fact, not the syntax:
   which fields have an initializer (`ensureStructInitCtor`), whether a class declares an accessor
   (`declaresAccessorMethod`), a field's declared shape (`declaredFieldShape`). Record those on the class
   when it is built. A reader that needs the body (a field whose body is still untyped, a generic class
   that is instantiated later) keeps its class's declaration.
4. **Release a class when it is done.** Built, every body typed, not generic, not `@:genericBuild`, no
   build macro pending: drop its `declOfType` entry and its fields' `fieldDeclCache` entries. Not in
   server mode, where the next compilation types from the cached declarations, and not for display.
   Releasing during typing, not after it, is what lowers the .NET peak: at the end of typing the working
   set is already 0.87 GB.
5. **Check.** The accessor fails loudly, under the same debug variable, on a read of a released class.
   Outputs byte-identical on every target; `HXC_DBG_MEM` before and after.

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
