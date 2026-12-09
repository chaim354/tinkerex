# The eager nudge: a file uploaded into a project's folder attaches and files itself now rather than
# at the next sweep. The periodic Project::Intake run is what makes filing correct; this makes it
# feel instant (docs/invariants/project-intake.md). A concern because every upload door and the
# addon save door need the same call, rescue and flash wording, and copies would drift.
#
# Best-effort, rescued as StandardError: the write it follows has already succeeded, so a failure
# here must never turn a successful upload into an error. A broad rescue is right in a controller,
# which has no catalog of failures to narrow against, and would be wrong inside Project::Intake,
# which has already narrowed its own.
#
# A caller that also makes its own `file_attachments.create!` must do it before this call. The
# sweep's attach is an `insert_all(unique_by:)` that skips an existing row; reversed, the `create!`
# lands second and raises RecordNotUnique on every upload.
#
# Callers must read the return value: it is how a same-named upload left at the project root, or a
# file the sweep filed, reaches the flash instead of happening silently.
module ProjectFolderIntake
  extend ActiveSupport::Concern

  private

  # Returns nil or a Project::Intake::Result, never anything else; a rescued failure answers nil
  # explicitly so callers can read the result unconditionally. Only a live file node is swept, so a
  # node tombstoned since the write counts as absent.
  def intake_project_folder(node_id)
    node = current_user.nodes.present.find_by(node_id:)
    current_user.intake_project_owning(node) if node&.file?
  rescue StandardError => e
    Rails.logger.warn("#{self.class.name}#intake_project_folder(#{node_id}): #{e.class}: #{e.message}")
    nil
  end

  # Was this upload left at the project root because its destination folder already held a file of
  # that name? Matches on name, because a Filing records the name and not a node_id. Two different
  # loose files with the same name in one sweep cannot be told apart; the answer is then still true
  # of the project, just not provably of this upload.
  def left_unfiled_by_conflict?(intake_result, name)
    return false unless intake_result.is_a?(Project::Intake::Result)

    !intake_result.conflict_folder(name).nil?
  end

  # "Uploaded <name>." plus where the sweep filed it or why it stayed put. One wording for every door.
  # Worded as success, because it is one: the file is uploaded and attached; only filing is best-effort.
  def project_intake_notice(intake_result, filename)
    project_intake_sentence("Uploaded #{filename}", intake_result, filename)
  end

  # The same sentence for a batch. One file with nothing refused must go through
  # #project_intake_notice exactly, or "Filed part.stl into models/." becomes "Filed 1 file into
  # models/." (several suites assert the full string). One sweep covers the whole batch because
  # Project::Intake.for_node sweeps the project's root, not the node it is handed.
  def batch_upload_notice(uploaded, intake_result, refused: {})
    return project_intake_notice(intake_result, uploaded.first) if uploaded.size == 1 && refused.empty?

    lead = "Uploaded #{uploaded.size} file#{"s" unless uploaded.size == 1}"
    sentence = uploaded.any? ? project_intake_sentence(lead, intake_result, unfiled_by_conflict(intake_result, uploaded)) : nil
    [ sentence, refused_sentence(refused) ].compact.join(" ")
  end

  # Names what did not land, so a batch never loses a file silently. At most two by name and a count
  # beyond that, because the flash is one sentence.
  def refused_sentence(refused)
    return nil if refused.blank?

    named = refused.first(2).map { |name, reason| "#{name} (#{reason})" }
    rest = refused.size - named.size
    tail = rest.positive? ? "#{named.to_sentence} and #{rest} more" : named.to_sentence
    "#{refused.size == 1 ? "This one was not uploaded" : "These were not uploaded"}: #{tail}."
  end

  # The intake half of the sentence, with the lead-in left to the caller ("Uploaded grid.svg",
  # "Saved “3mm birch test”"). The lead-in carries no trailing punctuation, because the conflict form
  # turns the period into a comma. A nil `filename` is legal and means no collision to report.
  def project_intake_sentence(lead, intake_result, filename)
    if left_unfiled_by_conflict?(intake_result, filename)
      return "#{lead}, but a file of that name is already in " \
             "#{conflict_folder(intake_result, filename)}/, so this one stayed at the project root."
    end

    filed = filed_sentence(intake_result, filename)
    filed ? "#{lead}. #{filed}" : "#{lead}."
  end

  # The folder the sweep actually tried, read off the conflict's own Filing. No fallback to deriving
  # it from the name, on purpose: a board zip's destination comes from its content (`pcb/`, not
  # `archives/`), and a fallback would hide a conflict recorded without its folder.
  def conflict_folder(intake_result, filename)
    intake_result.conflict_folder(filename)
  end

  # What the sweep just did, read off Result#plan (the Filings #place built as it moved), so the
  # flash and the sweep cannot disagree. The file by name when it is the only one, else a count.
  # Pluralisation is spelled out because `pluralize` is a view helper.
  def filed_sentence(intake_result, filename)
    return nil unless intake_result.is_a?(Project::Intake::Result)

    plan = intake_result.plan
    return nil if plan.empty?

    mine = plan.find { |name, _folder| name == filename }
    return "Filed #{mine.first} into #{mine.last}/." if mine && plan.size == 1

    folders = plan.map(&:last).uniq.sort.map { |f| "#{f}/" }
    "Filed #{plan.size} file#{"s" unless plan.size == 1} into #{folders.to_sentence}."
  end

  # The first of `names` left at the project root by a conflict, or nil. Plural because an addon save
  # writes a set, and a collision on its second output must still be reported. Only the first is
  # named, because the flash is one sentence.
  def unfiled_by_conflict(intake_result, names)
    Array(names).find { |name| left_unfiled_by_conflict?(intake_result, name) }
  end
end
