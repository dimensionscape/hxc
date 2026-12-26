# Builds the reference host once: bash build-oracle.sh (needs libhxcpp as hxcpp)
cd "$(dirname "$0")"
haxe oracle.hxml > build/oracle.log 2>&1
tail -2 build/oracle.log
