# Builds the reference host once: bash build-oracle.sh (needs libhxcpp 6.2.0 or later as hxcpp)
cd "$(dirname "$0")"
mkdir -p build
haxe oracle.hxml > build/oracle.log 2>&1 || { tail -40 build/oracle.log; exit 1; }
tail -2 build/oracle.log
