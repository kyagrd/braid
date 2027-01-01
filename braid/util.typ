#let sum(arr) = arr.sum(default: 0)

#let group-by(arr, key-fn) = {
  arr.fold((:), (acc, item) => {
    let k = key-fn(item)
    if k not in acc { acc.insert(k, ()) }
    acc.at(k).push(item)
    acc
  })
}

#let count-lines(code-str) = {
  if code-str == "" { return 0 }
  code-str.matches("\n").len() + 1
}

#let snippet-break-str = "==== snippet break ===="

#let get-extension(lang-infos, lang) = {
  lang-infos.at(lang, default: (ext: "txt")).ext
}

#let join-lines(lang-infos, lang) = (
  lang-infos.at(lang).join-line-start + " \"" + snippet-break-str + "\"",
)

#let join-str(lang-infos, lang) = "\n" + join-lines(lang-infos, lang).join("\n") + "\n"

// example `output-render` fn for lang-configs: colorizes I:/E:/O: tagged lines from tag-stdioe.py,
// stripping the tag prefix since color alone distinguishes the stream
#let colorize-stdioe-output(content) = {
  let lines = if content == "" { () } else { content.split("\n") }
  let tag-color-of(line) = if line.starts-with("I: ") {
    rgb("#3a7ecf") // stdin: light-ish blue
  } else if line.starts-with("E: ") {
    rgb("#9b2a2a") // stderr: dark-ish red
  } else if line.starts-with("O: ") {
    luma(35%) // stdout: dark gray
  } else {
    none
  }

  block(lines.map(line => {
    let color = tag-color-of(line)
    if color == none {
      raw(line, block: false)
    } else {
      text(fill: color, raw(line.slice(3), block: false))
    }
  }).join(linebreak()))
}

// Query mode: enabled when the Makefile runs `typst eval --input query=true`
// (or typst-py uses sys_inputs={"query": "true"}). In query mode, #code emits
// only its metadata and `prose` returns no content, so metadata queries build
// a smaller document.
#let is-query = sys.inputs.at("query", default: "false") == "true"

// Prose wrapper ("prose" as in literate programming): authors wrap explanatory
// text in #prose[...]. It is skipped in query mode and rendered normally otherwise.
#let prose(body) = if is-query { none } else { body }
