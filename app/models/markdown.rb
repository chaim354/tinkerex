require "nokogiri"

# README rendering: kramdown GFM with raw HTML stripped (a README is the user's prose, never
# trusted markup) and relative links resolved by the caller's block, so a link becomes the file
# page when the path exists and plain text when it does not. `render` returns an html_safe String
# that has been through Rails' sanitizer with an allowlist.
#
# Raw HTML is stripped by the sanitizer, not by kramdown, which passes it verbatim. With
# `tags:`/`attributes:` the sanitizer unwraps a disallowed tag (its text stays) rather than
# deleting it, so `rewrite_fragment` first removes the executable elements (script, style, iframe,
# object, embed, noscript, template) with their content, and leaves every other disallowed tag to
# be unwrapped.
#
# `syntax_highlighter: nil` is not cosmetic: kramdown defaults to rouge, which this app does not
# ship, and `class="language-xxx"` would be stripped anyway.
class Markdown
  # `input` is for the task-list checkbox only (GFM's `- [x] done`). `#keep_task_checkboxes`
  # removes every other `input` before the sanitizer runs and leaves only `type`, `checked` and
  # `disabled` on the rest. On other allowed elements those attributes are inert, bar `type`
  # changing an `<ol>`'s numbering.
  ALLOWED_TAGS = %w[p br h1 h2 h3 h4 h5 h6 ul ol li strong em code pre blockquote a img table thead tbody tr th td hr del input].freeze
  # `id` is allowed for headings only, which a flat allowlist cannot say. `#keep_heading_anchors`
  # runs before the sanitizer, strips every `id` off non-headings and prefixes the rest with
  # ANCHOR_PREFIX. Allowing the attribute without that pass is the hole; the pass without the
  # prefix lets a heading collide with the app's own ids.
  ALLOWED_ATTRS = %w[href src alt title id type checked disabled].freeze

  # What an anchor may contain. kramdown's auto ids keep non-ASCII, a block IAL can set any id, and
  # raw HTML passes one through verbatim, so none of them is already safe. Anything outside this
  # set collapses to one hyphen; an id left empty loses the attribute.
  ANCHOR_ALPHABET = /[^a-z0-9-]+/
  # Where a README's anchors live. Its headings render into the same document as the app's own
  # ids, and `getElementById` takes the first match, so `## Project Tasks` would otherwise claim
  # the Turbo Stream target `project-tasks` (or the public page's `entry-12`). GitHub's own prefix,
  # so an id or link a GitHub README already wrote with it is recognised rather than prefixed
  # twice. markdown_test.rb keeps app/views and app/javascript from using it.
  ANCHOR_PREFIX = "user-content-".freeze
  HEADINGS = %w[h1 h2 h3 h4 h5 h6].freeze

  # A resolver for relative links under one folder, so a text block resolves
  # `[base](models/base.stl)` against the project folder exactly as a README does. `index` maps
  # catalog paths to node ids; `link` turns a node id into a URL and belongs to the caller. Pure
  # path arithmetic on catalog strings (the disk is never touched), kept out of views because
  # Brakeman reads `Pathname.new(<attribute>)` in a template as file access.
  def self.folder_resolver(base_path, index, &link)
    base = Pathname.new(base_path.to_s)
    ->(href) { (id = index[base.join(href).cleanpath.to_s]) && link.call(id) }
  end

  # resolve: ->(href) { url-or-nil }, asked only for a relative href (no scheme, no leading slash,
  # no leading "#"). An absolute `<a href>` is left as written, an absolute `<img src>` becomes its
  # alt text, and a `#fragment` is rewritten into the README's anchor namespace. nil drops the
  # link: an `<a>` unwraps to its text, an `<img>` is removed (a dangling `src` would 404). No
  # block behaves as a block that always returns nil.
  def self.render(text, &resolve)
    html = Kramdown::Document.new(text.to_s, input: "GFM", hard_wrap: false, syntax_highlighter: nil).to_html
    # Always rewritten, even when `resolve` is nil: a relative href with nothing to resolve against
    # is unresolvable, not a live link.
    rewritten = rewrite_fragment(html) { |href| resolve&.call(href) }
    ActionController::Base.helpers.sanitize(rewritten, tags: ALLOWED_TAGS, attributes: ALLOWED_ATTRS)
  end

  class << self
    private

    # "Relative" is defined once, here: no URI scheme and no leading "/". A protocol-relative
    # "//cdn.example/p.png" is absolute by the leading-slash arm, so this one predicate is the
    # whole test.
    def absolute_href?(href) = href.to_s.match?(%r{\A(?:[a-zA-Z][a-zA-Z0-9+.\-]*:|/)})

    # Heading anchors, in one pass over the fragment the caller already parsed (a second parse
    # could disagree about what the document is).
    #
    # An `id` on anything but a heading is removed, not normalized: block IALs and raw HTML put
    # ids on ordinary elements, and an attacker-chosen id is DOM clobbering.
    #
    # The ones kept are namespaced (ANCHOR_PREFIX) after normalizing, so a heading and the `#link`
    # naming it meet at one string from #anchor_slug. Normalizing can merge ids kramdown kept
    # distinct, so a repeat takes `-1`, `-2`, … in tree order; links point at the first, as on
    # GitHub.
    #
    # Not pinned: this pass reads Nokogiri's HTML4 parse while `sanitize` re-parses with HTML5. No
    # known parser-differential shape lets an `id` past this pass.
    def keep_heading_anchors(fragment)
      used = Set.new
      fragment.css("[id]").each do |el|
        next el.remove_attribute("id") unless HEADINGS.include?(el.name)

        slug = anchor_slug(el["id"])
        next el.remove_attribute("id") if slug.empty?

        unique = slug
        n = 0
        unique = "#{slug}-#{n += 1}" while used.include?(unique)
        used << unique
        el["id"] = ANCHOR_PREFIX + unique
      end
    end

    # A task-list checkbox is the one `input` that survives, disabled, with nothing but `type`,
    # `checked` and `disabled` on it. A README is read-only prose, so every box is disabled whatever
    # the author wrote. Any other input is removed outright.
    def keep_task_checkboxes(fragment)
      fragment.css("input").each do |input|
        next input.remove unless input["type"].to_s.casecmp?("checkbox")

        checked = input.has_attribute?("checked")
        input.attribute_nodes.each(&:remove)
        input["type"] = "checkbox"
        input["disabled"] = "disabled"
        input["checked"] = "checked" if checked
      end
    end

    # The one slug function for a heading's id and a link's fragment; two copies would make links
    # that never resolve. Strips a GitHub prefix once so it is never doubled. Empty is a legitimate
    # answer (`!!!`): the heading loses the attribute, the link unwraps to its words.
    def anchor_slug(raw)
      raw.to_s.downcase.delete_prefix(ANCHOR_PREFIX)
         .gsub(ANCHOR_ALPHABET, "-").gsub(/-+/, "-")
         .delete_prefix("-").delete_suffix("-")
    end

    def rewrite_fragment(html)
      fragment = Nokogiri::HTML.fragment(html)
      # Executable elements go with their content, before the sanitizer: it unwraps a disallowed
      # tag, which would turn `<script>alert(1)</script>` into the prose "alert(1)".
      fragment.css("script, style, iframe, object, embed, noscript, template").each(&:remove)
      keep_task_checkboxes(fragment)
      keep_heading_anchors(fragment)

      fragment.css("a[href]").each do |a|
        href = a["href"].to_s
        # An in-document link is rewritten into the README namespace, never resolved: its fragment
        # goes through the same #anchor_slug and prefix as the heading it names. A bare `#` is left
        # as written (the top of the page); a fragment that normalizes to nothing unwraps.
        if href.start_with?("#")
          next if href == "#"

          slug = anchor_slug(href.delete_prefix("#"))
          if slug.empty?
            unwrap_link(a)
          else
            a["href"] = "##{ANCHOR_PREFIX}#{slug}"
          end
          next
        end
        next if absolute_href?(href)

        if (target = yield(href))
          a["href"] = target
        else
          unwrap_link(a)
        end
      end

      fragment.css("img[src]").each do |img|
        src = img["src"].to_s
        # An absolute image becomes its alt text; an absolute link is left alone, deliberately. A
        # link is an outbound reference the reader chooses to follow; an `<img>` is fetched by the
        # browser on render, so a hotlinked one on a public page is a tracking pixel, and the CSP's
        # `img-src` would block it anyway.
        #
        # A Text node, never `img.replace(alt)` with a String: Nokogiri parses a String as markup,
        # and this runs after the executable elements were removed, so an alt holding `<script>`
        # would re-inject one.
        if absolute_href?(src)
          alt = img["alt"].to_s
          alt.empty? ? img.remove : img.replace(Nokogiri::XML::Text.new(alt, img.document))
          next
        end

        if (target = yield(src))
          img["src"] = target
        else
          img.remove # no text to fall back to
        end
      end

      fragment.to_html
    end

    # Unwrap as a Text node, never `a.replace(a.text)`: `a.text` is decoded, and a String
    # replacement is parsed as markup, so escaped `&lt;strong&gt;` text would come back as a live
    # element. One method for both callers so neither drifts back to the String form.
    def unwrap_link(a) = a.replace(Nokogiri::XML::Text.new(a.text, a.document)) # drop the link, keep the words
  end
end
