require "test_helper"

class FileAttachmentTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "att@example.com")
    @item = @user.items.create!(title: "Lamp")
    %w[node-123 n n1].each { |id| @user.nodes.create!(node_id: id, name: "#{id}.stl", kind: "file") }
  end

  # PENTEST I2c (tinkerex#467): the node must be this user's (FileAttachment's own comment).
  # Mutation-checked: without `node_belongs_to_user` the two refusals below save.
  test "an attachment must name a node in its own user's library" do
    other = User.create!(email: "att-other@example.com")
    other.nodes.create!(node_id: "theirs", name: "theirs.stl", kind: "file")

    foreign = @item.file_attachments.build(user: @user, node_id: "theirs")
    assert_not foreign.valid?, "another tenant's node id is refused"
    assert_includes foreign.errors[:node_id], "must be a file in your own library"

    missing = @item.file_attachments.build(user: @user, node_id: "no-such-node")
    assert_not missing.valid?, "an id that names nothing is refused"

    @user.nodes.find_by!(node_id: "n1").update!(deleted: true)
    assert @item.file_attachments.build(user: @user, node_id: "n1").valid?,
           "a tombstoned node is still this user's file: one undo brings it back"
  end

  # §14d's DANGLING-ID LOCK. A node row can go before the reaper takes the attachment
  # (Library::Reset, the grace window), and the check must not then refuse unrelated edits.
  # Mutation-checked: with the validation run on every save, the label edit below is refused.
  test "an attachment whose node has gone can still be edited" do
    att = @item.file_attachments.create!(user: @user, node_id: "node-123", role: "model")
    @user.nodes.where(node_id: "node-123").delete_all

    assert att.update(label: "the old bracket"), att.errors.full_messages.to_sentence
    assert_not att.update(node_id: "no-such-node"), "moving it onto a missing node is still refused"
  end

  test "attaches a file to an item by node_id" do
    att = @item.file_attachments.create!(
      user: @user, node_id: "node-123", role: "model"
    )
    assert_equal @item, att.attachable
    assert_equal "node-123", att.node_id
  end

  test "node_id is required" do
    att = @item.file_attachments.build(user: @user, node_id: nil)
    assert_not att.valid?
  end

  test "role must be in the allowed set" do
    att = @item.file_attachments.build(user: @user, node_id: "n", role: "bogus")
    assert_not att.valid?
  end

  test "destroying the item destroys its attachments" do
    @item.file_attachments.create!(user: @user, node_id: "n1")
    assert_difference -> { FileAttachment.count }, -1 do
      @item.destroy
    end
  end

  # lbrn2 moved to the laser role (see "lbrn2 is laser, not vector" below); svg/dxf stay vector.
  # Kept as its own test for the coverage the newer, plainer tests don't have: case-insensitivity
  # on the extension and a filename with a space.
  # THE ROLE AND THE BROWSER'S LIST ARE TWO LISTS (tinkerex#285): heic/tiff are images by role and
  # not inline; ico is inline and nobody's image; png is both. `preview_kind` is where the split
  # reaches the file page — a .heic gets the server thumbnail, a .png its own bytes.
  test "an iPhone original is an image by role and not a browser-inline image" do
    %w[IMG_0001.heic scan.tiff scan.tif shot.heif].each do |name|
      assert_equal "image", FileAttachment.role_for(name), "#{name} files as an image"
      assert_not FileAttachment.inline_image?(name), "#{name} is not browser-inline"
    end
    assert FileAttachment.inline_image?("lid.PNG")
    assert FileAttachment.inline_image?("favicon.ico")
    assert_equal "other", FileAttachment.role_for("favicon.ico")
    kind = Class.new { include FilePreview }.new
    assert_equal :thumbnail, kind.send(:preview_kind, "IMG_0001.heic")
    assert_equal :image, kind.send(:preview_kind, "lid.png")
  end

  # THE BROWSER'S VIDEO LIST IS NOT A ROLE EITHER (2026-11-20): a player on the file page moves no
  # file, so the three stay `other` and file where they always did. NAMED, so shrinking the
  # constant goes red here where a sweep over it would pass over a smaller set.
  test "the videos a browser plays are inline and keep the role they had" do
    %w[build.mp4 clip.M4V demo.webm].each do |name|
      assert FileAttachment.inline_video?(name), "#{name} plays in the browser"
      assert_equal "other", FileAttachment.role_for(name), "#{name} must not move on the NAS"
    end
    assert_not FileAttachment.inline_video?("IMG_0001.MOV"), "a .mov's codec decides; no promise"
    assert_not FileAttachment.inline_video?("mp4"), "an extensionless name is not a video"
  end

  # THE PAGE OFFERS A PLAYER ONLY WHERE THE BYTE ROUTE WILL SERVE INLINE. `<video>` plays an
  # attachment just the same today, so a type missing from the allowlist would look fine — and be
  # the one video the browser was told to save rather than show, and the one whose S3 URL is signed
  # as an attachment. Asked of Marcel, the same question FileDelivery asks.
  test "every inline video's content type is one FileDelivery serves inline" do
    FileAttachment::INLINE_VIDEO_EXTS.each do |ext|
      type = Marcel::MimeType.for(name: "clip.#{ext}")
      assert_includes FileDelivery::SAFE_INLINE_TYPES, type, ".#{ext} (#{type}) would be served as an attachment"
    end
  end

  test "vector and laser extensions derive their distinct roles" do
    assert_equal "vector", FileAttachment.role_for("panel.svg")
    assert_equal "vector", FileAttachment.role_for("Panel.DXF")
    assert_equal "laser", FileAttachment.role_for("cut file.lbrn2")
  end

  test "CAD source extensions derive the cad_source role" do
    assert_equal "cad_source", FileAttachment.role_for("box.scad")
    assert_equal "cad_source", FileAttachment.role_for("Bracket.f3d")
    assert_equal "cad_source", FileAttachment.role_for("frame.FCStd")
    assert_equal "cad_source", FileAttachment.role_for("mount.sldprt")
    assert_equal "cad_source", FileAttachment.role_for("Rig.SLDASM")
  end

  test "the existing derivations are unchanged" do
    assert_equal "model", FileAttachment.role_for("bracket.stl")
    assert_equal "image", FileAttachment.role_for("photo.jpg")
    assert_equal "instructions", FileAttachment.role_for("manual.pdf")
    assert_equal "gcode", FileAttachment.role_for("print.gcode")
    assert_equal "source_archive", FileAttachment.role_for("bundle.zip")
    assert_equal "document", FileAttachment.role_for("readme.txt")
    assert_equal "other", FileAttachment.role_for("no-extension")
  end

  # Pinned independently of ROLE_LABELS on purpose. Asserting ROLES == ROLE_LABELS.keys is
  # tautological — ROLES is DEFINED as those keys — so it cannot catch a typo'd key like
  # "cad_soruce", which is exactly the failure a reader assumes it guards. This literal can.
  # `cnc_design` joined in stage 4, S4-2, and this literal going red is what a new role is
  # SUPPOSED to cost: the count in the test name is part of the claim, so widening the vocabulary
  # is a decision someone typed here rather than one a derivation absorbed silently. `spreadsheet`
  # joined on 2026-10-21 with the workbook viewer.
  test "the role vocabulary is exactly these fourteen values" do
    assert_equal %w[cad_source cnc_design code document gcode image instructions laser model other pcb
                    source_archive spreadsheet vector],
                 FileAttachment::ROLES.sort
  end

  # AN .xlsx IS A ZIP, SO ITS ROLE MUST NOT BE A TEXT ROLE. As `document` it would have been text to
  # both readers of `text?` — the file page (a code viewer over zip bytes) and the TextThumb
  # registration (a thumbnail of them). Asserted on the predicate AND the registry, the two layers
  # files-preview.md says one table must reach.
  test "an xlsx is a spreadsheet, files with the documents, and is not text" do
    assert_equal "spreadsheet", FileAttachment.role_for("bom.xlsx")
    assert_equal "docs", Project::Folders.default_folder_for("bom.xlsx")
    assert_not FileAttachment.text?("bom.xlsx")
    assert_nil Previews::Registry.for("xlsx")
    assert_not_includes FileAttachment::TEXT_ROLES, "spreadsheet"
  end

  # THE `pcb` ROLE (the Gerber preview slice). Three families, one role — RS-274X layers, Excellon
  # drill files and the `.gbrjob` manifest — because a board house is handed one directory, and a
  # role is what puts them in one. Named rather than derived: a sweep over ROLE_BY_EXT would
  # assert the table equals itself.
  test "the fabrication formats carry the pcb role" do
    %w[board.gbr top.gtl bottom.gbl mask.gts silk.gbo paste.gtp outline.gko mech.gm1
       plane.gp2 inner.g3 guide.gg1 drill.drl drill.xln board.gbrjob].each do |name|
      assert_equal "pcb", FileAttachment.role_for(name), name
    end
  end

  # `.gbrjob` IS JSON AND IS STILL `pcb`, NOT `document`. It is part of the fabrication package,
  # so filing it into `docs/` would split one deliverable in two — the tripwire for someone
  # "correcting" it on the grounds that its bytes are JSON.
  test "the Gerber job file files with the board, not with the documents" do
    assert_equal "pcb", FileAttachment.role_for("board.gbrjob")
    assert_equal "pcb", Project::Folders.default_folder_for("board.gbrjob")
  end

  test "the two new roles are accepted by the validation" do
    %w[vector cad_source].each do |role|
      att = @item.file_attachments.build(user: @user, node_id: "n", role:)
      assert att.valid?, "expected #{role} to be a valid role"
    end
  end

  # The extension set is DERIVED from what this app already believes, not invented here:
  # Previews::Registry already routes txt/md/markdown/json to TextThumb, and
  # FilesHelper::EXT_FAMILIES already grouped txt/md/csv as "Documents". This is the union.
  test "the document role covers the text formats the app already recognises" do
    %w[notes.txt readme.md readme.markdown data.json cutlist.csv].each do |name|
      assert_equal "document", FileAttachment.role_for(name), "expected #{name} to be a document"
    end
  end

  # THE 2026-08-26 WIDENING. These were text the app did not KNOW was text: `role_for` answered
  # "other", so they got no source viewer, no thumbnail and no filing. Named rather than derived
  # — a sweep over ROLE_BY_EXT would assert the table equals itself.
  test "the common source, build and prose formats now carry a role" do
    { "Main.java" => "code", "App.kt" => "code", "View.swift" => "code", "Program.cs" => "code",
      "index.php" => "code", "build.pl" => "code", "sim.jl" => "code", "plot.r" => "code",
      "App.jsx" => "code", "App.tsx" => "code", "App.vue" => "code", "App.svelte" => "code",
      "flash.bat" => "code", "deploy.ps1" => "code", "rules.mk" => "code",
      "build.gradle" => "code", "boot.asm" => "code", "vectors.s" => "code",
      "top.v" => "code", "top.vhd" => "code", "fix.diff" => "code", "fix.patch" => "code",
      "README.rst" => "document", "paper.tex" => "document", "cutlist.tsv" => "document"
    }.each { |name, role| assert_equal role, FileAttachment.role_for(name), name }
  end

  test "document is accepted by the validation" do
    att = @item.file_attachments.build(user: @user, node_id: "n", role: "document")
    assert att.valid?
  end

  # pdf STAYS `instructions`: Models::AttachmentsController dispatches ExtractPdfMetadataJob on
  # exactly that value, so folding pdf into `document` would silently stop PDF metadata
  # extraction. This test is the tripwire for that.
  test "pdf stays instructions, not document" do
    assert_equal "instructions", FileAttachment.role_for("manual.pdf")
  end

  # THE SPLIT THE FOLDER MAP NEEDS. svg/dxf/lbrn2 were all `vector`, so "laser" and "design" were
  # not distinguishable in the one place the app defines file types.
  test "lbrn2 is laser, not vector" do
    assert_equal "laser", FileAttachment.role_for("box.lbrn2")
  end

  test "svg and dxf stay vector" do
    assert_equal "vector", FileAttachment.role_for("panel.svg")
    assert_equal "vector", FileAttachment.role_for("panel.dxf")
  end

  # These had NO role at all before — a CNC-heavy project was entirely "Other".
  test "nc, tap and ngc are gcode" do
    %w[nc tap ngc].each do |ext|
      assert_equal "gcode", FileAttachment.role_for("part.#{ext}"), ext
    end
  end

  test "laser is a real role, so the inclusion validation accepts it" do
    assert_includes FileAttachment::ROLES, "laser"
    assert_equal "Laser", FileAttachment::ROLE_LABELS["laser"]
  end

  # PINNED ON PURPOSE: both the project attachments panel and the Files-page chips iterate
  # ROLE_LABELS in order, so where "laser" sits is a UI decision, not incidental hash order. The
  # split put it right after "vector" so the two 2D/laser categories render adjacent — the panel
  # section and the filter chip for one sit next to the other's. Asserting the adjacency rather
  # than freezing the whole ten-key order: a test that pins every position would fail on any
  # unrelated future insertion, which is noise rather than a guard.
  test "laser sits immediately after vector in ROLE_LABELS" do
    keys = FileAttachment::ROLE_LABELS.keys
    assert_equal keys.index("vector") + 1, keys.index("laser")
  end

  # Every extension must satisfy FilesController::EXT_RE or it renders a filter chip that links and
  # silently does nothing. The three new ones are short, but the rule is what matters.
  test "every extension satisfies the Files-page filter regex" do
    FileAttachment::ROLE_BY_EXT.each_key do |ext|
      assert_match FilesController::EXT_RE, ext, ext
    end
  end

  # pdf must NOT drift to `document`: Models::AttachmentsController dispatches
  # ExtractPdfMetadataJob on this exact value, so the column is behavioural.
  test "pdf is still instructions" do
    assert_equal "instructions", FileAttachment.role_for("guide.pdf")
  end

  # SOURCE CODE IS A ROLE, so a firmware tree files itself into `code/` instead of scattering
  # across `other/`. The names span the four families the role covers — C/C++ and Arduino,
  # scripting, systems languages, and the config/build formats that sit beside the code they
  # configure — because a role is worth exactly the extensions wired to it.
  test "source files resolve to the code role" do
    %w[main.cpp util.cc driver.h shim.hpp sketch.ino app.py helper.rb bundle.js types.ts
       lib.rs main.go flash.sh plot.lua schema.sql page.html site.css feed.xml serial.log
       config.toml platformio.ini app.cfg nginx.conf ci.yml deploy.yaml rules.cmake].each do |name|
      assert_equal "code", FileAttachment.role_for(name), name
    end
  end

  # TEXT_ROLES is what FilesController#preview_kind derives its :text branch from — the one
  # vocabulary, not a second extension list beside it (§14d). A role named here that ROLES does
  # not have would match nothing and fail SILENTLY: the branch goes on working and one file type
  # quietly loses its preview.
  test "TEXT_ROLES names only roles that exist" do
    assert_empty FileAttachment::TEXT_ROLES - FileAttachment::ROLES
  end

  # ASSERTED ON THE CONSTANT, because that is where the rule lives. Mutation-checked: adding
  # `instructions` to TEXT_ROLES leaves `preview_kind("manual.pdf") == :pdf` GREEN — the `:pdf`
  # branch returns before the text branch — and trips the derived sweep only as a contradiction
  # ("expected :text, got :pdf") that names the wrong culprit. What the mistake would really
  # change is every LATER reader of TEXT_ROLES: a pdf handed to a source-code viewer.
  test "instructions is not a text role" do
    assert_not_includes FileAttachment::TEXT_ROLES, "instructions"
  end

  # STAGE 4, S4-2 — THE THREE FORMATS THE BENCH ACTUALLY PRODUCES THAT THE VOCABULARY HAD NEVER
  # HEARD OF. All three had a full page and no role, so all three filed into `other/`: `.mage`
  # has Measure and a CNC operations panel, `.lbrn` has the LightBurn thumbnail and Measure
  # (Registry has claimed it since the Lbrn2 renderer landed), and `.ai` had nothing at all.
  # share, 2026-09-07: 23 .mage, 25 .ai.
  test "MillMage, LightBurn v1 and Illustrator files have roles" do
    assert_equal "cnc_design", FileAttachment.role_for("catan.mage")
    assert_equal "cnc_design", FileAttachment.role_for("CATAN5.MAGE")
    assert_equal "laser",      FileAttachment.role_for("tray.lbrn")
    assert_equal "vector",     FileAttachment.role_for("logo.ai")
  end

  # `cnc_design` IS NOT `gcode`, AND THE SPLIT IS THE POINT. `.nc`/`.tap`/`.ngc`/`.gcode` are the
  # machine's OUTPUT — the toolpath you send; a `.mage` is the PROJECT you go back and edit, the
  # CNC sibling of `.lbrn2`. They share a FOLDER (`cnc/`) because that is where a maker looks for
  # their CNC work, and they must not share a ROLE, because a role is also what
  # Model::Intake denies a model and what a panel heading reads.
  test "a MillMage project is not g-code" do
    assert_not_equal FileAttachment.role_for("catan.mage"),
                     FileAttachment.role_for("catan.nc")
    assert_equal "CNC design", FileAttachment::ROLE_LABELS.fetch("cnc_design")
    assert_includes FileAttachment::ROLES, "cnc_design"
  end

  # `.mage` IS NOT TEXT, though it is XML — its page is Measure, exactly like `.lbrn2`'s. The
  # guard is on the CONSTANT because preview_kind's `:measure` branch returns first and would
  # stay green if the role ever joined TEXT_ROLES (the argument `pcb` already carries here).
  test "the CNC design role is not a text role" do
    assert_not_includes FileAttachment::TEXT_ROLES, "cnc_design"
    refute FileAttachment.text?("catan.mage")
  end

  # A PHOTO TILE CROPS TO FILL ITS STAGE (structural redesign slice 3) — and which tiles are photos
  # is decided by extension, as a DISPLAY subset of the image role, never a second vocabulary.
  test "a photo is a camera format, and every photo extension is an image" do
    assert FileAttachment.photo?("stool.JPG")
    assert FileAttachment.photo?("IMG_0042.heic")
    refute FileAttachment.photo?("screenshot.png"), "a PNG keeps contain: it is often a screenshot"
    refute FileAttachment.photo?("bracket.stl")
    refute FileAttachment.photo?(nil)
    assert_empty FileAttachment::PHOTO_EXTS - FileAttachment::IMAGE_EXTS,
                 "PHOTO_EXTS is a display subset of the image role, never a second vocabulary"
  end

  # A MARKDOWN FILE PAGE RENDERS (the UX audit's D8) — decided by extension, as a DISPLAY subset of
  # the document role, the way PHOTO_EXTS is of the image role.
  test "a Markdown file is an md or markdown document, and nothing else is" do
    assert FileAttachment.markdown?("README.md")
    assert FileAttachment.markdown?("Notes.MARKDOWN")
    refute FileAttachment.markdown?("notes.txt"), "plain text has nothing to render"
    refute FileAttachment.markdown?("README"), "an extensionless README is shown as text"
    refute FileAttachment.markdown?(nil)
    FileAttachment::MARKDOWN_EXTS.each do |ext|
      assert_equal "document", FileAttachment::ROLE_BY_EXT[ext],
                   "MARKDOWN_EXTS is a display subset of the document role, never a second vocabulary"
    end
  end

  # AN HTML FILE PAGE RUNS IT (2026-11-19, embedded files) — the same display-subset shape, of the
  # code role. `.htm` is refused because it has no role, and giving it one would move files.
  test "an HTML file is an html code file, and nothing else is" do
    assert FileAttachment.html?("walnut-pc-case.html")
    assert FileAttachment.html?("INDEX.HTML")
    refute FileAttachment.html?("old.htm"), "htm has no role, so it stays a plain download"
    refute FileAttachment.html?("style.css")
    refute FileAttachment.html?(nil)
    FileAttachment::HTML_EXTS.each do |ext|
      assert_equal "code", FileAttachment::ROLE_BY_EXT[ext],
                   "HTML_EXTS is a display subset of the code role, never a second vocabulary"
    end
  end

  # The house stub helper (sidecars_tasks_test.rb carries the same body; Minitest 6 has no Object#stub).
  def replacing(owner, name, replacement)
    mod = owner.singleton_class
    own = mod.instance_methods(false).include?(name)
    original = mod.instance_method(name)
    mod.define_method(name, &replacement)
    yield
  ensure
    own ? mod.define_method(name, original) : mod.remove_method(name)
  end

  test "reap_all! runs FileAttachment::Reaper.reap_all! with its arguments and the Reaper's default grace" do
    seen = []
    replacing(FileAttachment::Reaper, :reap_all!, ->(**kw) { seen << kw; 7 }) do
      assert_equal 7, FileAttachment.reap_all!(grace: 3.days, dry_run: true)
      assert_equal 7, FileAttachment.reap_all!
    end
    assert_equal [ { grace: 3.days, dry_run: true }, { grace: FileAttachment::Reaper::GRACE, dry_run: false } ], seen
  end

  test "reap! runs FileAttachment::Reaper.reap! for that user with its arguments" do
    seen = []
    replacing(FileAttachment::Reaper, :reap!, ->(user, **kw) { seen << [ user, kw ]; 3 }) do
      assert_equal 3, FileAttachment.reap!(@user, grace: 1.day, dry_run: true)
      assert_equal 3, FileAttachment.reap!(@user)
    end
    assert_equal [ [ @user, { grace: 1.day, dry_run: true } ],
                   [ @user, { grace: FileAttachment::Reaper::GRACE, dry_run: false } ] ], seen
  end
end
