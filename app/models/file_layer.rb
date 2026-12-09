# The file-layer port: the seam between the maker layer (projects, inventory, BOM, previews) and
# whatever holds the bytes. Adapters: Share (a mounted directory), S3 (the user's bucket) and
# ChunkRemote (a standalone sync server). One per deployment, chosen by LIBRARY_BACKEND.
# Rules: CLAUDE.md §14a.
module FileLayer
  # The file or version is not there. Terminal: retrying won't help, so a preview job marks the
  # preview "failed".
  NotFound = Class.new(StandardError)

  # A transient failure reaching the bytes: a 403, a 5xx, a network error, an unmounted share.
  # Distinct from NotFound on purpose: the bytes may well exist, so the caller should retry rather
  # than mark the file permanently broken.
  FetchError = Class.new(StandardError)

  # The request is wrong for this node, and no retry or reconfiguration changes that: a clobber
  # (write/move/undelete onto a name already taken), an orphaned restore, a malformed upload. The
  # client could have asked differently; it is knowable only per node at runtime, so no per-deployment
  # capability can gate it. Renders 422.
  #
  # Never NotFound for these (a duplicate-name upload must not say "File not found." about a file
  # that is there), and never FetchError (that is the retryable answer, and a clobber fails on
  # retry forever). If a caller must tell the instances apart, add a subclass, not a sibling, so
  # every existing rescue keeps working.
  #
  # Distinct from NotImplementedError, which means the deployment is mis-wired (a `write` reached
  # chunk_remote): knowable before the call, so it is capability-gated and renders 501. This class is
  # a StandardError on purpose: NotImplementedError is a ScriptError that `rescue StandardError`
  # does not catch, which is right for a wiring bug and wrong for ordinary user input.
  #
  # Not named `Unsupported`: GeneratePreviewJob::Unsupported means "no renderer for this format",
  # a terminal state that must map to a different answer.
  UnsupportedOperation = Class.new(StandardError)

  # A `write(replace: true, expect_token:)` found the store holding content the caller did not name:
  # the file changed between the editor rendering it and Save. Refused with nothing written, since
  # on a current-state-only backend the overwritten bytes would be gone for good.
  #
  # A subclass (§14a: "if a caller must branch, the answer is a subclass"), so a door that does not
  # rescue it still gets the ordinary 422 rather than a 500. Node::TextSave must rescue this class,
  # not the parent, or it would swallow the create-path clobber refusal. Not FetchError: it never
  # succeeds on retry; the caller has to re-read the file first.
  StaleContent = Class.new(UnsupportedOperation)

  # `#finalize_upload` was asked to seal a commit whose manifest names chunks storage never received.
  # Its own class because it carries `hashes`: callers read them to tell the browser exactly which
  # chunks to retry. Retryable, but not FetchError: the bytes were never confirmed to exist, which
  # is a different fact from "could not reach them right now".
  ChunksMissing = Class.new(StandardError) do
    attr_reader :hashes

    def initialize(hashes)
      super("chunks missing")
      @hashes = hashes
    end
  end

  # Cap to protect the job host when reading a whole file into memory. Applies to every backend.
  MAX_BYTES = 256 * 1024 * 1024

  class << self
    attr_writer :current

    # The adapter for this deployment. One backend per deployment, never both.
    def current
      @current ||= build
    end

    def reset!
      @current = nil
    end

    def build
      # The default is `share` because it is the only hermetic backend: defaulting to chunk_remote
      # would give an unconfigured dev or test box a connection error instead of a library.
      # Production sets LIBRARY_BACKEND explicitly everywhere.
      #
      # The name comes from LibraryBackendCheck.configured, the one reading of LIBRARY_BACKEND (nil,
      # a member of NAMES, or UnknownBackend). Every arm hands that name to check! rather than
      # letting it re-derive one, so the backend built here is always the backend that was checked.
      backend = LibraryBackendCheck.configured || "share"
      case backend
      when "share"
        # Validate before constructing: Share.new would raise a bare KeyError on a missing
        # LIBRARY_PATH. The boot guard is skipped in test and reads ENV once, so the factory asks too.
        LibraryBackendCheck.check!(backend:)
        Share.new
      when "s3"
        # S3.from_env fetches five knobs, so a bare KeyError would name only one of them; check!
        # names them all at once.
        LibraryBackendCheck.check!(backend:)
        S3.from_env
      # check! here because CHUNK_REMOTE_URL, SYNC_ADMIN_TOKEN and SYNC_PUBLIC_URL are all fetched
      # lazily; without it a missing knob surfaces on someone's first request instead of at boot.
      when "chunk_remote"
        LibraryBackendCheck.check!(backend:)
        ChunkRemote.new
      else
        # Not an operator's typo (`configured` refused that): a name in NAMES with no arm here,
        # which factory_test.rb pins against.
        raise ArgumentError, "LIBRARY_BACKEND #{backend.inspect} is a known name with no adapter arm"
      end
    end
  end
end
