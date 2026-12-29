#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

export HOME="$T/home"
export MISE_DATA_DIR="$T/mise/data"
export MISE_CONFIG_DIR="$T/mise/config"
export MISE_CACHE_DIR="$T/mise/cache"
export MISE_STATE_DIR="$T/mise/state"
export MISE_YES=1
export MISE_QUIET=1
export PATH="$T/bin:$PATH"
export GIT_CONFIG_GLOBAL="$T/gitconfig"

mkdir -p "$HOME" "$MISE_CONFIG_DIR" "$T/bin" "$T/repos" "$T/src"
git config --file "$GIT_CONFIG_GLOBAL" user.email test@example.com
git config --file "$GIT_CONFIG_GLOBAL" user.name Test

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

assert_exists() { [[ -e $1 ]] || fail "expected $1 to exist"; }
assert_missing() { [[ ! -e $1 ]] || fail "expected $1 to be missing"; }

mise_ok() {
    local out
    if ! out=$(mise "$@" 2>&1); then
        echo "$out" >&2
        fail "mise $*"
    fi
}

mise_fails() {
    local out
    if out=$(mise "$@" 2>&1); then
        echo "$out" >&2
        fail "expected mise $* to fail"
    fi
}

cat > "$T/bin/omarchy-git-url-check" <<'EOF'
#!/usr/bin/env bash
[[ $1 != -* && $1 != *"::"* ]] || exit 1
if [[ $1 =~ ^([A-Za-z0-9][A-Za-z0-9+.-]*):// ]]; then
    case "${BASH_REMATCH[1]}" in
        ssh|git|git+ssh|ssh+git|http|https|ftp|ftps|file) ;;
        *) exit 1 ;;
    esac
fi
EOF

cat > "$T/bin/omarchy-plugin-validate" <<'EOF'
#!/usr/bin/env bash
echo validate >> "$HOME/validate.log"
[[ -f $1/manifest.json ]] || exit 1
jq -e '.id' "$1/manifest.json" >/dev/null || exit 1
[[ ! -f $1/INVALID ]] || exit 1
EOF

cat > "$T/bin/omarchy-shell" <<'EOF'
#!/usr/bin/env bash
if [[ ${1-} == shell && ${2-} == listPlugins ]]; then
    dir="$HOME/.config/omarchy/plugins"
    first=1
    printf '['
    for d in "$dir"/*/; do
        [[ -f $d/manifest.json ]] || continue
        id=$(jq -r '.id // empty' "$d/manifest.json")
        [[ -n $id ]] || continue
        enabled=false
        grep -qxF "$id" "$HOME/enabled" 2>/dev/null && enabled=true
        (( first )) || printf ','
        first=0
        printf '{"id":"%s","enabled":%s}' "$id" "$enabled"
    done
    printf ']\n'
fi
exit 0
EOF

cat > "$T/bin/omarchy-plugin-enable" <<'EOF'
#!/usr/bin/env bash
echo "$1" >> "$HOME/enabled"
echo enable >> "$HOME/actions.log"
EOF

cat > "$T/bin/omarchy-plugin-remove" <<'EOF'
#!/usr/bin/env bash
id=""
for arg in "$@"; do
    [[ $arg == --* ]] || id=$arg
done
echo "remove $id" >> "$HOME/actions.log"
rm -rf "$HOME/.config/omarchy/plugins/$id"
if [[ -f $HOME/enabled ]]; then
    grep -vxF "$id" "$HOME/enabled" > "$HOME/enabled.tmp" || true
    mv "$HOME/enabled.tmp" "$HOME/enabled"
fi
EOF

chmod +x "$T/bin/"*

make_repo() {
    local name=$1 id=$2 dir="$T/src/$1"
    mkdir -p "$dir"
    git -C "$dir" init -q
    jq -nc --arg id "$id" '{schemaVersion:1,id:$id,name:"Demo",version:"1.0.0",author:"test",description:"Demo",kinds:["bar-widget"],entryPoints:{barWidget:"BarWidget.qml"}}' > "$dir/manifest.json"
    echo 'import QtQuick' > "$dir/BarWidget.qml"
    git -C "$dir" add .
    git -C "$dir" commit -qm v1
    git -C "$dir" tag v1.0.0
    git clone -q --bare "$dir" "$T/repos/$name.git"
    echo "import QtQuick // v2" >> "$dir/BarWidget.qml"
    git -C "$dir" add .
    git -C "$dir" commit -qm v2
    git -C "$dir" tag v2.0.0
    git -C "$dir" push -q "$T/repos/$name.git" HEAD:master --tags
}

make_repo demo alice.demo
make_repo other alice.demo
make_repo bad bob.bad
touch "$T/src/bad/INVALID"
git -C "$T/src/bad" add INVALID
git -C "$T/src/bad" commit -qm invalid
git -C "$T/src/bad" push -q "$T/repos/bad.git" HEAD:master

URL="file://$T/repos/demo.git"
PLUGIN_DIR="$HOME/.config/omarchy/plugins/alice.demo"
INSTALL_DIR="$MISE_DATA_DIR/installs/omarchy-plugin-alice-demo/latest"

write_config() {
    cat > "$MISE_CONFIG_DIR/config.toml"
}

mise_ok plugins link omarchy-plugin "$ROOT"

write_config <<EOF
[tools]
"omarchy-plugin:alice/demo" = { version = "latest", url = "$URL", enable = true }
EOF
mise_ok install
assert_exists "$PLUGIN_DIR/manifest.json"
assert_exists "$INSTALL_DIR/marker.json"
grep -qxF alice.demo "$HOME/enabled" || fail "plugin was not enabled"
grep -q "enable" "$HOME/actions.log" || fail "enable command was not called"

# Adoption of a native install: remove Mise's marker, dirty the checkout, and reinstall.
rm -rf "$MISE_DATA_DIR/installs/omarchy-plugin-alice-demo"
echo local > "$PLUGIN_DIR/local.txt"
: > "$HOME/validate.log"
mise_ok install
assert_exists "$INSTALL_DIR/marker.json"
assert_exists "$PLUGIN_DIR/local.txt"
[[ ! -s $HOME/validate.log ]] || fail "adoption should not clone or validate"
rm -f "$PLUGIN_DIR/local.txt"

# Changing the ref replaces the checkout and keeps it enabled.
write_config <<EOF
[tools]
"omarchy-plugin:alice/demo" = { version = "v1.0.0", url = "$URL", enable = true }
EOF
mise_ok install
[[ $(git -C "$PLUGIN_DIR" rev-parse HEAD) == $(git -C "$T/repos/demo.git" rev-parse v1.0.0) ]] || fail "v1 was not installed"
write_config <<EOF
[tools]
"omarchy-plugin:alice/demo" = { version = "v2.0.0", url = "$URL", enable = true }
EOF
mise_ok install
[[ $(git -C "$PLUGIN_DIR" rev-parse HEAD) == $(git -C "$T/repos/demo.git" rev-parse v2.0.0) ]] || fail "v2 was not installed"
grep -qxF alice.demo "$HOME/enabled" || fail "replacement lost enabled state"

# Local changes block replacement.
echo change >> "$PLUGIN_DIR/BarWidget.qml"
write_config <<EOF
[tools]
"omarchy-plugin:alice/demo" = { version = "v1.0.0", url = "$URL", enable = true }
EOF
mise_fails install
[[ $(git -C "$PLUGIN_DIR" rev-parse HEAD) == $(git -C "$T/repos/demo.git" rev-parse v2.0.0) ]] || fail "dirty replacement changed the checkout"
git -C "$PLUGIN_DIR" checkout -- BarWidget.qml

# Another repository with the same manifest id is a collision.
write_config <<EOF
[tools]
"omarchy-plugin:alice/demo" = { version = "latest", url = "file://$T/repos/other.git", enable = true }
EOF
mise_fails install --force
[[ $(git -C "$PLUGIN_DIR" remote get-url origin) == "file://$T/repos/demo.git" ]] || fail "collision overwrote the installed plugin"

# Validation failure leaves the target untouched and does not install.
write_config <<EOF
[tools]
"omarchy-plugin:bob/bad" = { version = "latest", url = "file://$T/repos/bad.git" }
EOF
mise_fails install
assert_missing "$HOME/.config/omarchy/plugins/bob.bad"

# Uninstall removes the plugin through Omarchy.
write_config <<EOF
[tools]
"omarchy-plugin:alice/demo" = { version = "latest", url = "$URL", enable = true }
EOF
mise_ok install --force
mise_ok uninstall "omarchy-plugin:alice/demo@latest" --yes
assert_missing "$PLUGIN_DIR"
grep -q "remove alice.demo" "$HOME/actions.log" || fail "native remove was not called"

echo "ok"
