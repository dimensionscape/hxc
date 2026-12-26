# Compiles the script, asks libhxcpp's cppia for the answers and compares hxia's tiers with them: bash run.sh [tiers]
# Needs haxe and node on the PATH, and build-oracle.sh once before.
cd "$(dirname "$0")"
rm -f build/tiers.js
(haxe sneak.hxml) & (haxe script.hxml && ./build/oracle/Oracle build/gaps.cppia | tr -d '\r' > expected.txt) & haxe tiers.hxml 2>&1 | grep -v Warning; wait
node build/tiers.js build/gaps.cppia expected.txt $1
