require "test_helper"

# The schedule half of F-S33-1: User#classify_unclassified_attachments! is the rule, and this
# job is what runs it for every user without anyone having to remember a migration.
class ClassifyAttachmentRolesJobTest < ActiveJob::TestCase
  # The house stub helper on the INSTANCE side (base_controller_errors_test.rb carries the same
  # body; Minitest 6 has no Object#stub), because the sweep is an instance method of User and the
  # job loads its own rows. A method inherited from a concern is removed afterwards rather than
  # left shadowed.
  def replacing(owner, name, replacement)
    own = owner.instance_methods(false).include?(name)
    original = owner.instance_method(name)
    owner.define_method(name, &replacement)
    yield
  ensure
    own ? owner.define_method(name, original) : owner.remove_method(name)
  end

  def user!(tag)
    User.create!(email: "classify-job-#{tag}-#{SecureRandom.hex(4)}@example.com")
  end

  # A stale row: a Gerber attached while the vocabulary still called `.gbr` nothing.
  def stale_gerber!(user)
    node_id = SecureRandom.uuid
    user.nodes.create!(node_id:, name: "top.gbr", kind: "file", mtime: 1, size: 1)
    user.projects.create!(name: "Board").file_attachments.create!(user:, node_id:, role: "other")
  end

  test "perform classifies every user's stale rows and returns the total" do
    mine = stale_gerber!(user!("a"))
    theirs = stale_gerber!(user!("b"))

    assert_equal 2, ClassifyAttachmentRolesJob.perform_now
    assert_equal "pcb", mine.reload.role
    assert_equal "pcb", theirs.reload.role
  end

  # ONE USER'S FAILURE MUST NOT STOP THE SWEEP FOR EVERYONE ELSE — FileAttachment::Reaper.reap_all!'s
  # isolation, copied. Induced for real here: the reaper's own test of the same name never makes a
  # user fail, so it would stay green with the rescue deleted.
  test "one user's failure does not stop the sweep for everyone else" do
    broken = user!("broken")
    broken_row = stale_gerber!(broken)
    fine_row = stale_gerber!(user!("fine"))
    real = User.instance_method(:classify_unclassified_attachments!)
    # `self` is the user the job is sweeping: the replacement becomes the method's body.
    failing = -> { id == broken.id ? raise(ActiveRecord::StatementInvalid, "induced") : real.bind_call(self) }

    classified = replacing(User, :classify_unclassified_attachments!, failing) do
      ClassifyAttachmentRolesJob.perform_now
    end

    assert_equal 1, classified
    assert_equal "pcb", fine_row.reload.role
    assert_equal "other", broken_row.reload.role
  end

  # config/recurring.yml is read by the Solid Queue SUPERVISOR, never by the process the suite boots
  # (test/recurring_schedule_test.rb's header), so an entry that is missing or names another class is
  # a sweep that silently never runs. That file checks that every entry RESOLVES; this checks that
  # THIS one exists and points here.
  test "the recurring schedule runs this job every day" do
    entry = YAML.load_file(Rails.root.join("config/recurring.yml")).dig("production", "classify_attachment_roles")

    assert entry, "config/recurring.yml has no classify_attachment_roles entry"
    assert_equal "ClassifyAttachmentRolesJob", entry["class"]
    assert_match(/\Aevery day at /, entry["schedule"])
  end
end
