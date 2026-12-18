// Keep the newest response in view and retain keyboard focus across submissions.
export default {
  mounted() {
    this.form = document.getElementById("repl-form")
    this.submitted = () => { this.restoreFocus = true }
    this.form.addEventListener("submit", this.submitted)
    this.observer = new MutationObserver(() => {
      this.el.scrollTop = this.el.scrollHeight
      if (this.restoreFocus) {
        this.form.querySelector("input[type=text]")?.focus({preventScroll: true})
        this.restoreFocus = false
      }
    })
    this.observer.observe(this.el.closest("#authoring-repl"), {childList: true, subtree: true})
  },
  destroyed() {
    this.observer.disconnect()
    this.form.removeEventListener("submit", this.submitted)
  }
}
