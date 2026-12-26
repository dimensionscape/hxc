# Builds the interpreter's native test and runs it on run.sh's script: bash build-cpp.sh (needs libhxcpp 6.1.0 or later as hxcpp)
cd "$(dirname "$0")"
mkdir -p build
haxe tiers-cpp.hxml > build/cpp.log 2>&1 || { tail -40 build/cpp.log; exit 1; }
./build/cpp/Tiers build/gaps.cppia expected.txt
