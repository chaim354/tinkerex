class User < ApplicationRecord
  include User::Attachments
  include User::LibraryAccess
  include User::ProjectFiling

  has_many :devices, dependent: :destroy
  has_many :nodes, dependent: :destroy
  # The manifests FileLayer::ChunkRemote reads, mirrored from the sync server (CLAUDE.md §5); only
  # chunk_remote writes rows. `dependent:` is required: the table has a real foreign key to `users`,
  # so without it `user.destroy` raises InvalidForeignKey. `:delete_all` because there is one row
  # per chunk per version and none has callbacks.
  has_many :remote_manifest_chunks, dependent: :delete_all

  # This user's own device token on the sync server, so each maker user reaches their own remote
  # library (CLAUDE.md §8). Nil until the first library write; ChunkRemote::Provisioning fills it.
  # Non-deterministic on purpose: nothing queries by this value, and deterministic encryption would
  # leak equality between rows. Written out explicitly so a changed Rails default cannot flip it.
  encrypts :sync_device_token, deterministic: false

  # Adding a user-scoped table? It needs a line here (or a parent that has one). Tenant cleanup is
  # these `dependent:`s and nothing else; no foreign key backs them. test/models/tenant_cleanup_test.rb
  # derives the table list from the schema and fails until a new table's cleanup is decided.
  has_many :items, dependent: :destroy
  has_many :tags, dependent: :destroy
  has_many :taggings, dependent: :destroy
  has_many :file_attachments, dependent: :destroy
  has_many :collections, dependent: :destroy
  has_many :tasks, dependent: :destroy
  has_many :projects, dependent: :destroy
  has_many :build_log_entries, dependent: :destroy
  has_many :locations, dependent: :destroy
  has_many :suppliers, dependent: :destroy
  has_many :filing_rules, dependent: :destroy
  has_many :repo_edits, dependent: :destroy
  # The asymmetry is the point; do not normalise either onto the other. Items must `:destroy`
  # because InventoryItem's `before_destroy :release_bom_lines` must run per row (§14d). The ledger
  # must `:delete_all` because InventoryTransaction raises ReadOnlyRecord on any record destroy, so
  # `:destroy` would fail the whole account deletion. Declaration order is not what makes it safe.
  has_many :inventory_items, dependent: :destroy
  has_many :inventory_transactions, dependent: :delete_all
  has_many :previews, dependent: :destroy
  has_many :boms, dependent: :destroy
  has_many :bom_lines, dependent: :destroy
  has_many :connections, dependent: :destroy
  # Also destroyed with their project; this line is the tenant sweep's own door.
  has_many :calculations, dependent: :destroy
  # Also destroyed with their project; this line is the tenant sweep's own door.
  has_many :project_blocks, dependent: :destroy
  has_many :pins, dependent: :destroy
  has_many :stack_exclusions, dependent: :destroy
  has_many :releases, dependent: :destroy
  has_many :release_files, dependent: :destroy
  has_many :addon_states, dependent: :destroy
  has_many :notes, dependent: :destroy
  has_many :file_links, dependent: :destroy
  has_many :sheets, dependent: :destroy
  has_many :models, dependent: :destroy
  has_many :print_runs, through: :models, source: :print_runs
  has_many :shelves, dependent: :destroy
  has_many :shelf_groups, dependent: :destroy
  has_many :identities, class_name: "UserIdentity", dependent: :destroy

  # Web sign-in (CLAUDE.md §8). Device tokens are a separate layer (Device) that none of these
  # modules touches; `:timeoutable` expires web sessions only. `:lockable` locks nothing (lock
  # strategy :none) and stays only so a lock set earlier still lapses: see config/initializers/devise.rb.
  devise :database_authenticatable, :registerable, :recoverable, :rememberable,
         :validatable, :confirmable, :lockable, :trackable, :timeoutable,
         :omniauthable, omniauth_providers: %i[openid_connect]

  # Vestigial: nothing reads it, since `password_required?` asks about the password itself. Kept
  # only because test files still pass `omniauth_signup:` to `User.create!`. Not a column.
  attr_accessor :omniauth_signup

  # Passwordless accounts come from server-side flows, never a human web signup, so they get no
  # confirmation email. This also keeps unit tests that create such users off the Devise mailer,
  # which needs a routed Devise mapping.
  before_create :skip_passwordless_confirmation_notification

  def skip_passwordless_confirmation_notification
    skip_confirmation_notification! if respond_to?(:skip_confirmation_notification!) &&
                                       encrypted_password.blank? && password.blank?
  end
  private :skip_passwordless_confirmation_notification

  # A new password signs out every device. Devise ends other browser sessions through the password
  # salt; device tokens carry nothing of the password, so they must be revoked here.
  #
  # A callback on the column, not a call at each door, so every way of changing a password (and any
  # future one) is covered. `after_update`, because a create is not a change: a new account has no
  # devices. It runs in the save's transaction, so a refused password revokes nothing. On
  # chunk_remote each device's sync token survives (no revoke door on the wire yet;
  # Device#sync_device_id records which one to revoke). Guard:
  # test/integration/web/password_change_revokes_devices_test.rb.
  after_update :revoke_devices_after_password_change, if: :saved_change_to_encrypted_password?

  def revoke_devices_after_password_change
    Device.where(user_id: id).delete_all
  end
  private :revoke_devices_after_password_change

  normalizes :email, with: ->(e) { e.to_s.strip.downcase }

  # Who may manage accounts. The demo account never may, whatever its row says, because strangers
  # are signed into it by one click. Every gate asks this, never `admin?` alone.
  def can_manage_accounts? = admin? && !Tinkerex::Demo.demo?(self)

  # The accounts `can_manage_accounts?` says yes to, as a query. With no demo configured,
  # `email <> ''` excludes nobody, since an email is never blank.
  scope :account_managers, -> { where(admin: true).where.not(email: Tinkerex::Demo.email.to_s) }

  # A count, not a lock: two admins acting in the same instant can both pass it.
  # `tinkerex:admin` repairs a server left with none.
  def last_account_manager? = can_manage_accounts? && !User.account_managers.where.not(id:).exists?

  # The handle is the first segment of every public URL (/u/<handle>/<slug>): lowercase, URL-safe,
  # unique, and locked while any project is unlisted or public. Nullable until first published.
  #
  # 2-32 characters; the middle group is what makes a one-character handle invalid. The regex, the
  # error message and the form's `pattern` attribute must agree. One string serves Ruby and HTML:
  # the browser compiles `pattern` with the `v` flag, where an unescaped `-` in a class throws and
  # the browser then validates nothing, so the hyphen stays escaped. Guard: user_handle_test.rb.
  HANDLE_PATTERN = "[a-z0-9][a-z0-9\\-]{0,30}[a-z0-9]".freeze
  HANDLE_RE = /\A#{HANDLE_PATTERN}\z/
  # The app's own top-level path segments (config/routes.rb) and obvious impersonation targets;
  # `u` so /u/u/... cannot be minted. Defence in depth for a future bare /<handle> route.
  RESERVED_HANDLES = %w[
    u explore admin administrator api v1 assets rails up files projects models tools settings
    trash search tags inventory shelves suppliers locations repos library notes attachments
    build_log_entries users login logout sign_in sign_up signin signup register account
    connections csp-violation-report sheets tasks calculations
    tinkerex support help about root www mail
  ].freeze

  normalizes :handle, with: ->(h) { h.to_s.strip.downcase.presence }
  validates :handle, allow_nil: true, uniqueness: true,
            format: { with: HANDLE_RE, message: "is 2–32 characters of a–z, 0–9 and hyphens, starting and ending with a letter or digit" },
            exclusion: { in: RESERVED_HANDLES, message: "is reserved" }
  validate :handle_is_locked_while_published, on: :update

  def handle_locked? = projects.published.exists?

  # Memoised, so the rail and the Tools page read the one row the request loaded.
  def tool_pins = @tool_pins ||= ToolPins.new(self)

  def catalogue_models(cap: nil) = Model::Intake.for_user(user: self, cap:)

  # The catalogued model whose strip the Library shows in this folder, or nil (Model::Folder).
  def model_shown_in_folder(folder_node_id) = Model::Folder.model_in(self, folder_node_id)

  # A dry run unless `apply:`.
  def prune_models(apply: false) = Model::Intake::Prune.for_user(user: self, apply:)

  # extension => the Projects/<slug>/ subfolder it files into, seeded on first read. Not memoised.
  def filing_rule_lookup = FilingRule::Lookup.for(self)

  # The Settings page's read: a shelf row for every folder a filing rule names, made on the way in
  # (Shelf::Catalog.ensure!).
  def ensure_default_shelves! = Shelf::Catalog.ensure!(self)

  # The Settings hub's count of shelves, without writing (Shelf::Catalog.count_for).
  def shelf_count = Shelf::Catalog.count_for(self)

  # The print composer's datalists: every printer and material this user has logged, for "Log a
  # print" on the model page and the Library's model strip alike. Two distinct plucks, constant in N.
  #
  # `unscope(:order)`: the association comes through Model#print_runs, which orders by
  # `printed_on, id`, and Postgres refuses a SELECT DISTINCT ordered by a column it does not
  # select. SQLite runs it, so only a Postgres deployment would see the page fail.
  def print_run_choices
    runs = print_runs.unscope(:order)
    [ runs.where.not(printer: [ nil, "" ]).distinct.pluck(:printer),
      runs.where.not(material: [ nil, "" ]).distinct.pluck(:material) ]
  end

  # The one spelling of "when did a library scan last finish". scanreload_controller.js compares
  # the poll's answer to the rendered value as a string, so both sides must format identically or
  # the page reloads forever or never. Microseconds, not seconds: two scans in one second would
  # read as one (§15).
  def library_scanned_stamp = library_scanned_at&.iso8601(6)

  # A claimed handle is frozen while anything is published: a rename would 404 every link handed
  # out. The first claim is never blocked.
  #
  # `will_save_change_to_handle?` / `handle_in_database`, not `handle_changed?` / `handle_was`: they
  # diverge after save, and the after-save reading silently stops guarding.
  def handle_is_locked_while_published
    return unless will_save_change_to_handle? && handle_in_database.present? && handle_locked?

    errors.add(:handle, "can't change while a project is unlisted or public")
  end
  # Not a bare `private`: there is no private section, and one here would take `password_set?` and
  # `next_seq!` (called from outside) private with it.
  private :handle_is_locked_while_published

  # Find or create a User from an OmniAuth auth hash.
  #
  # Security: auto-linking by email is account-takeover-prone, so it is gated.
  #   * A returning identity (provider+uid) always maps to its user.
  #   * An email links to an existing account only when the IdP asserts it verified AND that
  #     account has no local password, so a misconfigured IdP asserting a victim's address cannot
  #     hijack their password login.
  #   * Otherwise a fresh account is created.
  def self.from_omniauth(auth)
    provider = auth[:provider] || auth["provider"]
    uid      = auth[:uid]      || auth["uid"]
    info     = auth[:info]     || auth["info"] || {}
    email    = info[:email]    || info["email"]
    verified = omniauth_email_verified?(auth, info)

    identity = UserIdentity.find_by(provider:, uid:)
    return identity.user if identity

    existing = email.present? ? find_by(email:) : nil
    user =
      if existing && verified && !existing.password_set?
        existing
      elsif existing
        # Refuse rather than attach; the caller surfaces a generic SSO failure.
        raise AccountLinkRefused, "email already linked to an account"
      else
        # The default is off; every account-creation door sets it explicitly, and this is one.
        new(email:, onboarding_pending: true)
      end

    # The IdP delivered the email, so treat it as confirmed.
    user.skip_confirmation! if user.respond_to?(:skip_confirmation!) && user.confirmed_at.nil?
    user.confirmed_at ||= Time.current if user.email.present?
    user.omniauth_signup = true
    user.save!
    user.identities.find_or_create_by!(provider:, uid:)
    user
  end

  class AccountLinkRefused < StandardError; end

  # Devise stores `""` for passwordless accounts, and bcrypt never matches an empty digest.
  def password_set?
    encrypted_password.present?
  end

  # A password is required only when one is being set, so passwordless accounts stay valid. It
  # asks about the password, never about the account shape: every Devise password validator
  # (length and confirmation) is conditioned on this, so an "or the account is identity-linked" arm
  # would exempt a set password from being checked. Pinned in user_devise_model_test.rb.
  def password_required?
    return false if encrypted_password.blank? && password.blank?
    super
  end

  # Only an explicit truthy `email_verified` claim counts; strategies put it in `info` or
  # `extra.raw_info`.
  def self.omniauth_email_verified?(auth, info)
    raw = (auth[:extra] || auth["extra"] || {})
    raw = (raw[:raw_info] || raw["raw_info"] || raw)
    claim = info[:email_verified] || info["email_verified"] ||
            raw[:email_verified] || raw["email_verified"]
    claim == true || claim.to_s == "true"
  end

  # `head_seq` is the sync server's changelog sequence, handed to a joining device as its starting
  # cursor. `next_seq!` has no caller here and is kept anyway (CLAUDE.md §14e), not dead code; its
  # lock-ordering rule lives in the tinkerex-sync repository. Nothing in this process runs the commit
  # path that rule orders, so neither the rule nor a pooler boot guard for it belongs here.
  def next_seq!
    lock!
    new_seq = head_seq + 1
    update_column(:head_seq, new_seq)
    new_seq
  end
end
