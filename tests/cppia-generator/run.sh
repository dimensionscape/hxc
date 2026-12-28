# Builds a program that has the cppia generator and no other part of the compiler, checks that neither the parser nor
# the unifier came with it, and compares what it writes: bash run.sh. Needs haxe and neko on the PATH.
set -eo pipefail
cd "$(dirname "$0")"
haxe build.hxml 2>&1 | grep -v Warning || true
for name in Reification Preprocess unifyDefault; do
	if grep -aq "$name" build/alone.n; then echo "the generator took $name with it"; exit 1; fi
done
neko build/alone.n | tr -d '\r' > build/written.txt
diff build/written.txt expected.txt
echo "the generator alone: same"
