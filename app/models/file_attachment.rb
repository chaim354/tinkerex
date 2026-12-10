class FileAttachment < ApplicationRecord
  belongs_to :user
  belongs_to :attachable, polymorphic: true

  # Display order and the source of truth for the vocabulary: the Files page's type filter reads
  # it, and it seeds the per-user filing rules. ROLES derives from the keys so a heading can never
  # name a role the validation would reject.
  ROLE_LABELS = {
    "model"          => "Models",
    "image"          => "Images",
    "instructions"   => "Instructions",
    "document"       => "Documents",
    # A workbook, its own role rather than `document` because `document` is a text role, and an
    # `.xlsx` is a zip. It files into the same `docs/` folder (Project::Folders).
    "spreadsheet"    => "Spreadsheets",
    "vector"         => "Vector",
    "laser"          => "Laser",
    "cad_source"     => "CAD source",
    "code"           => "Code",
    "gcode"          => "G-code",
    # MillMage's editable project, the CNC sibling of `.lbrn2`. It files into the same folder as
    # g-code (`cnc/`) but keeps its own role: a role is also what Model::Intake denies a model and
    # what a panel heading says, so folding it into `gcode` would label it "G-code".
    "cnc_design"     => "CNC design",
    # A PCB's fabrication outputs: Gerber layers, drill files and the `.gbrjob` manifest. "PCB"
    # rather than "Gerber" because the role holds the drill files too.
    "pcb"            => "PCB",
    "source_archive" => "Archives",
    "other"          => "Other"
  }.freeze

  ROLES = ROLE_LABELS.keys.freeze

  # Every extension here must satisfy `FilesController::EXT_RE` (/\A[a-z0-9]{1,8}\z/), because the
  # Files-page filter chips derive from this hash, and an extension the controller drops renders a
  # chip that silently does nothing. `markdown` is at the bound. Pinned by files_helper_test.rb.
  # Add an extension here only (docs/invariants/files-preview.md).
  ROLE_BY_EXT = {
    # 3D models: meshes and the exchange/CAD formats that arrive as finished geometry.
    #
    # A role is where a file files, not whether it renders, which is why this list and
    # VIEWABLE_3D_EXTS are two lists. `fcstd` is viewable but stays `cad_source` (a project you go
    # back and edit; moving it would move real files on the NAS). `svg` is viewable too and stays
    # `vector`: it is the Measure view's page.
    "stl" => "model", "3mf" => "model", "obj" => "model", "step" => "model", "stp" => "model",
    "gltf" => "model", "glb" => "model", "ply" => "model", "off" => "model", "dae" => "model",
    "wrl" => "model", "3ds" => "model", "fbx" => "model", "3dm" => "model", "amf" => "model",
    "iges" => "model", "igs" => "model", "brep" => "model",
    "png" => "image", "jpg" => "image", "jpeg" => "image", "gif" => "image", "webp" => "image", "bmp" => "image",
    # Images by role (they file into images/ and libvips thumbnails them), but not in
    # INLINE_IMAGE_EXTS: no target browser renders them as <img> bytes.
    "heic" => "image", "heif" => "image", "tif" => "image", "tiff" => "image",
    "pdf" => "instructions", "zip" => "source_archive",
    # CNC. `nc`/`tap`/`ngc` are router/mill dialects. They join `gcode` because they are g-code;
    # the cnc/laser folder split is Project::Folders' job.
    "gcode" => "gcode", "gco" => "gcode", "nc" => "gcode", "tap" => "gcode", "ngc" => "gcode",
    # Laser / 2D vector work. `lbrn2` and `lbrn` (LightBurn v2 and v1) are laser: a project with
    # per-layer laser settings, while svg/dxf/ai are drawings you might cut on anything. That
    # distinction is what lets Project::Folders put them in different folders, and it must live in
    # this one vocabulary or the panel headings and the folders disagree.
    "svg" => "vector", "dxf" => "vector", "ai" => "vector",
    "lbrn2" => "laser", "lbrn" => "laser",
    # MillMage. See ROLE_LABELS for why this is not `gcode`.
    "mage" => "cnc_design",
    # Editable CAD sources, as opposed to exported meshes. SolidWorks sits with Fusion: proprietary,
    # no FOSS parser, opened in the tool that made them.
    "scad" => "cad_source", "f3d" => "cad_source", "fcstd" => "cad_source",
    "sldprt" => "cad_source", "sldasm" => "cad_source",
    # Text formats, matching what Previews::Registry and the Files filter already treat as text.
    #
    # `pdf` is not here on purpose: it stays `instructions` because Models::AttachmentsController
    # dispatches ExtractPdfMetadataJob on that exact value.
    "txt" => "document", "md" => "document", "markdown" => "document",
    "json" => "document", "csv" => "document", "tsv" => "document",
    "rst" => "document", "tex" => "document",
    # An Excel workbook, shown as an editable grid. `xlsm`/`xls`/`ods` are deliberately absent: the
    # editor does not read them, and naming them would promise a viewer they do not get.
    "xlsx" => "spreadsheet",
    # Source code, config and build files. `h`/`hpp` sit with c/cpp so one firmware tree stays in
    # one folder. Config and build formats are here rather than `document` because they belong
    # beside the code they configure (`document` files into `docs/`). `log` is an artefact of
    # running the code, not a document someone wrote.
    "c" => "code", "h" => "code", "cpp" => "code", "cc" => "code", "hpp" => "code",
    "ino" => "code", "py" => "code", "rb" => "code", "js" => "code", "ts" => "code",
    "rs" => "code", "go" => "code", "sh" => "code", "lua" => "code", "sql" => "code",
    "html" => "code", "css" => "code", "xml" => "code", "log" => "code",
    "toml" => "code", "ini" => "code", "cfg" => "code", "conf" => "code",
    "yml" => "code", "yaml" => "code", "cmake" => "code",
    # More languages, web source, shell, build, firmware/HDL and `diff`/`patch`, all beside the code
    # they belong to, on the block above's argument.
    #
    # Deliberately absent:
    #   `m`  — ambiguous (Objective-C, MATLAB, Mathematica); a role is a claim about what a file is.
    #   `properties`, `editorconfig`, `gitignore`, `dockerfile`, `kicad_pcb`, `kicad_sch` — they
    #          fail `FilesController::EXT_RE` (too long, or an underscore).
    #   `.env`, `Makefile`, `Dockerfile`, `LICENSE` — no extension at all, so no entry in an
    #          extension table can reach them; that needs a basename rule.
    "java" => "code", "kt" => "code", "swift" => "code", "cs" => "code",
    "php" => "code", "pl" => "code", "jl" => "code", "r" => "code",
    "jsx" => "code", "tsx" => "code", "vue" => "code", "svelte" => "code",
    "bat" => "code", "ps1" => "code", "mk" => "code", "gradle" => "code",
    "asm" => "code", "s" => "code", "v" => "code", "vhd" => "code",
    "diff" => "code", "patch" => "code",
    # PCB fabrication outputs: Gerber layers (the vendor extensions every CAM export uses), the
    # Excellon drill files (`drl`, `xln`) and the `gbrjob` manifest, all one role so a board's set
    # files into one folder (`pcb/`). The job file is `pcb`, not `document`, because it is part of
    # the package a board house is handed.
    #
    # Not a text role, though the files are ASCII: the page that matters is the render, and
    # `FilesController#preview_kind` answers `:gerber` before the text branch. Adding `pcb` to
    # TEXT_ROLES would put a source viewer where the board should be.
    #
    # `.xnc` (a real Excellon extension) is absent only because no library has produced one yet.
    # Adding it is one line here; existing users' filing maps then need a top-up migration.
    # `.gbp` here is the solder-paste layer, not a backup tool's `.gbp`.
    "gbr" => "pcb", "gtl" => "pcb", "gbl" => "pcb", "gts" => "pcb", "gbs" => "pcb",
    "gto" => "pcb", "gbo" => "pcb", "gtp" => "pcb", "gbp" => "pcb", "gko" => "pcb",
    "gm1" => "pcb", "gm2" => "pcb", "gm3" => "pcb", "gp1" => "pcb", "gp2" => "pcb",
    "g1" => "pcb", "g2" => "pcb", "g3" => "pcb", "g4" => "pcb",
    "gd1" => "pcb", "gg1" => "pcb", "drl" => "pcb", "xln" => "pcb", "gbrjob" => "pcb"
  }.freeze

  # Which extensions are pictures, derived from the one vocabulary so a new format needs no second
  # edit (§14d). Read by the `photo_of` picker. The picker's filter is a convenience, never the
  # refusal: Files::LinksController asks `role_for` again on the server.
  IMAGE_EXTS = ROLE_BY_EXT.filter_map { |ext, role| ext if role == "image" }.freeze

  # What the top bar's upload calls a model when it decides whether a zip unpacks
  # (lib/zip_unpack.js). Derived, like IMAGE_EXTS, so a new model extension needs no second edit.
  MODEL_EXTS = ROLE_BY_EXT.filter_map { |ext, role| ext if role == "model" }.freeze

  # What a browser can show as `<img>` bytes, which is not the `image` role: `.heic`/`.tif` are
  # images by role that no target browser renders inline, while `ico` renders inline and is
  # nobody's image. Anything that embeds raw bytes must ask this, not the role, or a `.heic` cover
  # renders broken.
  INLINE_IMAGE_EXTS = %w[png jpg jpeg gif webp bmp ico].freeze

  def self.inline_image?(name)
    INLINE_IMAGE_EXTS.include?(File.extname(name.to_s).downcase.delete("."))
  end

  # What a browser can play in a `<video>` element, asked by the file page's :video branch. Like
  # INLINE_IMAGE_EXTS it is a question about the browser, not a role, so these keep the `other`
  # role and nothing moves on the NAS.
  #
  # `.mov` is deliberately absent: whether a browser plays one depends on the codec inside, so a
  # player on every `.mov` page would promise a picture many visitors cannot see. FileDelivery's
  # inline allowlist names the same content types; file_attachment_test.rb pins that they agree.
  INLINE_VIDEO_EXTS = %w[mp4 m4v webm].freeze

  def self.inline_video?(name)
    INLINE_VIDEO_EXTS.include?(File.extname(name.to_s).downcase.delete("."))
  end

  # The image formats a camera writes. A tile of one is cropped to fill its stage (`.thumb.photo`);
  # other images keep `contain`, being more often screenshots, renders or scans. A display choice
  # only: the role stays "image", and this must stay a subset of IMAGE_EXTS
  # (file_attachment_test.rb). A literal, not an intersection: `IMAGE_EXTS & %w[...]` is a subset by
  # construction, so the test could never fail and a typo would vanish silently.
  PHOTO_EXTS = %w[jpg jpeg heic heif].freeze

  def self.photo?(name) = PHOTO_EXTS.include?(File.extname(name.to_s).delete(".").downcase)

  # The `document`-role extensions whose file page offers a rendered view beside the source
  # (MarkdownFile). A display subset, never a second vocabulary: the role stays `document`, and
  # file_attachment_test.rb asserts each is a document. A literal for PHOTO_EXTS's reason.
  # `.txt`, `.rst` and `.tex` are deliberately absent: nothing renders them.
  MARKDOWN_EXTS = %w[md markdown].freeze

  def self.markdown?(name)
    ext = File.extname(name.to_s).delete(".").downcase
    MARKDOWN_EXTS.include?(ext) && ROLE_BY_EXT[ext] == "document"
  end

  # The `code`-role extensions whose file page offers a rendered view (the page itself, in the
  # sandboxed frame; HtmlSandbox). A display subset like MARKDOWN_EXTS. `.htm` is deliberately
  # absent: it has no role, and giving it one would move every `.htm` on the NAS into `code/`.
  HTML_EXTS = %w[html].freeze

  def self.html?(name)
    ext = File.extname(name.to_s).delete(".").downcase
    HTML_EXTS.include?(ext) && ROLE_BY_EXT[ext] == "code"
  end

  # Every extension the 3D viewer can open: the one list, read by both doors that offer it
  # (`FilesController#preview_kind` and `ModelsController#show`), so they cannot disagree (§14d).
  #
  # The shipped online-3d-viewer importers' own set, minus four deliberate absences:
  #
  #   `ifc`  — its importer is web-ifc, MPL-2.0, which bin/build-o3dv does not ship (§9).
  #   `svg`  — viewable, but `.svg` is the Measure view's page and `preview_kind` answers
  #            `:measure` first; listing it here would state a claim the ordering overrides.
  #   `bim`  — not a maker format.
  #   `brp`  — upstream's alias for `brep`. One spelling per format: F3D reads `brep` only, so a
  #            `.brp` would have no server thumbnail.
  #
  # The CAD entries need the wasm importers under `public/o3dv/<version>/`; a deployment missing
  # them shows the thumbnail poster for those rather than a broken page.
  VIEWABLE_3D_EXTS = %w[
    stl 3mf obj gltf glb ply off dae wrl 3ds fbx 3dm amf step stp iges igs brep fcstd
  ].freeze

  # Roles whose files are text a browser can display as source. The one list FilesController
  # consults (§14d: a second table drifts silently).
  #
  # `instructions` is deliberately absent: the page embeds the browser's own PDF viewer. The guard
  # asserts on this constant (file_attachment_test.rb), because the `:pdf` branch returns first and
  # a test through preview_kind would stay green.
  TEXT_ROLES = %w[document code gcode].freeze

  # Extensions whose files are text although their role is not a text role: role and content type
  # are two questions. `scad` is `cad_source` for filing (it belongs in `cad/`) and plain source for
  # viewing. Adding `cad_source` to TEXT_ROLES would render binary `.f3d`/`.sldprt` as text, and a
  # per-extension branch in `preview_kind` would be a second vocabulary.
  #
  # Keep it small: each entry claims a role's files are mostly not text while this extension's are.
  # If it grows past a handful, the role table is what is wrong.
  TEXT_EXTS = %w[scad].freeze

  # Text files with no extension at all, matched on the whole basename, downcased (which covers
  # `Makefile` and `makefile`). `File.extname("LICENSE")` and `File.extname(".gitignore")` are both
  # `""`, so no extension table can reach these.
  #
  # A separate axis from TEXT_EXTS ("this role is not text but this extension is"); both live here,
  # beside ROLE_BY_EXT, which is what §14d's one-vocabulary rule requires: one place.
  #
  # This gives them no role, deliberately: `role_for("LICENSE")` stays "other". Making it a
  # `document` would move it into `docs/` on the user's NAS, a change to their files rather than a
  # preview.
  TEXT_BASENAMES = %w[
    license licence copying notice patents authors contributors credits maintainers owners
    readme changelog changes history news todo install usage manifest version
    makefile gnumakefile dockerfile containerfile rakefile gemfile guardfile procfile
    justfile vagrantfile brewfile capfile
    .gitignore .gitattributes .gitmodules .gitkeep .dockerignore .editorconfig .clang-format
    .clang-tidy .npmrc .nvmrc .ruby-version .node-version .prettierrc .eslintrc .babelrc
  ].freeze

  # Every extension this app considers text: the text roles' extensions plus TEXT_EXTS, derived so
  # the members cannot disagree. `Previews::TextThumb::EXTENSIONS` is this constant, so the page's
  # source viewer and the grid's thumbnail answer the same question from one table;
  # renderer_contract_test.rb then catches any renderer that claims a text extension.
  TEXT_EXTENSIONS = (ROLE_BY_EXT.select { |_ext, role| TEXT_ROLES.include?(role) }.keys + TEXT_EXTS)
                    .uniq.sort.freeze

  # Is this filename's content text? The one definition, asked by `preview_kind` and the TextThumb
  # registration alike.
  #
  # Extension first, then basename; a name cannot satisfy both, since anything in TEXT_BASENAMES
  # has no extension. A name in neither is false: an extensionless binary rendered as text is
  # mojibake.
  def self.text?(name)
    TEXT_EXTENSIONS.include?(File.extname(name.to_s).downcase.delete(".")) ||
      TEXT_BASENAMES.include?(File.basename(name.to_s).downcase)
  end

  # Best-effort role from a filename's extension; unknown -> "other".
  def self.role_for(name)
    ROLE_BY_EXT.fetch(File.extname(name.to_s).downcase.delete("."), "other")
  end

  # Destroy the rows that point at a node gone for good, past the grace window
  # (FileAttachment::Reaper). -> the number of rows changed.
  def self.reap_all!(grace: Reaper::GRACE, dry_run: false) = Reaper.reap_all!(grace:, dry_run:)
  def self.reap!(user, grace: Reaper::GRACE, dry_run: false) = Reaper.reap!(user, grace:, dry_run:)

  # The one owner of "stored roles follow this vocabulary". `role` is written with the row, so a
  # row written before ROLE_BY_EXT learned its extension says `other`. This re-reads one user's
  # `other` rows against today's table and rewrites those it now names, so widening the table needs
  # no data migration. ClassifyAttachmentRolesJob runs it daily; `rake maker:classify_roles` on
  # demand. -> rows rewritten.
  #
  # `other` is the only value it touches: it means "nothing classified this name". Every other value
  # may be a decision (the photo door's `image`, a v1 client's posted role) and is never rewritten.
  # A re-classification or an extension removed from the table still needs a migration.
  #
  # The name is read off the row's own user's node (node_ids are unique per user), and a row whose
  # node is gone drops out of the join. Zero writes in steady state. `update_all` skips the
  # inclusion validation, safe only while every ROLE_BY_EXT value is in ROLES;
  # file_attachment_classify_test.rb asserts every rewritten row still validates.
  def self.classify_unclassified!(user)
    unclassified = user.file_attachments.where(role: "other")
    names = unclassified.joins("JOIN nodes ON nodes.user_id = file_attachments.user_id " \
                               "AND nodes.node_id = file_attachments.node_id")
                        .pluck("file_attachments.id", "nodes.name")
    names.group_by { |_id, name| role_for(name) }.except("other")
         .sum { |role, rows| unclassified.where(id: rows.map(&:first)).update_all(role:) }
  end

  # LightBurn and MillMage write a rescue copy beside a project as `<stem>_backup.<ext>`. They stay
  # in the library; a project's Files panel just should not put them at eye level.
  #
  # Both halves are required: the extension keeps a user's own `battery_backup.stl` from being
  # treated as one. A separate list from the roles, because the question is the vendor's naming
  # convention, not a role.
  BACKUP_EXTS = %w[lbrn lbrn2 mage].freeze
  BACKUP_SUFFIX = "_backup".freeze

  def self.backup?(name)
    base = File.basename(name.to_s).downcase
    ext = File.extname(base).delete(".")
    return false unless BACKUP_EXTS.include?(ext)

    File.basename(base, ".#{ext}").end_with?(BACKUP_SUFFIX)
  end

  validates :node_id, presence: true
  # Not an enum: it would define a scope named `model`, and a per-row `image?` that asks the role
  # beside class-level predicates (`inline_image?`, `photo?`) that ask the filename.
  validates :role, inclusion: { in: ROLES }
  validate :node_belongs_to_user, if: :will_save_change_to_node_id?

  private

  # CLAUDE.md §14d. Web doors already resolve the node through `current_user`; this covers the v1
  # API. The bulk `insert_all` doors (Project::Intake, Project::Attacher#attach_bundle,
  # Model::Intake) skip validations and take ids from the user's own catalog by construction.
  #
  # Only on a change to node_id, never on every save: a node row can go (Library::Reset, or the
  # reaper's grace window), and a check on every save would lock the row against an unrelated edit
  # (§14d's dangling-id lock). Tombstoned nodes count: the question is whose node it is, and a
  # tombstone is one undo away from being the same file again.
  #
  # chunk_remote: the id must already be in the local mirror, which trails the sync server by up to
  # two minutes (§14a), so a just-synced file can be refused once. Closing that gap with a pull here
  # would be the synchronous WAN round trip §2 forbids.
  def node_belongs_to_user
    return if node_id.blank? || Node.exists?(user_id:, node_id:)

    errors.add(:node_id, "must be a file in your own library")
  end
end
