# THE ONBOARDING WIZARD (2026-11-09; docs/superpowers/specs/2026-11-09-onboarding-wizard-design.md):
# five pages a person walks once — Choose, Tour, Project, Files, Done — on one of two tracks, `files`
# (laser, CNC, electronics, documents) or `models` (3D printing). The track lives in the URL, where
# config/routes.rb constrains it, and is never stored. The one piece of state is
# `users.onboarding_pending`: the doors that make an account for a person set it, Recent sends a
# pending account here (HomeController#index, the only redirect in), and Skip or a project made here
# clears it. Anyone can walk it again from Recent's Getting started panel or from Help.
#
# This controller is Choose; the other steps are Welcome::ToursController, Welcome::ProjectsController,
# Welcome::FilesController and Welcome::CompletionsController, with Skip at Welcome::SkipsController.
# What they share is Welcome::Wizard.
class WelcomeController < ApplicationController
  STEPS = { choose: "Choose", tour: "Tour", project: "Project", files: "Files", done: "Done" }.freeze

  # THE FILES TRACK OFFERS EVERY KIND BUT `print`, which is the 3D track's — stated there, not asked.
  FILES_KINDS = (Maker::Project::KINDS - %w[print]).freeze

  def show; end
end
