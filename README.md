# mise-omarchy-plugins

A mise backend plugin for installing [Omarchy](https://omarchy.org) shell plugins from git repositories.

## Usage

```toml
[plugins]
omarchy-plugins = "https://github.com/TravonteD/mise-omarchy-plugins"

[tools]
# GitHub shorthand, default branch
"omarchy-plugins:alice/omarchy-counter" = "latest"

# Explicit URL and tag, enabled on install
"omarchy-plugins:counter" = { version = "v1.2.0", url = "https://github.com/alice/omarchy-counter.git", enable = true }
```

Or install the plugin directly:

```sh
mise plugins install omarchy-plugins https://github.com/TravonteD/mise-omarchy-plugins
```

`version` is a git tag or branch; `latest` uses the default branch. Plugins stay disabled unless `enable = true`. Run `mise install --force` to refresh the default branch or after changing `url`.
