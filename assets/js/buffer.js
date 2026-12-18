// Buffer: the editor surface of one /author buffer. It never transforms text.
// It renders the text as one <div class="l"> per line with a hanging indent
// (--i, the line's leading spaces) and a comment column (.c) for a trailing
// ; or # comment, marks the information spans the server names, underlines
// the lines the server lints, sends "edit" after the author stops typing,
// and restores the caret when the server pushes the buffer back.
const DEBOUNCE_MS = 150

const esc = s => s.replace(/[&<>]/g, c => ({"&": "&amp;", "<": "&lt;", ">": "&gt;"}[c]))

// The split of a line into code and comment: the first comment character
// outside double quotes starts the comment. `;` for the rule and the
// transcript, `#` for cpn-spec, none for JSON and YANG.
const COMMENT = {rule: ";", text: ";", cpn: "#"}
function splitComment(line, lang) {
  const mark = COMMENT[lang]
  if (!mark) return [line, ""]
  let q = false
  for (let i = 0; i < line.length; i++) {
    const c = line[i]
    if (q) { if (c === "\\") i++; else if (c === '"') q = false }
    else if (c === '"') q = true
    else if (c === mark) return [line.slice(0, i), line.slice(i)]
  }
  return [line, ""]
}

// Wraps [s,e) character spans of the whole text as <span class="tx"> inside one line's html.
function markLine(text, lineStart, spans) {
  let out = "", k = 0
  for (const [a, b] of spans) {
    const s = Math.max(0, a - lineStart), e = Math.min(text.length, b - lineStart)
    if (e <= k || s >= text.length) continue
    out += esc(text.slice(k, Math.max(k, s))) + '<span class="tx">' + esc(text.slice(Math.max(k, s), e)) + "</span>"
    k = e
  }
  return out + esc(text.slice(k))
}

function render(el, text, marks, lints, lang) {
  const lines = text.split("\n")
  const bad = new Map(lints.filter(l => l.line > 0).map(l => [l.line, l]))
  let pos = 0
  el.innerHTML = lines.map((line, i) => {
    const indent = (line.match(/^\s*/) || [""])[0].length
    const spans = marks.filter(([a, b]) => b > pos && a < pos + line.length)
    const [code, comment] = splitComment(line, lang)
    const codeHtml = spans.length ? markLine(code, pos, spans) : esc(code)
    const lint = bad.get(i + 1)
    const cls = "l" + (lint ? " " + (lint.sev === "warn" ? "w" : "e") : "")
    pos += line.length + 1
    return `<div class="${cls}" style="--i:${indent}"><span class="ln" contenteditable="false">${i + 1}</span>` +
      `<span class="code">${codeHtml || "<br>"}</span>` + (comment ? `<span class="c">${esc(comment)}</span>` : "") +
      (lint ? `<span class="c lint" contenteditable="false" title="${esc(lint.msg).replaceAll('"', "&quot;")}">⚠ ${esc(lint.msg)}</span>` : "") + `</div>`
  }).join("")
}

const isLn = n => n.nodeType === 1 && (n.classList.contains("ln") || n.classList.contains("lint"))

function textOf(n) {
  let t = ""
  for (const c of n.childNodes) {
    if (c.nodeType === 3) t += c.nodeValue
    else if (c.nodeName === "BR" || isLn(c)) continue
    else t += textOf(c)
  }
  return t
}

// Reads the text back out of whatever the browser made of the line blocks.
function read(root) {
  const lines = []
  let buf = null
  for (const c of root.childNodes) {
    if (c.nodeType === 1 && c.nodeName === "DIV") {
      if (buf !== null) { lines.push(buf); buf = null }
      lines.push(textOf(c))
    } else if (c.nodeName === "BR") { lines.push(buf || ""); buf = null }
    else buf = (buf || "") + (c.nodeType === 3 ? c.nodeValue : textOf(c))
  }
  if (buf !== null) lines.push(buf)
  return lines.join("\n")
}

function caretOf(el) {
  const s = getSelection()
  if (!s.rangeCount || !el.contains(s.anchorNode)) return null
  const r = document.createRange()
  r.setStart(el, 0)
  try { r.setEnd(s.getRangeAt(0).startContainer, s.getRangeAt(0).startOffset) } catch (e) { return null }
  return read(r.cloneContents()).length
}

function setCaret(el, off) {
  const lines = [...el.children].filter(c => c.nodeName === "DIV")
  let start = 0
  for (const d of lines) {
    const t = textOf(d)
    if (off <= start + t.length) {
      let k = off - start
      const w = document.createTreeWalker(d, NodeFilter.SHOW_TEXT, {acceptNode: n => {
        for (let p = n.parentNode; p && p !== d; p = p.parentNode) if (isLn(p)) return NodeFilter.FILTER_REJECT
        return NodeFilter.FILTER_ACCEPT
      }})
      let n, node = d, o = d.childNodes.length
      while ((n = w.nextNode())) { if (k <= n.nodeValue.length) { node = n; o = k; break } k -= n.nodeValue.length }
      const r = document.createRange()
      try { r.setStart(node, o); r.setEnd(node, o) } catch (e) { return }
      const s = getSelection(); s.removeAllRanges(); s.addRange(r)
      return
    }
    start += t.length + 1
  }
}

export default {
  mounted() {
    this.buffer = this.el.dataset.buffer
    this.lang = this.el.dataset.lang || "text"
    this.text = this.el.dataset.text || ""
    this.marks = JSON.parse(this.el.dataset.marks || "[]")
    this.lints = JSON.parse(this.el.dataset.lints || "[]")
    this.el.setAttribute("contenteditable", this.el.dataset.readonly ? "false" : "true")
    this.el.setAttribute("spellcheck", "false")
    render(this.el, this.text, this.marks, this.lints, this.lang)

    this.seq = 0
    const sendEdit = () => {
      clearTimeout(this.timer)
      const text = read(this.el)
      if (text === this.text) return
      this.text = text
      this.seq += 1
      this.pushEvent("edit", {buffer: this.buffer, text, caret: caretOf(this.el), seq: this.seq})
    }
    this.el.addEventListener("input", () => {
      clearTimeout(this.timer)
      this.timer = setTimeout(sendEdit, DEBOUNCE_MS)
    })
    this.el.addEventListener("blur", sendEdit)

    this.el.addEventListener("paste", e => {
      e.preventDefault()
      document.execCommand("insertText", false, (e.clipboardData || window.clipboardData).getData("text/plain"))
    })

    this.handleEvent("buffer", ({buffer, text, marks, lints, seq}) => {
      if (buffer !== this.buffer) return
      // A reply to one of our edits: only the newest edit's reply may touch the text the author is typing.
      if (seq != null && seq !== this.seq) return
      const typing = document.activeElement === this.el
      const caret = typing ? caretOf(this.el) : null
      if (text == null) text = typing ? read(this.el) : this.text
      this.text = text
      this.marks = marks || []
      this.lints = lints || []
      render(this.el, text, this.marks, this.lints, this.lang)
      if (caret !== null) setCaret(this.el, Math.min(caret, text.length))
    })
  },
}
