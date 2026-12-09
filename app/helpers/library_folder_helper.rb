module LibraryFolderHelper
  # The folder sentence has three states, told apart by LIBRARY_HOST_PATH inside the container:
  # unset (a Kamal destination), empty (compose, the file's own folder is the library), or the path
  # as typed. This module is the variable's one reader in app/, and it must never become a path the
  # process opens: it is display-only, which is why it may come from the person unchecked.
  # `tag.code` escapes it.
  def library_folder_label
    value = ENV["LIBRARY_HOST_PATH"]
    return "The library folder on the server" if value.nil?

    value = value.strip
    return safe_join([ "The folder your ", tag.code("docker-compose.yml"), " is in" ]) if value.empty?

    tag.code(value)
  end

  # The same three states as plain text, for the folder chooser's root label, an attribute that
  # cannot carry markup.
  def library_folder_text
    value = ENV["LIBRARY_HOST_PATH"]
    return "The library folder on the server" if value.nil?
    return "The folder your docker-compose.yml is in" if value.strip.empty?

    value.strip
  end

  # The library as it is now: the mount's label plus the folder chosen inside it
  # (Tinkerex::LibraryRoot). Still display-only: nothing opens the joined path.
  def library_root_label(relative = Tinkerex::LibraryRoot.relative)
    return library_folder_label if relative.blank?

    host = ENV["LIBRARY_HOST_PATH"].to_s.strip
    return tag.code("#{host.chomp('/')}/#{relative}") if host.present?

    safe_join([ library_folder_label, ", in its folder ", tag.code(relative) ])
  end
end
