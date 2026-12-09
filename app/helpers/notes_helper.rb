module NotesHelper
  # Markdown source -> sanitized HTML. `sanitize` is not optional: `body` is user input, and kramdown
  # passes raw HTML (a `<script>`) straight through, so the allow-list sanitizer is what strips
  # scripts, `javascript:` hrefs and unknown tags.
  def render_note(body)
    sanitize(Kramdown::Document.new(body.to_s).to_html)
  end
end
