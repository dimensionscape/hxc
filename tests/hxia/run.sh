# Compiles the script, asks libhxcpp's cppia for the answers and compares hxia's tiers with them: bash run.sh [tiers]
# Needs haxe and node on the PATH, and build-oracle.sh once before. HXC names another compiler for the script.
set -eo pipefail
cd "$(dirname "$0")"
rm -f build/tiers.js build/gaps.cppia build/sneak.cppia build/asks.cppia build/lists.cppia
("${HXC:-haxe}" sneak.hxml && "${HXC:-haxe}" asks.hxml) & sneak=$!
("${HXC:-haxe}" script.hxml && ./build/oracle/Oracle build/gaps.cppia | tr -d '\r' > build/answers.txt) & script=$!
("${HXC:-haxe}" lists.hxml && ./build/oracle/Oracle build/lists.cppia Lists | tr -d '\r' > build/lists.txt) & lists=$!
haxe tiers.hxml 2>&1 | grep -v Warning || true
wait $sneak
wait $script
wait $lists
cp build/answers.txt expected.txt
cp build/lists.txt expected-lists.txt
node build/tiers.js build/gaps.cppia expected.txt $1
node build/tiers.js build/lists.cppia expected-lists.txt direct Lists
