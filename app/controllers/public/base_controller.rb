module Public
  # The sessionless base. ActionController::Base, not ApplicationController: a public page never
  # reads the session, so it must not inherit `authenticate_user!` or anything that would let a
  # template branch on who is looking. architecture_invariants_test.rb asserts this superclass and
  # scans app/controllers/public and app/views/public for session reads.
  class BaseController < ActionController::Base
    layout "application"
    helper_method :public_surface?

    # One per-IP budget over the whole anonymous surface. Every action here does real work (thumbnail
    # backfills, geometry jobs, streaming bytes on share) that is free to the visitor. Far above a
    # person (a page of sixty covers is 61 requests), far below a scraper
    # (public_throttle_test.rb).
    ANONYMOUS_REQUESTS_PER_MINUTE = 600
    rate_limit to: ANONYMOUS_REQUESTS_PER_MINUTE, within: 1.minute,
               with: -> { refuse(:too_many_requests, "Too many requests", "Too many requests — try again in a minute.") }
    # An unreachable library is a 503 on every public page: retryable, never "gone" (§14a).
    rescue_from FileLayer::FetchError do
      refuse(:service_unavailable, "Not available", "Not available right now — try again in a moment.")
    end

    # The anonymous shell even for a signed-in owner: what a visitor sees is the honest preview.
    def public_surface? = true
    # Private, or Rails counts it as an action. `helper_method` still reaches it through `send`.
    private :public_surface?

    private

    # A refusal a visitor can read: one sentence, no layout (a throttled scraper must not buy a full
    # render, and an unreachable library must not be asked to draw the shell), and no detail about
    # the cause. Built here rather than in a template so template_hygiene_test.rb's sweep is not
    # missing a template no signed-in page renders.
    def refuse(status, title, sentence)
      tag = helpers.tag
      head = tag.head do
        tag.meta(charset: "utf-8") + tag.meta(name: "viewport", content: "width=device-width, initial-scale=1") +
          tag.meta(name: "robots", content: "noindex") + tag.title("#{title} — Tinkerex")
      end
      render html: helpers.safe_join([ "<!DOCTYPE html>".html_safe, tag.html(head + tag.body(tag.p(sentence)), lang: "en") ], "\n"),
             status:, layout: false
    end

    def owner!
      User.find_by!(handle: params[:handle].to_s.downcase)
    end

    # A private project is a 404 to everyone, its owner included: the page does not consult the
    # session, so it cannot know. An unlisted one needs its token, compared in constant time.
    #
    # The `blank?` refusal is load-bearing: `secure_compare("", "")` is true, so a project whose
    # token is NULL (visibility flipped with update_column, skipping the callback that mints it)
    # would be readable by anyone who omits `k`. That row must fail closed.
    def public_project!
      owner = owner!
      project = owner.projects.published.find_by!(slug: params[:slug])
      raise ActiveRecord::RecordNotFound if project.unlisted? && !unlisted_token_ok?(project)

      project.publication
    end

    def unlisted_token_ok?(project)
      expected = project.unlisted_token.to_s
      given = params[:k].to_s
      return false if expected.blank? || given.blank?

      ActiveSupport::SecurityUtils.secure_compare(expected, given)
    end
  end
end
