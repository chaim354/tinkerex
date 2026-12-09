require "application_system_test_case"

# The Files page's per-row right-click menu, plus the two heaviest-weight things a file can do
# from its own page: join a project (which RELOCATES it, not just references it) and survive a
# name collision without clobbering the file that was already there.
#
# STEP 1 (read the controller and the view first) FOUND THE PLAN'S PREMISE WAS WRONG, WHICH IS
# WHY STEP 1 EXISTS. The task doc says "filemenu_controller.js drives attach/move/rename... and
# the collision-rename prompt." Reading the controller (97 lines, matching the doc's line count)
# shows it is a right-click "Add note" / "Open" popover -- wired via
# `data-action="contextmenu->filemenu#open"` on each file-cell link in files/_list.html.erb --
# with nothing about attaching, moving or renaming anywhere in it. There is also no
# `window.prompt` anywhere under app/javascript (grepped), so the task doc's "critical mechanical
# warning" about `page.driver.browser.switch_to.alert` does not apply to this app.
#
# THE REAL ATTACH-AND-RELOCATE FLOW IS A PLAIN, TURBO-DISABLED RAILS FORM, not a Stimulus
# controller at all: files/show.html.erb renders `form_with url: attachments_path, method: :post,
# data: { turbo: false }` (a <select> of projects + a submit button), which POSTs to
# Projects::AttachmentsController#create -> Maker::AttachToProject#call -> Maker::MoveNode. A
# collision renders projects/_move_conflict.html.erb -- a plain `<dialog open>` (no JS opens it;
# `open` sits in the static markup) holding a `button_to "Move it in as “#{suggested_name}”",
# relocate_project_attachments_path(...)` -- a second ordinary form, not a text prompt of any
# kind. So behaviours 2 and 3 below exercise real links/forms/redirects rather than JS mechanics,
# adjusted from the plan's assumption per the standing instruction to fix MECHANICS and keep
# INTENT. Behaviour 1 is the one place the plan's premise and the code actually agree: the note
# menu really is DOM/event-wired open-on-trigger, close-on-outside-click, so it still stands in
# for "the cheapest thing on this page to break" even though it is not an attach menu.
#
# test/integration/web/attach_auto_move_test.rb already has exhaustive request-level coverage of
# every attach/relocate/collision RULE (45 tests) -- this file does not re-test the policy, only
# that the real rendered page's controls actually drive it end to end through a browser.
#
# MUTATION-CHECKED, all three, against a cleared tmp/dev-chunks* (README's warning: a stale
# content-addressed blob can make a broken mutation read green):
#   - Commenting out the outside-click listener in filemenu_controller.js#connect goes RED on
#     test 1's close assertion: "expected not to find visible css '.file-menu', found 1 match".
#   - Changing Maker::AttachToProject#call's `relocation: (move(node) if refusal.nil?)` to
#     `relocation: nil` (skip the relocate call) goes RED on test 2, and confirms the predicted
#     asymmetry: the failure is at the parent_node_id assert_eventually (line ~77), which only
#     happens once the FIRST assert_eventually (the attachment row) has already returned
#     successfully — the row exists, the node just never moved.
#   - Disabling MoveNode#collision!'s guard (`return` unconditionally instead of `return unless
#     collision?`) goes RED on test 3 -- but at the FIRST assertion (the dialog never renders),
#     not the bytes assertion, and ROOT-CAUSED rather than accepted at face value: on this
#     backend, `chunk_move` (Sync::Mutation.apply) reassigns columns ONLY on the node object it is
#     handed, so it can never reach or alter a sibling's row by name lookup. Disabling the
#     pre-write guard converts what would be a byte-level clobber on share/s3 into "two live
#     nodes share one name" on chunk -- AttachToProject#move then returns :moved instead of
#     :conflict, no ?move_conflict= param is minted, and the dialog simply stops appearing. A
#     SECOND, more surgical mutation was tried specifically to isolate the bytes assertion --
#     rewriting the `rescue Maker::MoveNode::Collision` branch to destroy the colliding sibling
#     and retry the move, simulating an actual clobber-on-collision implementation -- and it ALSO
#     reddened at the dialog assertion, for the same reason: that rescue only fires on a call this
#     app's own code already routed through `collision!`, so bypassing it here likewise turns the
#     outcome into :moved before the controller ever mints the prompt. No mutation reachable
#     through the real attach/relocate/collision path was found that reddens the bytes assertion
#     specifically without first reddening the dialog assertion -- which is a real property of
#     this backend (chunk_move cannot touch another row), not a gap in the test. The assertion
#     stays: it is the correct regression guard for the invariant CLAUDE.md states generally
#     ("every backend here is current-state-only, so a silent clobber is the user's file
#     permanently gone"), it is what would catch a FUTURE refactor of the rescue branch that
#     resolved a collision by deleting the incumbent, and per the standing instruction an
#     assertion that currently holds is not to be weakened or deleted for a mutation-order
#     technicality.
class FileMenuTest < ApplicationSystemTestCase
  setup do
    # A hermetic share library, where this pinned embedded chunk. What the suite is about is the
    # right-click MENU -- that it opens, closes on an outside click, offers Download and Edit, and
    # that attaching moves the file -- none of which is a claim about which backend holds bytes.
    @root = use_fresh_share_library!
    @user = sign_in_as("filemenu@example.com")
  end

  teardown do
    FileLayer.reset!
    FileUtils.remove_entry(@root) if @root&.exist?
  end

  # Pure DOM/event wiring -- the cheapest thing in this controller to break and the least visible
  # server-side. A bare Node (no version) is enough: FileLayer::Chunk#stat_all includes every
  # present node whether or not it has content (Size renders "—"), so the row shows up.
  test "the right-click file menu opens on its trigger and closes on an outside click" do
    create_node!(@user, node_id: SecureRandom.uuid, name: "widget.stl", kind: "file")
    visit files_path

    assert_no_selector ".file-menu"

    find(".file-cell", text: "widget.stl").right_click
    assert_selector ".file-menu", text: "Add note"

    # Anywhere outside the menu — the page heading is far from wherever the right-click landed.
    find("h1", text: "Library").click
    assert_no_selector ".file-menu"

    assert_no_console_errors
  end

  # DOWNLOAD, IN THE GRID AS WELL AS THE LIST. When this was written a grid card had no actions of
  # its own, so the menu was the grid's only way to the bytes short of opening the file; since the UX
  # audit (D2, 2026-11-02) a card carries visible Details/Download/Delete too, and the menu is the
  # same entry reached by right-click or Shift+F10. The href is asserted rather than clicked:
  # following it would hand the headless browser a real file transfer, and what is being tested is the menu's wiring, not
  # Files::BlobsController#show (which files_flow_test.rb already drives end to end).
  #
  # test/integration/web/file_menu_wiring_test.rb asserts every SURFACE feeds the attribute; this
  # asserts the controller turns the attribute into a usable entry. Different failures — the
  # attribute can be present on a menu that never reads it, and vice versa.
  test "the right-click menu offers Download, in the grid as well as the list" do
    node = create_node!(@user, node_id: SecureRandom.uuid, name: "widget.stl", kind: "file")
    visit files_path(view: "grid")

    find(".file-cell", text: "widget.stl").right_click

    assert_selector ".file-menu a", text: "Download"
    assert_equal blob_file_path(node.node_id, download: 1),
                 find(".file-menu a", text: "Download")[:href].sub(%r{\Ahttps?://[^/]+}, "")

    assert_no_console_errors
  end

  # "EDIT IN <ADDON>", WHICH ONLY A BROWSER CAN SEE. Three views write `data-addon-open-url` and
  # `data-addon-open-label` (test/integration/web/addon_origin_surfaces_test.rb asserts every one of
  # them); this asserts filemenu_controller.js turns the pair into a usable entry. Different
  # failures, exactly as the Download pair above: an attribute on a menu that never reads it renders
  # nothing, and a menu reading an attribute no view emits renders nothing either — and a Stimulus
  # controller that stopped building the entry would be SILENT, which is §14d's whole complaint
  # about this layer.
  #
  # THE REAL SOURCE, NOT A STUB, via test/fixtures/addons — the same hermetic fixture directory
  # addon_bundle_test.rb uses, whose `boxes` entry is titled "Box Generator". The label asserted
  # below is therefore the manifest's own title travelling through Registry, AddonOrigins and the
  # view, rather than a string this test also wrote.
  test "the right-click menu offers Edit in the addon that made the file" do
    prior_source_path = ENV["ADDON_SOURCE_PATH"]
    ENV["ADDON_SOURCE_PATH"] = Rails.root.join("test/fixtures/addons").to_s
    node = create_node!(@user, node_id: SecureRandom.uuid, name: "box.svg", kind: "file")
    state = @user.maker_addon_states.create!(addon_key: "boxes", name: "shelf box", data: {})
    state.files.create!(node_id: node.node_id, role: "output", position: 0)

    visit files_path
    find(".file-cell", text: "box.svg").right_click

    entry = find(".file-menu a", text: "Edit in Box Generator")
    assert_equal tools_addon_path("boxes", state: state.id),
                 entry[:href].sub(%r{\Ahttps?://[^/]+}, "")

    assert_no_console_errors
  ensure
    ENV["ADDON_SOURCE_PATH"] = prior_source_path
  end

  # DELETE FROM THE MENU, DRIVEN END TO END. The menu is built in JS, so there is no `button_to` to
  # lean on — it assembles the DELETE itself, and a missing CSRF token, a wrong `_method` or a form
  # never appended to the document all read the same way from outside: the row is still there.
  #
  # THE CONFIRM'S TEXT IS ASSERTED, not just accepted. It is built from `cell.dataset.nodeName`, and
  # `nodeName` is a DOM property name — on a `DOMStringMap` it is an ordinary data key and resolves
  # to `data-node-name`, but that is worth proving rather than reasoning about. It also pins the
  # wording against the row's own `button_to` and the file page's button, so the three delete doors
  # ask one question rather than three.
  test "the right-click menu deletes a file" do
    node = create_node!(@user, node_id: SecureRandom.uuid, name: "widget.stl", kind: "file")
    visit files_path(view: "list")

    find(".file-cell", text: "widget.stl").right_click
    assert_selector ".file-menu button", text: "Delete"

    # THE DESTRUCTIVE ITEM READS AS ONE, and only a browser can see that. `del.className = "danger"`
    # styles nothing unless a rule exists for it — a class that does nothing is this layer's
    # recurring silent no-op, and the item that deletes a file is the worst place for it.
    danger = page.evaluate_script("getComputedStyle(document.querySelector('.file-menu button.danger')).color")
    plain  = page.evaluate_script("getComputedStyle(document.querySelector('.file-menu button:not(.danger)')).color")
    assert_not_equal plain, danger, "the Delete item is styled exactly like Add note (#{danger})"

    message = accept_confirm { find(".file-menu button", text: "Delete").click }
    assert_equal "Delete widget.stl?", message

    assert_text "Deleted widget.stl."
    assert_no_selector ".file-cell", text: "widget.stl"
    refute @user.nodes.present.exists?(node_id: node.node_id), "the node was never tombstoned"

    assert_no_console_errors
  end

  # THE GATE, WHICH IS THE HALF THE FEATURE WOULD HAVE DIED IN. `open()` read `if (!noteUrl) return`
  # until 2026-09-10, gating the WHOLE menu on the note url — correct while every menu-bearing cell
  # was a FILE and every file had notes. A folder carries a delete url and nothing else, so the old
  # gate opened NOTHING for it, silently: a contextmenu handler that returns early is
  # indistinguishable from one that never ran, which is why this is asserted in a browser.
  #
  # AND A FOLDER'S MENU IS DELETE, WHICH ON SHARE NOW ACTUALLY DELETES.
  #
  # THIS TEST HAS BEEN WRITTEN THREE WAYS AND THE SEQUENCE IS THE RECORD. First it asserted a folder
  # menu exists, when the menu shipped ahead of the port. Then it asserted the OPPOSITE — no menu on
  # share — because `folder_menu_data` was gated on `dir_deletable?` once driving it showed a maker
  # got `302` back to /files flashing `"<uuid>" is a dir: share-mode delete is files only …`, an
  # internal sentence with a raw node id. Now share cascades, the gate opens on its own, and the menu
  # is back — this time with a working delete behind it.
  #
  # SO IT CLICKS THROUGH rather than asserting the control exists. The whole reason the middle
  # version had to be written is that a Delete which cannot delete looks identical to one that can
  # until someone presses it. `s3` is the one backend still gated; that arm is pinned per-backend in
  # file_menu_wiring_test.rb, which runs on all three legs.
  test "a folder's menu is Delete, and it deletes the folder" do
    dir = create_node!(@user, node_id: SecureRandom.uuid, name: "cad", kind: "dir")
    create_node!(@user, node_id: SecureRandom.uuid, name: "widget.stl", kind: "file")
    visit files_path(view: "list")

    find("a.dir", text: "cad").right_click
    assert_selector ".file-menu button", text: "Delete"
    # A FOLDER HAS NO NOTES AND NO BYTES, so those two entries must not appear — the obvious way to
    # give a folder a menu is a blanket `file_menu_data`, which would hand it a dead Download.
    assert_no_selector ".file-menu button", text: "Add note"
    assert_no_selector ".file-menu a", text: "Download"

    accept_confirm { find(".file-menu button", text: "Delete").click }

    assert_no_selector "a.dir", text: "cad"
    assert @user.nodes.find_by!(node_id: dir.node_id).deleted?, "the folder is still live"
    assert_no_console_errors
  end

  # THE MENU IS A MENU TO A KEYBOARD (UX audit D2 and §I). Opened with Shift+F10 from a focused row,
  # it takes focus itself, is announced as a menu of menu items, moves with the arrows (wrapping) and
  # Home/End, and Escape closes it with focus back on the row that opened it — so a keyboard user
  # is never left at the top of the page with the menu gone. `document.activeElement` is the witness
  # throughout, since nothing a screenshot shows tells a focused item from a hovered one.
  #
  # MUTATION-CHECKED (2026-11-02): with `this.returnFocus()` removed from the Escape listener in
  # filemenu_controller.js#connect, the last assertion goes RED (focus is on <body>); restored, green.
  test "the menu opens from the keyboard, moves with the arrows, and Escape returns focus to the row" do
    create_node!(@user, node_id: SecureRandom.uuid, name: "widget.stl", kind: "file")
    visit files_path(view: "list")
    cell = find(".file-cell", text: "widget.stl")
    page.execute_script("arguments[0].focus()", cell)

    page.send_keys([ :shift, :f10 ])

    assert_selector ".file-menu[role='menu'][aria-label='Actions for widget.stl']"
    labels = all(".file-menu [role='menuitem']").map(&:text)
    assert_equal [ "Add note", "Open", "Details", "Download", "Delete" ], labels
    assert_equal labels.size, all(".file-menu > *").size, "an entry is not a menuitem"
    assert_equal "Add note", focused_text

    page.send_keys(:down)
    assert_equal "Open", focused_text
    page.send_keys(:end)
    assert_equal "Delete", focused_text
    page.send_keys(:down) # wraps
    assert_equal "Add note", focused_text
    page.send_keys(:up)   # and back
    assert_equal "Delete", focused_text
    page.send_keys(:home)
    assert_equal "Add note", focused_text

    page.send_keys(:escape)
    assert_no_selector ".file-menu"
    assert page.evaluate_script("document.activeElement === arguments[0]", cell), "focus did not return to the row"
    assert_no_console_errors
  end

  # ENTER ACTIVATES THE FOCUSED ENTRY, through the same click listener a pointer uses, and the
  # ContextMenu key opens the menu as Shift+F10 does. WebDriver has no code for the ContextMenu key,
  # so it is dispatched as the event the controller reads; Escape out of the note popover it opens
  # returns focus to the row as well.
  test "Enter activates an entry and the ContextMenu key opens the menu" do
    create_node!(@user, node_id: SecureRandom.uuid, name: "widget.stl", kind: "file")
    visit files_path(view: "list")
    cell = find(".file-cell", text: "widget.stl")
    page.execute_script(<<~JS, cell)
      arguments[0].focus()
      arguments[0].dispatchEvent(new KeyboardEvent("keydown", { key: "ContextMenu", bubbles: true, cancelable: true }))
    JS

    assert_selector ".file-menu[role='menu']"
    assert_equal "Add note", focused_text
    page.send_keys(:enter)
    assert_no_selector ".file-menu"
    assert_selector ".note-popover textarea"
    assert page.evaluate_script("document.activeElement === document.querySelector('.note-popover textarea')")

    page.send_keys(:escape)
    assert_no_selector ".note-popover"
    assert page.evaluate_script("document.activeElement === arguments[0]", cell), "focus did not return to the row"
    assert_no_console_errors
  end

  # A CELL MAY CARRY ITS OWN DELETE QUESTION, and the menu asks that one. A folder's delete takes
  # everything inside it, so its row asks a wider question than a file's (FilesHelper writes it as
  # `data-delete-confirm`, beside the row's own button), and the menu is one of the doors that must
  # ask it. Set here on the cell directly, so this pins the controller's half whatever the helper
  # writes; file_menu_wiring_test.rb is where the helper's half belongs.
  test "the menu's Delete asks the cell's own question when it carries one" do
    create_node!(@user, node_id: SecureRandom.uuid, name: "cad", kind: "dir")
    visit files_path(view: "list")
    folder = find("a.dir", text: "cad")
    page.execute_script("arguments[0].dataset.deleteConfirm = 'Delete the folder cad and everything in it?'", folder)

    folder.right_click
    question = dismiss_confirm { find(".file-menu button", text: "Delete").click }
    assert_equal "Delete the folder cad and everything in it?", question
    assert @user.nodes.present.exists?(name: "cad"), "a dismissed delete deleted"
    assert page.evaluate_script("document.activeElement === arguments[0]", folder), "focus did not return to the row"
    assert_no_console_errors
  end

  # project_with_folder gives a SOURCE folder ("parts") that is deliberately NOT the project's own
  # folder — this is a file sitting in the library, not yet part of any project, which is the
  # ordinary case the attach control exists for.
  test "attaching a file to a project moves it into the project's folder" do
    project, folder = project_with_folder(@user)
    node = create_node!(@user, node_id: SecureRandom.uuid, name: "widget.stl", kind: "file",
                               parent_node_id: folder.node_id)

    visit file_path(node.node_id)
    select project.name, from: "attach_project_id"
    click_on "Attach"

    assert_eventually("the attachment row was never created") do
      project.file_attachments.exists?(node_id: node.node_id)
    end

    # THE ASSERTION WITH TEETH. Maker::AttachToProject owns an attach-AND-RELOCATE policy: an
    # attach that records the link but leaves the file sitting in "parts" would satisfy the
    # assertion above — the real bug this exists to catch — and still read green without this.
    assert_eventually("the file's node never moved into the project folder") do
      node.reload.parent_node_id == project.reload.folder_node_id
    end

    assert_no_console_errors
  end

  test "a name collision on attach prompts a rename instead of clobbering" do
    project = @user.maker_projects.create!(name: "Lamp")
    project_folder = project.ensure_library_folder!(@user)

    # Real, byte-readable content on the SIBLING (not a bare Node) — needed so "the original is
    # untouched" below is a check on actual bytes, not on two nil content_tokens agreeing.
    sibling  = create_file!(name: "bracket.stl", bytes: "original bracket bytes",
                            parent_node_id: project_folder.node_id)
    incoming = create_file!(name: "bracket.stl", bytes: "a different file, same name")

    visit file_path(incoming.node_id)
    select project.name, from: "attach_project_id"
    click_on "Attach"

    # The attach succeeds (it is bookkeeping) even though the move does not — the dialog is what
    # tells the user their file did NOT land where every other attach lands.
    assert_selector "dialog.move-conflict", text: "bracket (2).stl"

    click_on "Move it in as"

    moved = nil
    assert_eventually("the renamed file never landed in the project folder") do
      moved = @user.nodes.present.find_by(parent_node_id: project_folder.node_id, name: "bracket (2).stl")
      moved.present?
    end
    assert_equal incoming.node_id, moved.node_id, "the SAME node was renamed, not a new one created"

    # THE ORIGINAL'S BYTES, not just its row. Every backend here is current-state-only, so a
    # silent clobber would be that file permanently gone — reading it back through the port is
    # what a name/parent_node_id check alone cannot prove.
    assert_equal "original bracket bytes", FileLayer.current.read(@user, node_id: sibling.node_id)

    assert_no_console_errors
  end

  private

    def focused_text
      page.evaluate_script("document.activeElement && document.activeElement.textContent")
    end

    # A REAL FILE WITH ITS BYTES ON DISK, where this used to drive Sync::Commit and put a chunk in
    # the in-process store. The collision test asserts "the original is untouched", which a bare
    # Node.create! cannot back -- there has to be real content to still be there afterwards -- and
    # a file in the share root backs it exactly as a committed chunk did.
    def create_file!(name:, bytes:, parent_node_id: nil)
      parent = parent_node_id && @user.nodes.find_by(node_id: parent_node_id)
      rel = parent&.storage_path.present? ? File.join(parent.storage_path, name) : name
      path = @root.join(rel)
      path.dirname.mkpath
      path.binwrite(bytes)
      # `nodes.create!`, NOT test_helper's create_node!. That helper materialises a placeholder of
      # its own, so calling it here would write the real bytes above and then immediately overwrite
      # them with "x" -- which is exactly what happened, and surfaced as this file's collision test
      # reading back "x" where it expected "original bracket bytes".
      @user.nodes.create!(node_id: SecureRandom.uuid, name:, kind: "file", parent_node_id:,
                          size: bytes.bytesize, storage_path: rel,
                          content_hash: Digest::SHA256.hexdigest(bytes))
    end

    def assert_eventually(message, timeout: 15)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        return if yield
        flunk message if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        sleep 0.1
      end
    end
end
