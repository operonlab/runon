cd "$(dirname "$0")/.."
mkdir -p .build
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/modules"
export CLANG_MODULE_CACHE_PATH="$SWIFTPM_MODULECACHE_OVERRIDE"
export TMPDIR="$PWD/.build/"
