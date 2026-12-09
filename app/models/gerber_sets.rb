# What a `.gbrjob` says a board is made of. The job file is the export's own manifest
# (`FilesAttributes[].Path` names the board's layers), so where one exists and parses, its list is
# what a job file's page stacks. Otherwise every pcb-role sibling is the set, which keeps a
# hand-made export working. `GerberArchive` applies the same rule inside a zip.
#
# The job is matched by basename among the directory's own siblings, never by path: `Path` may
# carry any prefix the CAM tool chose, including an absolute path from the author's machine, and
# resolving it would reach outside the folder or at the wrong file. A name the directory does not
# hold is dropped.
class GerberSets
  # A `.gbrjob` past this is not read: a real one is JSON naming a few dozen files, and the catalog
  # already knows the size, so the check costs no read.
  READ_LIMIT = 512 * 1024

  # The basenames one `.gbrjob` names, as a Set, or nil when there is nothing usable. Every failure
  # collapses to nil on purpose: the caller answers them all the same way (use the directory).
  #
  # `rescue JSON::ParserError` beside the port's two, never a bare `rescue`: malformed JSON is
  # routine user data, but a NoMethodError here is a bug and must stay loud. FetchError has its own
  # arm because it is an outage and also raises the layout's banner (Current).
  def self.job_layer_names(user:, node:)
    return nil if node.size.to_i > READ_LIMIT

    bytes = FileLayer.current.read(user, node_id: node.node_id)
    doc = JSON.parse(bytes.dup.force_encoding(Encoding::UTF_8).scrub)
    return nil unless doc.is_a?(Hash)

    names = Array(doc["FilesAttributes"]).filter_map do |entry|
      File.basename(entry["Path"].to_s) if entry.is_a?(Hash) && entry["Path"].present?
    end
    names.any? ? names.to_set : nil
  rescue FileLayer::FetchError
    Current.library_unreachable = true
    nil
  rescue FileLayer::NotFound, JSON::ParserError
    nil
  end
end
