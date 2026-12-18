# hxc as a .NET program

hxc is written in Haxe, and its .NET target can compile it. This folder builds the compiler that way:
the same sources as the native executable, running on the .NET runtime instead of on hxcpp. `build.sh`
uses `--cs hxc -D dotnet`, not `--dotnet`, so the compiler is typed against the Mono reference assemblies
rather than the .NET SDK's reference pack.

It is an alternative way to run hxc on Windows, not a replacement for the native build. On the large
projects it was measured on it compiles faster than the native executable and uses about 40% less memory;
on a small project it is slower to start by a few tenths of a second.

## Building it

Windows only. You need:

- a built native hxc, or an earlier result of this script;
- the .NET 10 SDK;
- Visual Studio's C++ tools, to compile PCRE2 and zlib once and to give the launcher a large stack;
- an hxcpp checkout, for the PCRE2 and zlib sources (`haxelib libpath hxcpp`, or set `HXCPP`);
- `HAXE_STD_PATH` set to the Haxe 4.3.7 standard library.

```sh
tools/dotnet-host/build.sh bin/hxc-windows-x64.exe bin/dotnet-host
```

The output folder then holds `hxc.exe`, `hxc.dll`, `hxc.runtimeconfig.json`, `HxcHostNative.dll`,
`pcre2-8.dll` and `hxczlib.dll`. Keep the six together; `hxc.exe` takes the same arguments as the native
compiler and needs the .NET 10 runtime installed. The two native libraries are PCRE2 and zlib built from
the sources hxcpp links into the native compiler, so regular expressions and compression in macros give
the same results on either. The first build takes about a minute, later ones about half that.

The compiler is as current as the sources it was built from: rebuild it when hxc changes.

## Using it through haxelib

`haxelib run hxc` runs `bin/hxc.exe` when there is one, and the native `bin/hxc-windows-x64.exe`
otherwise. To make it run this compiler, or to refresh it after hxc changes:

```sh
tools/dotnet-host/update-bin.sh
```

It builds with whichever of `bin/`'s two compilers is newer, in a folder outside the repository
(`%LOCALAPPDATA%\hxc\dotnet-host`, or `HXC_DOTNET_HOST_WORK`), and puts the six files in `bin/`. A compile
running at the time keeps the files it has open. After a change to the .NET generator itself, add
`--bootstrap`: the first build only runs the new generator, so it builds again with its own result and checks
the two are identical. Deleting `bin/hxc.exe` goes back to the native compiler, and `haxelib run hxc rebuild`
replaces it with a native one.

## Using less memory

The server garbage collector trades memory for speed: the process's working set is about twice what the
compiler holds live. Three settings of the .NET runtime, given as environment variables, narrow that for
a machine that is short of memory. Their values are hexadecimal:

```sh
DOTNET_GCHeapCount=6 DOTNET_GCgen0MaxBudget=2000000 DOTNET_GCConserveMemory=9 hxc build.hxml
```

Measured on a HaxeUI and Heaps program compiled for HashLink, where the compiler holds 550 MB live at
its peak (Haxe 4.3.7's own peak working set on it is 0.5 GB):

| Settings | Peak working set | Peak committed | Time |
| --- | --- | --- | --- |
| none (the default) | 1.16 GB | 1.64 GB | 7.4 s |
| `GCHeapCount=6`, `GCgen0MaxBudget=2000000` (32 MB), `GCConserveMemory=9` | 0.90 GB | 0.89 GB | 8.4 s |
| `GCHeapCount=6`, `GCgen0MaxBudget=1000000` (16 MB), `GCConserveMemory=9` | 0.83 GB | 0.84 GB | 9.5 s |
| `GCHeapCount=3`, `GCgen0MaxBudget=800000` (8 MB) | 0.82 GB | 0.80 GB | about 25% slower |
| `DOTNET_gcServer=0` (the workstation collector) | 0.95 GB | 0.91 GB | about 70% slower |

A fixed heap count turns off the collector's own choice of one, and the budget caps how much is
allocated between two collections of the youngest generation; neither does much without the other. The
variables are inherited by what the compiler starts, so a .NET program run with `--cmd` gets them too. The
same settings work in `hxc.runtimeconfig.json`, as `System.GC.HeapCount`, `System.GC.Gen0MaxBudget` and
`System.GC.ConserveMemory` with decimal values, for making them permanent.

## What it is checked against

The result of this script building itself is byte-identical whichever compiler ran the build, native or
hosted, and CI checks that. CI also runs hxc's own cases and the conformance suite through it. Output for
the projects it was tried on (HashLink, .NET and JavaScript builds) is the same file the native compiler
writes.

## What does not work

- `eval.luv` in macros beyond the event loop, timers and async handles: no TCP, UDP, pipes, processes,
  file-system requests, signals or libuv threads.
- SSL sockets in macros (`sys.ssl`).

A macro that uses one of these fails with an error. The conformance cases they fail are listed in
`tests/divergences-dotnet-host.json`, which the CI job passes to the conformance run. Nothing else is
known to differ.

## How it differs inside

- `hxc.runtimeconfig.json` turns on the server garbage collector and turns off dynamic PGO; without them
  a large build takes about twice as long.
- The assembly is precompiled (ReadyToRun), so a small build does not wait for the JIT.
- The standard library's C# `StringMap` hashes strings with a per-process seed, so the build swaps in a
  copy that hashes them the same way in every run.
- `HXC_THREADS` and the other `HXC_` variables work as in the native compiler. The hxcpp ones
  (`HXCPP_...`) have no effect.
