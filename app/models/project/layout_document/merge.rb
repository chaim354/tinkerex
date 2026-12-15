# The two doors in, #parse (pasted YAML) and #from_draft (the browser's JSON), and the one merge
# both share with every per-entry rule. One algorithm, so one file.
#
# Nested inside `class Project::LayoutDocument`, not `module Project::LayoutDocument::…`: the
# methods read the document's constants by bare name, and constant lookup is lexical.
class Project::LayoutDocument
  module Merge
    # --- parse: YAML text in ---------------------------------------------------------------------

    # `base:` is the browser's draft when Apply supplies one (already validated through
    # #from_draft), so an unsaved hide survives an Apply whose text does not name that panel. nil
    # means the saved layout.
    def parse(text, base: nil)
      text = text.to_s
      return failure("The layout is over #{MAX_BYTES / 1024} KB.") if text.bytesize > MAX_BYTES

      data = begin
        Psych.safe_load(text, permitted_classes: [], aliases: false)
      rescue Psych::Exception, Psych::SyntaxError => e
        line = e.respond_to?(:line) ? e.line : nil
        column = e.respond_to?(:column) ? e.column : nil
        problem = e.respond_to?(:problem) ? e.problem : e.message
        return failure(line ? "Line #{line}, column #{column}: #{problem}." : "The layout text did not parse: #{problem}.")
      end
      return failure("The layout must be a mapping with `layout` and `panels`.") unless data.is_a?(Hash)

      version = data["layout"]
      # `Numeric`, not `Integer`: `layout: 2.0` is a newer document too, and deserves the "newer
      # than this server" message.
      if version.is_a?(Numeric) && version > VERSION
        return failure("`layout: #{version}` is newer than this server, which reads version #{VERSION}.")
      end
      return failure("`layout: #{VERSION}` is required at the top.") unless version == VERSION

      unknown = data.keys.map(&:to_s) - %w[layout page panels]
      return failure("Unknown key “#{unknown.first}” at the top level.") if unknown.any?
      return failure("`panels` must be a list.") unless data["panels"].is_a?(Array)
      if data.key?("page") && !data["page"].is_a?(Hash)
        return failure("`page` must be a mapping with `cover`.")
      end

      merge(data["panels"], :yaml, base, page: data["page"])
    end

    # --- from_draft: the browser's JSON in ----------------------------------------------------------

    def from_draft(hash)
      return failure("Not a layout draft.") unless hash.is_a?(Hash) && hash["panels"].is_a?(Array)
      return failure("Not a layout draft.") if hash.key?("page") && !hash["page"].is_a?(Hash)

      merge(hash["panels"], :draft, nil, page: hash["page"])
    end

    private

    def failure(message) = Result.new(draft: draft, notes: [], errors: [ message ])

    # The merge, shared by both doors. `source` says how an entry names its panel: `:yaml` by
    # `panel:`/`folder:` (names), `:draft` by `key`. Everything after the key is one code path.
    def merge(raw_entries, source, base = nil, page: nil)
      notes, errors = [], []
      base_draft = base || draft
      current = base_draft["panels"].to_h { |e| [ e["key"], e ] }
      listed = []
      # The new-key counter starts above the base draft's own `new-` keys, or a pasted block would
      # take an unsaved block's key and merge with it.
      next_new = next_new_index(current.keys)

      raw_entries.each_with_index do |raw, i|
        n = i + 1
        unless raw.is_a?(Hash)
          errors << "Entry #{n} is not a mapping."
          next
        end
        raw = raw.to_h { |k, v| [ k.to_s, v ] }
        key, kind = source == :yaml ? key_from_yaml(raw, n, notes, errors, current, -> { next_new += 1 }) : key_from_draft(raw, n, notes, errors)
        next unless key

        # The attribute check comes before the duplicate guard, so an entry that is both a repeat
        # and misspelled reports both in one round trip. A tab has its own check:
        # `BLOCK_FIELDS.fetch("tab")` would raise, and "unknown attribute" is the wrong sentence
        # for an attribute refused only on tabs.
        if kind == "tab"
          unknown = raw.keys - (source == :yaml ? %w[tab id] : %w[key kind name])
          errors << "Entry #{n}: a tab takes only a name (“#{unknown.first}” is not allowed)." if unknown.any?
        else
          allowed = if kind
            (source == :yaml ? %w[block id] : %w[key kind]) + BLOCK_COMMON + BLOCK_FIELDS.fetch(kind)
          else
            (source == :yaml ? %w[panel folder] : %w[key]) + ATTRIBUTES
          end
          unknown = raw.keys - allowed
          errors << "Entry #{n}: unknown attribute “#{unknown.first}”." if unknown.any?
        end
        if listed.any? { |k, _| k == key }
          errors << "Entry #{n} names #{label(key)} a second time."
          next
        end
        if kind == "tab"
          base_entry = current[key] || { "key" => key, "kind" => "tab", "name" => nil }
          listed << [ key, apply_tab(base_entry, raw, source, n, errors) ]
        else
          base_entry = current[key] || { "key" => key, "kind" => kind, "hidden" => false, "width" => Project::Kind.default_width(key, block_kind: kind) }
          if kind
            listed << [ key, apply_block(base_entry, raw, kind, n, notes, errors, new_block: current[key].nil?) ]
          else
            listed << [ key, apply(base_entry, raw, key, n, notes, errors) ]
          end
        end
      end
      page_out = merge_page(base_draft["page"], page, notes, errors)
      return Result.new(draft: draft, notes: notes, errors: errors) if errors.any?

      ordered = listed.map(&:last) + (current.keys - listed.map(&:first)).map { |k| current[k] }
      # The cap is counted on the result, not the text: blocks the text does not mention keep their
      # place. An error, never a truncation; which blocks to drop is not ours to pick. Count by
      # block kind by name: a tab carries a `kind` too, and an exclusion (`!= "tab"`) would leak
      # the next entry kind the same way.
      if ordered.count { |e| ProjectBlock::KINDS.include?(e["kind"]) } > ProjectBlock::CAP
        return Result.new(draft: draft, notes: notes, errors: [ "That would leave more than #{ProjectBlock::CAP} blocks on the page." ])
      end
      # Two checks on the result, for the block cap's reason. Names compare ignoring case because
      # the slug and the match by name both do.
      tabs = ordered.select { |e| e["kind"] == "tab" }
      if (dup = tabs.map { |e| e["name"].to_s.downcase }.tally.find { |_, c| c > 1 })
        # The name as the maker wrote it, not the downcased key the tally grouped on.
        as_written = tabs.find { |e| e["name"].to_s.downcase == dup.first }["name"]
        return Result.new(draft: draft, notes: notes, errors: [ "Two tabs are named “#{as_written}”; tab names must differ." ])
      end
      if tabs.size > Project::Kind::TAB_CAP
        return Result.new(draft: draft, notes: notes, errors: [ "This page can hold #{Project::Kind::TAB_CAP} tabs; this would leave #{tabs.size}." ])
      end
      Result.new(draft: { "layout" => VERSION, "page" => page_out, "panels" => ordered }, notes: notes, errors: errors)
    end

    # `[key, kind]`, with `kind` nil for a panel or a folder — the one place a block entry is told
    # apart from an arrangement entry, so everything after it is one code path.
    def key_from_yaml(raw, n, notes, errors, current, allocate)
      named = %w[panel folder block tab].select { |k| raw.key?(k) }
      if named.size > 1
        errors << "Entry #{n} names more than one of `panel`, `folder`, `block` and `tab`; use one."
        return nil
      end
      if raw.key?("tab")
        # By id, then by name, then new. `current` is the base draft, so an unsaved tab is
        # matchable by name too.
        id = raw["id"].to_s
        return [ Project::Kind.tab_key(id), "tab" ] if id.present? && current[Project::Kind.tab_key(id)]&.dig("kind") == "tab"

        name = text(raw["tab"])
        twin = name.empty? ? nil : current.values.find { |e| e["kind"] == "tab" && e["name"].to_s.casecmp?(name) }
        return [ twin["key"], "tab" ] if twin

        return [ Project::Kind.tab_key("new-#{allocate.call}"), "tab" ]
      end
      if raw.key?("block")
        kind = raw["block"].to_s
        unless ProjectBlock::KINDS.include?(kind)
          errors << "Entry #{n}: unknown block kind “#{kind}”."
          return nil
        end
        # An id this project knows updates; anything else creates. The kind must match too, or a
        # colliding id from another project's layout would rewrite an unrelated block.
        id = raw["id"].to_s
        known = id.present? && current.key?(Project::Kind.block_key(id)) && current[Project::Kind.block_key(id)]["kind"] == kind
        return [ known ? Project::Kind.block_key(id) : Project::Kind.block_key("new-#{allocate.call}"), kind ]
      end
      if raw.key?("panel")
        key = raw["panel"].to_s
        return [ key, nil ] if Project::PANELS.include?(key)
        return retired(key, notes) if RETIRED_PANELS.key?(key)

        errors << "Entry #{n}: unknown panel “#{key}”."
        return nil
      end
      if raw.key?("folder")
        name = raw["folder"].to_s
        id = @names.key(name)
        return [ Project::Kind.folder_key(id), nil ] if id && @layout.order.include?(Project::Kind.folder_key(id))

        notes << "This project has no folder named “#{name}”; that entry was skipped."
        return nil
      end
      errors << "Entry #{n} names none of `panel`, `folder`, `block` or `tab`."
      nil
    end

    def key_from_draft(raw, n, notes, errors)
      key = raw["key"].to_s
      if @layout.tab?(key)
        # A `new-` key is the browser's own; any other tab key must be one of this layout's, so a
        # posted `tab:<invented>` is refused, not created.
        return [ key, "tab" ] if raw["kind"].to_s == "tab" && (new_key?(key) || @layout.order.include?(key))

        errors << "Entry #{n}: unknown tab “#{key}”."
        return nil
      end
      if @layout.block?(key)
        kind = raw["kind"].to_s
        unless ProjectBlock::KINDS.include?(kind)
          errors << "Entry #{n}: unknown block kind “#{kind}”."
          return nil
        end
        # A `new-` key has no row yet; any other block key must be a block of this project, of this
        # kind, so the draft can never name a row the layout does not know.
        return [ key, kind ] if new_key?(key) || @layout.block_kind(key) == kind

        errors << "Entry #{n}: unknown block “#{key}”."
        return nil
      end
      return [ key, nil ] if @layout.order.include?(key)
      return retired(key, notes) if RETIRED_PANELS.key?(key)

      if @layout.folder?(key)
        # A folder renamed on disk mid-edit (share/s3 mint a new dir id on rename) left the
        # vocabulary between the page render and this Save.
        notes << "A folder changed on disk while you were editing; its panel keeps its defaults."
      else
        errors << "Entry #{n}: unknown panel “#{key}”."
      end
      nil
    end

    # A key the browser minted for a block or tab that Save has not keyed yet. One counter over
    # both prefixes, so a block and a tab never both allocate 1. Save turns each into a real key.
    NEW_KEY = /\A(?:block|tab):new-(\d+)\z/

    # Skips a RETIRED_PANELS key: one note however many entries name it, and no key to resolve.
    def retired(key, notes)
      notes << RETIRED_PANELS.fetch(key) unless notes.include?(RETIRED_PANELS.fetch(key))
      nil
    end
    def next_new_index(keys) = keys.filter_map { |k| k[NEW_KEY, 1]&.to_i }.max || 0

    # An attribute given replaces; one absent keeps `base`'s value. A given blank title or intro
    # clears it. `hidden: true` on an always-shown panel is a note, never an error, because a
    # shared layout may reasonably carry it.
    def apply(base, raw, key, n, notes, errors)
      e = base.dup
      if raw.key?("title")
        title = text(raw["title"])
        errors << "Entry #{n}: the title is over #{Project::Kind::TITLE_MAX} characters." if title.length > Project::Kind::TITLE_MAX
        if title.empty?
          e.delete("title")
        else
          e["title"] = title
        end
      end
      if raw.key?("intro")
        intro = text(raw["intro"])
        errors << "Entry #{n}: the intro is over #{Project::Kind::INTRO_MAX} characters." if intro.length > Project::Kind::INTRO_MAX
        if intro.empty?
          e.delete("intro")
        else
          e["intro"] = intro
        end
      end
      if raw.key?("width")
        width = raw["width"].to_s
        if Project::Kind::WIDTHS.include?(width)
          e["width"] = width
        else
          errors << "Entry #{n}: width must be full or half."
        end
      end
      # A nil `view` is skipped, not an error: a draft may carry `"view": null` for a panel that
      # offers none. Accepted cost: a hand-typed bare `view:` silently does nothing.
      if raw.key?("view") && !raw["view"].nil?
        view = raw["view"].to_s
        offered = Project::Kind.offered_views(key)
        if offered.empty?
          errors << "Entry #{n}: #{label(key)} has no view."
        elsif offered.include?(view)
          e["view"] = view
        else
          errors << "Entry #{n}: #{label(key)} does not offer the #{view} view."
        end
      end
      if raw.key?("hidden")
        hidden = raw["hidden"]
        if [ true, false ].include?(hidden)
          if hidden && Project::Kind::ALWAYS.include?(key)
            notes << "#{label(key)} is always shown; `hidden` was ignored."
            e["hidden"] = false
          else
            e["hidden"] = hidden
          end
        else
          errors << "Entry #{n}: hidden must be true or false."
        end
      end
      e
    end

    # A block's attributes, the same merge rule as #apply: given replaces, absent keeps, blank
    # clears. A file the folder does not hold is an error for a new block (it would have no file)
    # and a note for an existing one (it keeps its own).
    #
    # Fields are checked here and again in ProjectBlock: this gives the answer in the entry's own
    # words, the model is the lock no door can bypass. Neither is redundant.
    def apply_block(base, raw, kind, n, notes, errors, new_block:)
      e = base.dup
      e["kind"] = kind
      if raw.key?("width")
        width = raw["width"].to_s
        if Project::Kind::WIDTHS.include?(width)
          e["width"] = width
        else
          errors << "Entry #{n}: width must be full or half."
        end
      end
      if raw.key?("hidden")
        if [ true, false ].include?(raw["hidden"])
          e["hidden"] = raw["hidden"]
        else
          errors << "Entry #{n}: hidden must be true or false."
        end
      end
      case kind
      when "text"
        set_text(e, raw, "heading", ProjectBlock::HEADING_MAX, n, errors, "the heading")
        if raw.key?("body")
          # Stripped, never collapsed, unlike every other text here: the body is Markdown and its
          # blank lines separate its paragraphs.
          body = raw["body"].to_s.strip
          errors << "Entry #{n}: the body is over #{ProjectBlock::BODY_MAX / 1024} KB." if body.bytesize > ProjectBlock::BODY_MAX
          body.empty? ? e.delete("body") : e["body"] = body
        end
        errors << "Entry #{n}: a text block needs a heading or a body." if e["heading"].blank? && e["body"].blank?
      when "link"
        if raw.key?("url")
          url = text(raw["url"])
          # Capped here too: a posted draft has no byte cap of its own (only pasted text does), so
          # otherwise the model would answer at Save instead of the entry that named it.
          errors << "Entry #{n}: the url is over #{ProjectBlock::URL_MAX} characters." if url.length > ProjectBlock::URL_MAX
          if url.match?(ProjectBlock::URL_FORMAT)
            e["url"] = url
          else
            errors << "Entry #{n}: url must be an http or https URL."
          end
        end
        set_text(e, raw, "title", ProjectBlock::HEADING_MAX, n, errors, "the title")
        set_text(e, raw, "line", ProjectBlock::LINE_MAX, n, errors, "the line")
        # A new link with no `url:` at all; the branch above answers only a url that was given.
        errors << "Entry #{n}: url must be an http or https URL." if e["url"].blank? && !raw.key?("url")
        errors << "Entry #{n}: a link needs a title." if e["title"].blank?
      when "image"
        if raw.key?("file")
          # A node id from the browser or a path from the YAML, in one lookup.
          given = raw["file"].to_s
          node_id = @images.key?(given) ? given : @paths[given]
          if node_id
            e["file"] = node_id
          elsif new_block
            errors << "Entry #{n}: no image at “#{given}” in the project folder."
          else
            notes << "No image at “#{given}” in the project folder; the block keeps its picture."
          end
        end
        set_text(e, raw, "caption", ProjectBlock::LINE_MAX, n, errors, "the caption")
        errors << "Entry #{n}: an image block needs a file." if e["file"].blank?
      when "file"
        # The image arm's lookup, against every file in the folder.
        if raw.key?("file")
          given = raw["file"].to_s
          node_id = @files.key?(given) ? given : @file_paths[given]
          if node_id
            e["file"] = node_id
          elsif new_block
            errors << "Entry #{n}: no file at “#{given}” in the project folder."
          else
            notes << "No file at “#{given}” in the project folder; the block keeps its file."
          end
        end
        set_text(e, raw, "heading", ProjectBlock::HEADING_MAX, n, errors, "the heading")
        errors << "Entry #{n}: a file block needs a file." if e["file"].blank?
      end
      e
    end

    # A tab's one attribute. The name is always given (the `tab:` value or the draft's `name`), so
    # there is no absent-keeps arm: blank is an error, never a default.
    def apply_tab(base, raw, source, n, errors)
      name = text(source == :yaml ? raw["tab"] : raw["name"])
      errors << "Entry #{n}: a tab needs a name." if name.empty?
      errors << "Entry #{n}: the tab name is over #{Project::Kind::TAB_NAME_MAX} characters." if name.length > Project::Kind::TAB_NAME_MAX
      { "key" => base["key"], "kind" => "tab", "name" => name.presence }
    end

    def set_text(e, raw, field, max, n, errors, name)
      return unless raw.key?(field)

      value = text(raw[field])
      errors << "Entry #{n}: #{name} is over #{max} characters." if value.length > max
      value.empty? ? e.delete(field) : e[field] = value
    end

    # The page merges like an entry: given replaces, omitted keeps. `raw` nil is a document with no
    # `page` at all, which must leave the project's cover alone.
    def merge_page(base_page, raw, notes, errors)
      out = (base_page || @page).dup
      return out if raw.nil?

      raw = raw.to_h { |k, v| [ k.to_s, v ] }
      # A retired key is skipped with one note before the unknown-key check, as a retired panel is:
      # text this app once exported must still apply.
      raw.keys.each do |key|
        next unless RETIRED_PAGE_KEYS.key?(key)

        raw.delete(key)
        notes << RETIRED_PAGE_KEYS.fetch(key) unless notes.include?(RETIRED_PAGE_KEYS.fetch(key))
      end
      unknown = raw.keys - PAGE_KEYS
      errors << "Unknown key “#{unknown.first}” under `page`." if unknown.any?
      if raw.key?("cover")
        given = raw["cover"]
        # An explicit null clears the cover (the Remove button): the one case where a blank is a
        # value rather than an omission.
        if given.nil? || given.to_s.empty?
          out["cover"] = nil
        else
          node_id = @images.key?(given.to_s) ? given.to_s : @paths[given.to_s]
          if node_id
            out["cover"] = node_id
          else
            notes << "No image at “#{given}” in the project folder; the cover was left as it is."
          end
        end
      end
      out
    end

    def text(value) = value.to_s.gsub(/\s+/, " ").strip

    def label(key)
      # Tabs and blocks have no panel label; they are named by what they are ("Entry 4 names the
      # link block a second time").
      return "the tab" if @layout.tab?(key)
      return "the #{@layout.block_kind(key) || 'new'} block" if @layout.block?(key)

      @layout.folder?(key) ? @names.fetch(@layout.folder_id(key), key) : Project::PANEL_LABELS.fetch(key, key)
    end
  end
end
