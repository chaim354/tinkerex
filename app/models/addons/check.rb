module Addons
  # What `bin/rails "addons:check[PATH]"` runs; tinkerex-addons' bin/publish runs it before a
  # bundle ships. Two halves:
  #
  #   - `Registry.problems`: the host's own definition of a skipped manifest, never a second copy
  #     that could drift from the rules this host enforces.
  #   - checks only a directory on disk can answer, for each manifest that would build: its
  #     `<key>/` folder, its `entry` and every `pins` file exist and resolve inside PATH.
  #
  # The key must be one path segment, refused before any join, and nothing may resolve outside
  # PATH. It is refused here rather than in Registry, because refusing it there would change what
  # production serves. Symlinks are compared by realpath on both sides (macOS's /var is a link);
  # one reaching outside PATH is refused because Docker's COPY carries it as a link, which dangles
  # in the addons image.
  #
  # Reads PATH through Source::Local, never Source.current: a check must not touch the network, a
  # cache, or whichever source this process is configured with.
  class Check
    Result = Data.define(:count, :problems) do
      def ok? = problems.empty?
    end

    KEY_REASON = "key must be a single path segment (it becomes /tools/<key> and the <key>/ folder)"

    def self.run(path) = new(path).run

    def initialize(path) = @root = Pathname.new(path.to_s)

    def run
      raise Source::Error, "#{@root} is not a directory" unless @root.directory?

      @real_root = @root.realpath
      index = Source::Local.new(@root).manifests
      built = index.filter_map { |m| (addon = Registry.build(m)) && [ addon, m ] }
      opens_problems = built.flat_map { |addon, manifest| dropped_opens_for(addon, manifest) }
      file_problems = built.flat_map { |addon, _manifest| files_for(addon) }
      Result.new(count: index.size, problems: Registry.problems(index) + opens_problems + file_problems)
    end

    private

    # An `opens` entry Registry drops silently (one bad entry must not take a tool down); this is
    # where the author learns of it. The same `opens_partition` decides both, so this reports
    # exactly what production drops.
    def dropped_opens_for(addon, manifest)
      Registry.opens_partition(manifest["opens"]).last.map do |entry|
        { key: addon.key, reason: "opens: #{entry.inspect} is not an extension" }
      end
    end

    def files_for(addon)
      key = addon.key
      return [ { key:, reason: KEY_REASON } ] unless segment?(key)
      unless routable?(key)
        return [ { key:, reason: "/tools/#{key} does not reach this tool — the host routes that URL elsewhere" } ]
      end

      dir = @root.join(key)
      return [ { key:, reason: "no #{key}/ directory beside manifests.json" } ] unless dir.directory?
      return [ { key:, reason: "#{key}/ #{outside}" } ] unless inside?(dir)

      { "entry" => addon.entry }.merge(addon.pins.to_h { |spec, file| [ "pin #{spec.to_s.inspect}", file ] })
                                .filter_map do |label, file|
        reason = file_problem(dir, file.to_s)
        { key:, reason: "#{label}: #{reason}" } if reason
      end
    end

    def segment?(key) = !key.empty? && !key.include?("/") && !key.include?("\0") && !%w[. ..].include?(key)

    # The real router decides whether /tools/<key> reaches this tool, never a list of reserved names
    # that would drift when a route is added. A key the router splits (`a.b` -> format "b") or an
    # earlier route shadows builds and lists fine, then opens a different page.
    def routable?(key)
      route = Rails.application.routes.recognize_path("/tools/#{ERB::Util.url_encode(key)}")
      route[:controller] == "tools/addons" && route[:action] == "show" && route[:key] == key
    rescue ActionController::RoutingError
      false
    end

    # Reject, never normalize: the same guard the asset proxy uses, so a path this check passes is
    # one the host will serve.
    def file_problem(dir, file)
      Source.validate_asset_path!(file)
      return "#{file} does not exist" unless dir.join(file).file?

      "#{file} #{outside}" unless inside?(dir.join(file))
    rescue Source::Error => e
      "#{file} is not a safe path (#{e.message})"
    end

    def inside?(path) = path.realpath.ascend.include?(@real_root)

    def outside = "resolves outside #{@root} (a symlink the image would not carry)"
  end
end
