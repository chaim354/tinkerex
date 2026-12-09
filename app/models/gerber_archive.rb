require "zip"

# A zipped Gerber export is a board, and this is the one place the server looks inside the zip.
# CAM tools hand a board over as a zip, and that zip is what the fab house takes, so a maker keeps
# it as it arrived.
#
# The server lists, the browser extracts. rubyzip reads the central directory here (names and
# sizes, never a layer's bytes) and gerber_controller.js opens the same zip with JSZip to pull the
# members this class named. Extracting here would put bytes through the control plane (§15).
#
# One port read per zip, bounded twice, then cached. `READ_LIMIT` is judged on the catalog's
# `size` before any read, and the job member is read only under the job cap. The listing is a pure
# function of the bytes, cached by `(node_id, content token)`. A nil from the bytes is cached too
# (a firmware zip stays not-a-board until its content changes); a nil from the port never is
# (`for`).
#
# A `.gbrjob` member picks the stack, downward only (`GerberSets.job_layer_names`'s rule): where a
# job parses and names members this zip holds, those are stacked; every pcb-role member is still
# listed; a job naming nothing here falls back to every layer. Matched by basename, never by path.
# The job is never itself a layer.
#
# Member names go to the browser as paths (JSZip looks up by full path) and to tracespace as
# basenames. Names are scrubbed to UTF-8 for the JSON attribute, so the server-side reader must
# look members up by the same scrubbed name: `entries_by_name` is that one door, not
# `zip.find_entry`.
#
# Every failure collapses to nil (not a board). `rescue Zip::Error` beside the port's two, never a
# bare rescue: a NoMethodError here is a bug and must stay loud.
class GerberArchive
  # `members`: every pcb-role member path, name-ordered. `stacked`: the subset the viewer renders
  # (never the .gbrjob). `job_name`: the job member's basename, or nil. Only `stacked` has a reader
  # in `app/`; the tests pin `members` and `stacked` as different lists.
  Listing = Data.define(:members, :stacked, :job_name)

  EXT = "zip".freeze
  # A Gerber export is a few hundred KB to a few MB. Past 16 MB the zip is something else, and
  # reading it to find out would stream that much into a page request for nothing.
  READ_LIMIT = 16 * 1024 * 1024
  CACHE_TTL = 30.days
  # Bumped to "-v2" to stop serving nils an older version cached for port failures.
  CACHE_NAMESPACE = "gerber-archive-v2".freeze

  def self.archive?(name) = File.extname(name.to_s).downcase.delete(".") == EXT

  # nil unless this node is a zip holding at least one Gerber layer. `user` is whose library the
  # bytes are read from — the file page's current user.
  #
  # The token is the port's `content_token` spelled from the catalog (a hash on share/s3, a version
  # id on chunk_remote), read off the columns so building a cache key costs no port call.
  #
  # An unknown size is refused, not read: `nil.to_i` is 0, which would pass the guard and leave
  # only the port's much larger cap.
  #
  # The port's two failures are rescued outside the fetch, and that placement is the rule: a nil
  # returned inside the block is cached, so an outage would read as "not a board" for CACHE_TTL
  # (and `Project::Intake` would file the zip away). Raised out of the block, nothing is written.
  # A FetchError also raises the layout's banner; a NotFound does not (Current).
  def self.for(user:, node:)
    return nil unless archive?(node.name)
    return nil if node.size.nil? || node.size > READ_LIMIT

    token = node.content_hash.presence || node.current_version_id.presence
    Rails.cache.fetch([ CACHE_NAMESPACE, node.node_id, token ], expires_in: CACHE_TTL) do
      listing_from(FileLayer.current.read(user, node_id: node.node_id))
    end
  rescue FileLayer::FetchError
    Current.library_unreachable = true
    nil
  rescue FileLayer::NotFound
    nil
  end

  # Public and pure so the tests can hand it bytes directly; `for` is the cached, port-reading door.
  def self.listing_from(bytes)
    zip = open_zip(bytes) or return nil

    names = []
    job = nil
    entries_by_name(zip).each do |name, entry|
      ext = ext_of(name)
      next unless FilesController::GERBER_EXTS.include?(ext)

      if ext == "gbrjob"
        job ||= entry
      else
        names << name
      end
    end
    return nil if names.empty?

    names.sort!
    listed = job && job_layer_names(job)
    stacked = listed ? names.select { |n| listed.include?(File.basename(n)) } : names
    stacked = names if stacked.empty?
    Listing.new(members: names, stacked:, job_name: job && File.basename(scrub_name(job.name)))
  rescue Zip::Error
    nil
  end

  # The one place a member name is scrubbed, public because `Previews::GerberZip` must find the
  # entry behind a name `listing_from` reported. `Zip::Entry#name` is ASCII-8BIT, so
  # `zip.find_entry(scrubbed)` misses on any non-ASCII name. Scrubbing in a second place would let
  # the two drift.
  #
  # Directories are dropped here. Last wins on a scrubbed-name collision, which only a degenerate
  # archive has.
  def self.entries_by_name(zip)
    zip.entries.reject(&:directory?).index_by { |entry| scrub_name(entry.name) }
  end

  def self.scrub_name(name) = name.to_s.dup.force_encoding(Encoding::UTF_8).scrub

  # The archive is opened in a rescue of its own, narrower in scope and wider in classes than the
  # method's (as `ThreeMfManifest.open_zip`). rubyzip raises `NoMethodError` or `ArgumentError`,
  # not `Zip::Error`, on a truncated central directory, which a truncated upload produces. Rescuing
  # those method-wide would swallow this class's own bugs, so the wide list wraps only the gem's
  # call. The block form is not used: it discards the block's value and answers a re-serialised
  # buffer. Empty bytes are refused first (`open_buffer` raises TypeError on them).
  def self.open_zip(bytes)
    return nil if bytes.nil? || bytes.empty?

    Zip::File.open_buffer(StringIO.new(bytes.b))
  rescue Zip::Error, TypeError, NoMethodError, ArgumentError
    nil
  end

  # The same document rules as `GerberSets.job_layer_names`, for a member instead of a
  # node: the job's own uncompressed size is the cap, and every failure is nil (use the directory).
  def self.job_layer_names(entry)
    return nil if entry.size.to_i > GerberSets::READ_LIMIT

    doc = JSON.parse(entry.get_input_stream.read.force_encoding(Encoding::UTF_8).scrub)
    return nil unless doc.is_a?(Hash)

    names = Array(doc["FilesAttributes"]).filter_map do |item|
      File.basename(item["Path"].to_s) if item.is_a?(Hash) && item["Path"].present?
    end
    names.any? ? names.to_set : nil
  rescue JSON::ParserError, Zip::Error
    nil
  end

  def self.ext_of(name) = File.extname(name.to_s).downcase.delete(".")
end
