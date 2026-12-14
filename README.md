# braid
Typst literate programming framework

## Watching changes

- `make watch` runs `typst watch` and the JSON watcher together. Stop both
  with Ctrl-C.
- `make watch-files-json` runs only the JSON watcher, for use with an
  independently started `typst watch`.

The JSON watcher updates `files.json` at startup and checks `$(TYPFILE)`
(`main.typ` by default) for changes every 0.5 seconds. It only updates the
file metadata; it does not run `make build` or rebuild files in `_build`.
