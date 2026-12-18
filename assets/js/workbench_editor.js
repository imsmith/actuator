// Native textareas retain selection, undo, IME and assistive technology.
// Paint a noninteractive syntax layer without intercepting edits.
const tokens = /(^# [^\n]*|^```[^\n]*)|("(?:[^"\\\n]|\\.)*")|([?$][\w-]+)|\b(rule|context|when|set|module|namespace|prefix|typedef|type|container|leaf|description|pattern|enum|fire|snapshot|effect|transition|place|in|out|guard|yang|import|cpn-spec)\b/gm

export default {
  mounted() {
    this.input = this.el.querySelector("textarea")
    this.layer = this.el.querySelector("pre")
    this.sync = () => {
      this.layer.scrollTop = this.input.scrollTop
      this.layer.scrollLeft = this.input.scrollLeft
    }
    this.paint = () => {
      const source = this.input.value
      const fragment = document.createDocumentFragment()
      let offset = 0
      for (const match of source.matchAll(tokens)) {
        fragment.append(source.slice(offset, match.index))
        const span = document.createElement("span")
        span.className = match[1] ? "heading" : match[2] ? "string" : match[3] ? "variable" : "keyword"
        span.textContent = match[0]
        fragment.append(span)
        offset = match.index + match[0].length
      }
      fragment.append(source.slice(offset))
      const lines = document.createDocumentFragment()
      let row = document.createElement("span")
      row.className = "line"
      lines.append(row)
      for (const token of Array.from(fragment.childNodes)) {
        if (token.nodeType !== Node.TEXT_NODE) { row.append(token); continue }
        token.textContent.split("\n").forEach((part, i) => {
          if (i) {
            row = document.createElement("span")
            row.className = "line"
            lines.append(row)
          }
          row.append(part)
        })
      }
      this.layer.replaceChildren(lines)
      this.layer.style.width = this.input.clientWidth + "px"
      this.sync()
    }
    this.input.addEventListener("input", this.paint)
    this.input.addEventListener("scroll", this.sync)
    this.input.addEventListener("blur", this.paint)
    this.resize = new ResizeObserver(this.paint)
    this.resize.observe(this.input)
    this.paint()
  },
  updated() { this.paint() },
  destroyed() {
    this.resize.disconnect()
    this.input.removeEventListener("input", this.paint)
    this.input.removeEventListener("scroll", this.sync)
    this.input.removeEventListener("blur", this.paint)
  }
}
