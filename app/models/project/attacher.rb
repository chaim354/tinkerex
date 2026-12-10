# Attach a library file to a project, and decide what that means for where the bytes live.
#
# The policy lives here because it has more than one door: a door that calls the move directly
# skips the guards (a relocate once gutted a model's folder that way). Every rule is a decision a
# door must pass or explicitly opt out of in writing.
#
# The rules, all of them, in #refusal_for:
#   :not_a_file         — a directory has no place in a project folder, and FileLayer::S3#move
#                         refuses one, so relocating one would work on share/chunk and 422 on s3.
#   :model_bundle       — the file belongs to a Model, whose files are curated into
#                         Models/<slug>/; moving one of them out guts the folder. Membership is
#                         the attachment row, not the folder: a file moved out still belongs, a
#                         stray file dropped in does not.
#   :attached_elsewhere — another project already claims it, and a file must not be yanked out of
#                         the folder that project put it in. It is about the move's source, so it
#                         is the only rule a caller can opt out of (`within_own_folder:`).
#   :in_working_tree    — the file is inside a git working tree, where a move is a delete plus an
#                         untracked add. Unconditional on purpose: "attach the row, leave the
#                         bytes" is the right answer at every caller, including the root-is-inbox
#                         sweep (§14f). Detected by the `.git` marker (Library::RepoMetadata).
#
# The attach is the durable half and the move is best-effort: a collision or an unmounted NAS must
# never lose the attachment. Every move outcome is a symbol rather than a raise, because each is a
# normal event the caller words differently.
#
# Reaches bytes only through Node::Move; nothing here touches Sync::*, the changelog or the port
# (§14d).
class Project::Attacher
  # What an attach did, in terms both doors report: the HTML flash and the JSON body must tell the
  # same story, and the status code cannot carry the relocation because the attach succeeded.
  #
  # `attachments` is a list because a bundle attach is N rows; `created` is a flag because the
  # bundle write is an insert_all with no records to ask. `model` is non-nil only on the bundle
  # path.
  Result = Data.define(:attachments, :relocation, :created, :model)

  # Which model owns each of `node_ids`, as { node_id => model_id }: #model_owning's rule (the
  # oldest Model row naming the node) in one query. The two must agree; attach_model_test.rb pins it.
  #
  # A dismissed oldest owner still wins, knowingly: #model_owning cannot skip dismissed models,
  # because its :model_bundle guard must keep a dismissed model's folder from being gutted.
  def self.owners_by_node(user, node_ids)
    return {} if node_ids.empty?

    user.file_attachments.where(attachable_type: "Model", node_id: node_ids)
        .order(:id).pluck(:node_id, :attachable_id)
        .each_with_object({}) { |(node_id, model_id), owners| owners[node_id] ||= model_id }
  end

  # Built from the project, and it acts as the project's owner: every lookup below is scoped to
  # that user. A node or model handed to a public method must be that owner's too (#same_owner!).
  def initialize(project)
    @project = project
    @user = project.user
  end

  # Attach `node` and relocate it if the policy allows.
  def call(node)
    same_owner!(node)
    # A directory never takes the bundle path: a dir can be attached to a model, and
    # #attach_bundle keeps live files only, so the triggering node would be absent from its own
    # result. A dir has nothing to relocate, so the ordinary path is the coherent answer.
    model = model_owning(node) if node.file?
    return attach_bundle(model) if model

    # Read before the create: the rule is "was it claimed by another project when we arrived".
    refusal = refusal_for(node)

    # create_or_find_by! makes the duplicate-insert race safe on this line, and costs one query
    # fewer than find_or_create_by! for a new row. On the race path the returned row is the
    # winner's (its role may differ), which is correct: "already attached" defers to the row that
    # is there. If the winning row is deleted again before the fallback find, RecordNotFound
    # propagates, on purpose. Other writers of this table exist, so the unique index, not this
    # method, is what guarantees no duplicate row.
    att = @project.file_attachments.create_or_find_by!(user: @user, node_id: node.node_id) do |a|
      a.role = FileAttachment.role_for(node.name)
    end

    # nil, not a refusal symbol, when the policy said no: "not moved" and "never tried" are
    # different facts, and the JSON door reports the second as a present-and-null key.
    Result.new(attachments: [ att ], relocation: (move(node) if refusal.nil?),
               created: att.previously_new_record?, model: nil)
  end

  # Attach a model by name rather than through one of its files. It is #call's bundle write, so
  # the two doors cannot attach a model two different ways. A model with no live file answers
  # `:empty_model` instead of attaching nothing.
  def attach_model(model)
    same_owner!(model)
    result = attach_bundle(model)
    result.attachments.empty? ? result.with(relocation: :empty_model) : result
  end

  # Finish a move the attach could not do (the collision prompt's "Move it in as …"). Answers a
  # refusal symbol or a move outcome; never raises for anything a user can cause.
  #
  # The attachment must already exist: otherwise a POSTed node_id would move a file into a project
  # it never joined and mint Projects/<slug> as a side effect.
  def relocate(node, new_name: nil)
    same_owner!(node)
    return :not_attached unless attached_here?(node)

    refusal_for(node) || move(node, new_name:)
  end

  # Why a relocate would be refused, or nil if allowed. Public because the conflict prompt must ask
  # the same question before offering the button, or it renders a dialog wired to a refused move.
  #
  # `within_own_folder:` says the caller's move keeps the file inside this project's own folder
  # (Project::Intake#place, root to category subfolder), so :attached_elsewhere cannot apply: the
  # move cannot be taking the file out of another project's folder, and the other project's
  # attachment keeps its node_id. Without it, a root file another project also claims would be
  # skipped by every sweep forever.
  #
  # A kwarg rather than the caller ignoring the symbol: the caller states its situation and the
  # policy decides, so no second place has to know what each symbol means. :not_a_file and
  # :model_bundle still refuse, because they are not about where the file sits.
  def refusal_for(node, within_own_folder: false)
    same_owner!(node)
    return :not_a_file unless node.file?
    return :model_bundle if model_owning(node)
    return :attached_elsewhere if !within_own_folder && attached_elsewhere?(node)
    return :in_working_tree if working_tree.in_working_tree?(node)
    # A README at the project root stays there: it is the project's description, rendered from the
    # folder root (Project::Publication#readme), not a loose document to file. Scoped to the sweep
    # only; a user relocating a README into the project from elsewhere must not be refused.
    return :project_readme if within_own_folder && Readme::NAMES.include?(node.name)

    nil
  end

  # The Model this node belongs to, or nil. Public so the caller wording ":model_bundle" can name
  # the model without a second copy of this query.
  #
  # Scoped to the user: file_attachments keys files by a bare node_id with no FK, so an unscoped
  # lookup could attach a stranger's bundle.
  #
  # One row, not a set: a file attached to two models gets the oldest. `order(:id)` is the rule,
  # not decoration: a bare find_by is LIMIT 1 over an unordered set, and on Postgres the row would
  # depend on the query plan.
  def model_owning(node)
    same_owner!(node)
    @user.file_attachments
         .where(node_id: node.node_id, attachable_type: "Model")
         .order(:id).first&.attachable
  end

  private

  # FileLayer::NotFound for a node or model that is not this project's owner's: the answer the port
  # gives an id from another library, so a door that includes FileLayerRescues already maps it.
  #
  # Two records meet in every public method here, and only the project names the user everything
  # acts as. The lookups below are scoped to that user and never ask whose the second record is,
  # so another user's node would be answered by its bare id: "no rule refuses this move" for a file
  # the owner cannot move, or a move that runs in the other user's library. An id means nothing
  # outside its own library, so the mismatch is refused here, in so many words, before any lookup,
  # write or mkdir, rather than left to whichever scoped lookup happens to miss.
  #
  # Every door loads both records through `current_user`; this is for the caller that does not.
  def same_owner!(record)
    return if record.user_id == @user.id

    raise FileLayer::NotFound, "#{record.class.name} #{record.id} is not in this project's library"
  end

  # Memoised because Library::WorkingTree memoises per instance, and Project::Intake asks
  # #refusal_for of every file at a project root.
  def working_tree = @working_tree ||= Library::WorkingTree.new(@user)

  def attached_elsewhere?(node)
    @user.file_attachments
         .where(node_id: node.node_id, attachable_type: "Project")
         .where.not(attachable_id: @project.id).exists?
  end

  def attached_here?(node)
    @project.file_attachments.exists?(node_id: node.node_id)
  end

  # Attach every one of the model's live files to this project. Idempotent per file, and moves
  # nothing, so it is identical on all three backends. The role is derived per file from its own
  # name: a bundle mixes PDFs, PNGs and STLs.
  def attach_bundle(model)
    node_ids = model.file_attachments.pluck(:node_id)

    # Live files only, and `kind` matters as much as `deleted`: the project page renders every row
    # as a file tile, so a tombstone or a directory would be a broken row.
    names = @user.nodes.present.where(node_id: node_ids, kind: "file")
                 .pluck(:node_id, :name).to_h
    # `&` filters to live files and dedupes. Do not replace it with #select: node_ids can still
    # repeat if two users hold rows naming this model and node, and Array#- below does not dedupe.
    # No order is promised: `position` is 0 on every row, so neither end has an order to keep.
    members = node_ids & names.keys

    # Constant query count in N, not one SELECT + INSERT per member: that loop held SQLite's write
    # lock across the whole bundle and stalled every other writer.
    existing = @project.file_attachments.where(node_id: members).pluck(:node_id)
    rows = (members - existing).map do |node_id|
      { user_id: @user.id, attachable_type: "Project", attachable_id: @project.id,
        node_id:, role: FileAttachment.role_for(names[node_id]) }
    end

    # insert_all skips validations, so they must hold by construction: role_for always answers a
    # member of ROLES, node_id comes from a nodes row, and user/attachable are set here. It also
    # makes the write one statement, which is the atomicity: a half-attached bundle is the
    # gutted-folder failure again.
    #
    # `unique_by:` names the index, matching Project::Intake#attach: an untargeted skip would
    # silently absorb a violation of any unique constraint this table later gains.
    FileAttachment.insert_all(rows, unique_by: :index_file_attachments_uniqueness) if rows.any?

    Result.new(attachments: @project.file_attachments.where(node_id: members).to_a,
               relocation: :model_bundle, created: rows.any?, model:)
  end

  # Move `node` into this project's library folder. The only thing here that touches bytes.
  #
  # The no-op rule is "same folder, same name", and both spellings of same name are needed:
  # `new_name == node.name` catches a resubmitted prompt, which would otherwise be a real move to
  # where the file already is (a redundant changelog `move` on chunk). Renaming in place is a real
  # move and must not be short-circuited.
  def move(node, new_name: nil)
    folder = @project.ensure_library_folder!
    # No folder, no move: nil means the project's folder is in the trash. :unavailable, not a
    # raise, because the attachment row is already committed and restoring the folder makes the
    # same action work.
    return :unavailable if folder.nil?

    same_name = new_name.nil? || new_name == node.name
    return :already_there if same_name && node.parent_node_id == folder.node_id

    Node::Move.new(node).to(parent_node_id: folder.node_id, name: new_name)
    :moved
  rescue Node::Move::Collision
    :conflict
  rescue Node::Move::InvalidName => e
    # Its own answer, not :unavailable: that means "try again later", and a bad name never
    # succeeds on retry.
    log_failure(node, e)
    :bad_name
  rescue FileLayer::FetchError, FileLayer::NotFound, FileLayer::UnsupportedOperation => e
    # Every class is named and the list is deliberately narrow: anything caught here is reported as
    # "the library is having a bad day", so a wider list turns bugs into outage messages no test
    # sees. Add a class only with a named producer.
    #
    #   FetchError           — the share is unmounted or the bucket is unreachable. Retryable.
    #   UnsupportedOperation — this backend refuses this move (S3 and directories; a name taken in
    #                          the store that the catalog did not know about).
    #   NotFound             — a race or an out-of-band change; the caller resolved a live node and
    #                          the folder just proved to exist. The attachment row is already
    #                          committed, so escaping would 500 a request whose durable half succeeded.
    log_failure(node, e)
    :unavailable
  end

  # :unavailable and :bad_name persist no marker, so this line is the entire audit trail for which
  # files failed to move. Keep the node_id and slug in it.
  def log_failure(node, error)
    Rails.logger.warn("attach relocate failed for node=#{node.node_id} project=#{@project.slug}: " \
                      "#{error.class}: #{error.message}")
  end
end
