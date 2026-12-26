# Builds the interpreter's native test and runs it: bash build-cpp.sh (needs libhxcpp as hxcpp)
cd "$(dirname "$0")"
haxe tiers-cpp.hxml > build/cpp.log 2>&1
grep "characters" build/cpp.log | grep -v Warning
./build/cpp/Tiers build/gaps.cppia expected.txt
