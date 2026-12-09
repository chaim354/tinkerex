# Which viewer a file's page gets, and the Gerber layer list one of them needs. Shared by
# FilesController#show and Public::Files::ViewState so both pages give one answer (§14a's
# one-condition-two-answers rule). A concern rather than a superclass because the two controllers
# descend from different bases on purpose (§14d).
#
# The extension constants live here and FilesController aliases them: constant lookup inside a
# module method is lexical, so #preview_kind resolves only FilePreview's names. The aliases must be
# the same objects, never second literals: architecture_invariants_test.rb asserts identity.
module FilePreview
  extend ActiveSupport::Concern

  # Extensions whose page offers the Measure view: the formats a geometry payload can be built for.
  # Written out, not derived from `Registry` or `payload_revision`, because every renderer answers
  # those and they only say a thumbnail exists. A test renders each entry with kind: "geometry".
  MEASURABLE_EXTS = %w[lbrn lbrn2 mage dxf svg].freeze

  # KiCad files, rendered client-side by KiCanvas. Written out because neither extension passes
  # `EXT_RE`, so neither can have a `FileAttachment::ROLE_BY_EXT` entry (files-preview.md); being
  # outside it also keeps them out of the thumbnail poll and the type-filter chips.
  KICANVAS_EXTS = %w[kicad_sch kicad_pcb].freeze

  # Gerber layers, drill files and `.gbrjob`, rendered client-side by tracespace. Derived from the
  # `pcb` role, never written out: every one passes `EXT_RE`, and a second list would let filing,
  # the chips and this branch disagree about what a board's files are (§14d). `GerberArchive` reads
  # it too, to pick a zip's layer members. `.freeze` is on the result because `select` and `keys`
  # return new, unfrozen objects.
  GERBER_EXTS = FileAttachment::ROLE_BY_EXT.select { |_ext, role| role == "pcb" }.keys.freeze

  # Excel workbooks, shown as an editable grid. Derived from the role for GERBER_EXTS' reason.
  SPREADSHEET_EXTS = FileAttachment::ROLE_BY_EXT.select { |_ext, role| role == "spreadsheet" }.keys.freeze

  private

  # `[kind, layers, single]`: which viewer the page gets and, for a board, what it draws. Both file
  # pages ask this. It never reads the session, because the public page asks too (§14d).
  #
  # A zip is a board when its contents say so; it is the one kind decided by a read rather than by
  # name. `preview_kind` stays name-only (files-preview.md). The kind is final when this returns.
  #
  # `layers` is nil for every other kind, so the view and this method cannot disagree about whether
  # there is a Gerber on the page. A refused URL is an absent layer on all three arms: `[{ url: nil }]`
  # is not empty, and a viewer handed it draws board chrome around a layer that does not exist.
  #
  # `single` is its own fact, never the size of the list: a folder with one layer beside a job file
  # would otherwise lose its Top/Bottom toggle. A job file and an archive are never single.
  #
  # The 3MF manifest and the `colors`/`unit_factor` defaults stay in the templates on purpose.
  def viewer_for(user:, node:, url:)
    archive = GerberArchive.for(user:, node:)
    kind = archive ? :gerber : preview_kind(node.name)
    layers =
      if archive
        href = url.call(node)
        [ href && helpers.gerber_archive_entry(name: node.name, url: href, members: archive.stacked) ].compact
      elsif kind == :gerber
        gerber_layers_for(user:, node:, url:)
      end
    [ kind, layers, kind == :gerber && !archive && !gerber_job?(node.name) ]
  end

  def gerber_job?(name) = File.extname(name).downcase.delete(".") == "gbrjob"

  # What gerber_controller.js fetches: `[{ name:, url: }]`, name-ordered.
  #
  # An ordinary layer is only itself, even when its folder holds the rest of the board: the page
  # shows the file it is named for. A `.gbrjob` is the exception, because it is not a layer but JSON
  # naming the set; its layers are the siblings it names, or every pcb sibling when it names none
  # here. The manifest itself is never in the list: tracespace would parse it into a junk layer.
  #
  # `user` is the node's owner, not the requester, because a visitor has no library to resolve
  # against. `url` is the caller's, because the two pages' byte routes differ and the public one
  # must drop a sibling the project does not publish (by answering nil). It takes the node because
  # tracespace reads a layer's type from the name's extension.
  def gerber_layers_for(user:, node:, url:)
    return [ gerber_layer_for(node, url) ].compact unless gerber_job?(node.name)

    listed = GerberSets.job_layer_names(user:, node:)
    # Bounded by FLAT_LIMIT like every directory read on the file controller. Read through
    # `FilesController::` at call time, never aliased at load time: FLAT_LIMIT is declared below
    # `include FilePreview`, so a load-time alias raises NameError when the controller loads first.
    siblings = user.nodes.present.where(parent_node_id: node.parent_node_id, kind: "file")
                   .order(:name).limit(FilesController::FLAT_LIMIT).to_a
                   .select { |n| GERBER_EXTS.include?(File.extname(n.name).downcase.delete(".")) }
                   .reject { |n| gerber_job?(n.name) }
    named = listed ? siblings.select { |n| listed.include?(n.name) } : siblings
    named = siblings if named.empty?
    named.sort_by(&:name).filter_map { |n| gerber_layer_for(n, url) }
  end

  # nil when the caller's `url` refuses this node (the public side's `permits?` arm).
  def gerber_layer_for(node, url)
    href = url.call(node)
    href && { name: node.name, url: href }
  end

  # Branch order matters where noted.
  def preview_kind(name)
    ext = File.extname(name).downcase.delete(".")
    # Before :image, which .svg would otherwise take. Measure replaces a raster render on arrival
    # because its drawing is a vector that fills the stage; the picture stays one click away.
    return :measure if MEASURABLE_EXTS.include?(ext)

    # The browser's list, not the role: a `.heic` is an image by role but Chrome cannot show it, so
    # it falls through to :thumbnail. Before :thumbnail: the Registry renders png and friends too,
    # and the page should show the picture itself.
    return :image if FileAttachment.inline_image?(name)
    # Before :thumbnail: the page embeds the whole PDF, while Registry also thumbnails page 1.
    return :pdf   if ext == "pdf"
    # The browser's list, like :image. No renderer is registered for these.
    return :video if FileAttachment.inline_video?(name)
    return :kicanvas if KICANVAS_EXTS.include?(ext)
    # Before :text: a Gerber layer is ASCII and `.gbrjob` is JSON, and the render is the page, not
    # the source. (The `pcb` role is also kept out of TEXT_ROLES, which is the real guard.)
    return :gerber if GERBER_EXTS.include?(ext)
    # A workbook is a zip of XML with no text role and no renderer; without this it would be :other.
    return :spreadsheet if SPREADSHEET_EXTS.include?(ext)
    # Derived from the one vocabulary (§14d); add extensions in ROLE_BY_EXT, not here. Must stay
    # below the branches above: an .svg is a text file too, and those branches own its page.
    return :text  if FileAttachment.text?(name)
    # Formats the browser parses itself get the client-side 3D viewer, with the thumbnail as its
    # poster. Derived from the same constant ModelsController#show uses, so the file page and the
    # model page agree on what is viewable. Before :thumbnail: the Registry renders stl, 3mf and
    # step too, and below it every such page would be a static picture with no viewer.
    return :model3d if FileAttachment::VIEWABLE_3D_EXTS.include?(ext)
    # A server-side thumbnail for a format the browser cannot display raw.
    return :thumbnail if Previews::Registry.for(ext)
    :other
  end
end
