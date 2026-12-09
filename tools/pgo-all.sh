#!/usr/bin/env bash
# PGO build of hxc trained on every target it generates, plus any project builds given.
#   tools/pgo-all.sh [--out <exe>] [<training> ...]
# Runs tools/pgo-build.sh with tools/pgo-train's builds (the whole standard library compiled to JS, HashLink,
# HL/C, C++, C# through --dotnet and --cs -D dotnet, and run on the eval interpreter) first, then each <training>
# given here, in the form pgo-build.sh takes. The standard-library builds reach every generator; real projects add
# the paths large code takes (macros, big classes), so pass the builds that matter to you.
# HL/C and C++ stop at the generated sources (-D no-compilation). JVM is left out: Haxe's --jvm needs the hxjava
# library. Outputs go to tools/pgo-train/out/, which git ignores. Environment: as for pgo-build.sh.
root="$(cd "$(dirname "$0")/.." && pwd)"
args=()
while [ $# -gt 0 ]; do
	case "$1" in
		--out) args+=("$1" "$2"); shift 2 ;;
		-h|--help) sed -n '2,9p' "$0"; exit 0 ;;
		*) break ;;
	esac
done
for t in js hl hlc cpp dotnet cs interp; do args+=("$root/tools/pgo-train::$t.hxml"); done
exec "$root/tools/pgo-build.sh" "${args[@]}" "$@"
