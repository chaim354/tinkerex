# WHAT A FILE'S PREVIEW AREA MAY OFFER, AND HOW ITS SAVE DOORS REFUSE: the editability rule and the
# HTML sandbox frame, asked by FilesController#show and Files::EmbedsController#show alike, and the
# JSON error shape FilesController#update and Files::RestoresController#create answer with. One
# concern rather than a copy per controller, so a file cannot be editable on its page and read-only
# in its embed. `FilesController::EDITABLE_MAX_BYTES` still resolves (FilesController includes this),
# and the other files that cite it read it there.
module FileEditing
  extend ActiveSupport::Concern

  # A TRUNCATED BUFFER IS NEVER EDITABLE, and this is the reason the cap is duplicated on the
  # server rather than trusted from the client. codeview_controller fetches at most MAX_BYTES and
  # appends "… (truncated)"; saving that buffer would TRUNCATE THE FILE. The browser already
  # refuses to mount an editor over the cap, but a refusal that only lives in JavaScript is a
  # refusal an unmodified `curl` walks straight past.
  EDITABLE_MAX_BYTES = 200_000

  # WHAT MAY BE EDITED WHERE THERE IS NO UNDO. Inside a working tree, anything text: git is the undo,
  # which is the argument the editor was built on and this must not take away. OUTSIDE one, a save
  # replaces the file with nothing to go back to, so the set narrows to the two extensions a maker
  # writes PROSE in.
  #
  # THE NARROWING IS A DELIBERATE STEP BACK FROM "ANY TEXT FILE", taken 2026-09-10 after that
  # shipped. Widening this far had a consequence worth naming: it left `codeview` — the read-only
  # source view — reachable only by an over-cap file and a visitor's public page, so a maker
  # browsing a `.rb` or a `.gcode` their slicer wrote was handed a writable editor over a file with
  # no history. Reading it is the common case; a writable editor with no undo is a worse offer than
  # showing it.
  #
  # `EXTENSIONS`, NOT A `text?` SUBSET, and the two questions are different: `Maker::FileAttachment
  # .text?` asks "can this be displayed as text" and governs the VIEWER, which is unchanged. This
  # asks "is losing the previous contents of this acceptable", which only the maker's own prose is.
  # An extensionless text file is read-only outside a repo for the same reason.
  EDITABLE_WITHOUT_HISTORY = %w[.md .txt].freeze

  private

  # THE ONE EDITABILITY ANSWER, for FilesController#show and Files::EmbedsController alike: a text
  # viewer, under the size cap, and either inside a working tree or one of the two prose extensions.
  def editable_here?(node, kind, repo_root)
    kind == :text && editable?(node) && editable_without_history?(node, repo_root)
  end

  # THE SANDBOX DOOR'S URL FOR AN HTML FILE THAT HAS CONTENT, nil for anything else (2026-11-19,
  # embedded files; Maker::HtmlSandbox). A fresh token per render, so an open page outlives it only
  # by Maker::HtmlSandbox::TTL. The file's own NAME is the path, which is what makes the page's
  # relative links resolve inside its folder.
  def html_frame_url_for(node, info)
    return nil unless info&.content_token && Maker::FileAttachment.html?(node.name)

    sandbox_path(Maker::HtmlSandbox.token_for(owner: current_user, node:), node.name)
  end

  def editable_without_history?(node, repo_root)
    return true if repo_root.present?

    EDITABLE_WITHOUT_HISTORY.include?(File.extname(node.name.to_s).downcase)
  end

  def editable?(node)
    return false unless Maker::FileAttachment.text?(node.name)

    size = FileLayer.current.stat(current_user, node_id: node.node_id)&.size
    size.present? && size <= EDITABLE_MAX_BYTES
  end

  def render_save_error(status, message)
    render json: { ok: false, error: message }, status:
  end
end
