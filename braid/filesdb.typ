#import "@preview/digestify:0.2.0": sha256, bytes-to-hex
#import "util.typ": group-by, join-str

#let build-files-db-api(state) = {
  let files = state.files-db
  let lang-infos = state.lang-infos

  // Emits <meta:code-file> for every code file and, in the same pass,
  // <meta:dirty-file> for every code file that is missing from files.json
  // or whose size/sha256 differs from the recorded entry. Computing the
  // dirty status here (instead of querying <meta:code-file> again in a
  // separate context) removes one step of the metadata dependency chain.
  // Note: measured with --timings, this did not reduce the iteration count,
  // which stays at 5; the count is driven by the queries in render.typ.
  let emit-code-file-meta() = {
    let snippet-group = group-by(
      query(<meta:code-snippet>).map(it => it.value),
      it => it.at("file")
    ).values()

    let file-dicts = snippet-group.map(ds => {
      let new-dict = ds.at(0)
      let lang = new-dict.at("lang")
      new-dict.insert("code", ds.map(d => d.code).join(join-str(lang-infos, lang)))
      new-dict.insert("size", new-dict.code.len() + 1)
      new-dict.insert("sha256", bytes-to-hex(sha256(bytes(new-dict.code + "\n"))))
      new-dict
    })

    // Index files.json by file name once (first entry wins, as with the
    // former linear 'files.filter(...)' lookup).
    let files-by-name = (:)
    for f in files {
      if f.file not in files-by-name {
        files-by-name.insert(f.file, f)
      }
    }

    for d in file-dicts {
      [#metadata(d) <meta:code-file>]
      let old = files-by-name.at(d.file, default: none)
      let dirty = old == none or old.size != d.size or old.sha256 != d.sha256
      if dirty {
        [#metadata(d) <meta:dirty-file>]
      }
    }
  }

  (
    emit-code-file-meta: emit-code-file-meta,
  )
}
