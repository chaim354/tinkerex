# Links an external OAuth/OIDC account (provider + uid) to a local User. Created by
# `User.from_omniauth`.
class UserIdentity < ApplicationRecord
  belongs_to :user

  validates :provider, presence: true
  validates :uid, presence: true, uniqueness: { scope: :provider }
end
