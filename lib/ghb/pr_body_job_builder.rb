# frozen_string_literal: true

require_relative '../ghb'

module GHB
  # Builds the "PR Body Check" job, which fails a pull request whose body leaves a PR template section unfilled.
  class PrBodyJobBuilder
    TEMPLATE_DIRECTORIES = ['.github', '.', 'docs'].freeze
    TEMPLATE_FILENAME = 'pull_request_template.md'
    private_constant :TEMPLATE_DIRECTORIES, :TEMPLATE_FILENAME

    def initialize(context:)
      @old_workflow = context.old_workflow
      @new_workflow = context.new_workflow
    end

    def build
      return unless pr_template?

      puts('    Adding PR body check...')

      @new_workflow.carry_job(:pr_body, from: @old_workflow) do |job|
        job.do_name('PR Body Check')
        job.do_runs_on(job.carried_from&.runs_on || DEFAULT_UBUNTU_VERSION)
        job.do_if("${{github.event_name == 'pull_request'}}")
        job.do_permissions({ contents: 'read', 'pull-requests': 'read' }) if job.permissions.empty?

        job.carry_step('PR Body') do |step|
          step.do_uses("cloud-officer/ci-actions/pr-body@#{CI_ACTIONS_VERSION}")

          step.default_with(GHB.secrets(:github_token))
        end
      end
    end

    private

    # GitHub matches the template filename case-insensitively.
    def pr_template?
      TEMPLATE_DIRECTORIES.any? do |directory|
        next false unless File.directory?(directory)

        Dir.children(directory).any? { |entry| entry.casecmp?(TEMPLATE_FILENAME) && File.file?(File.join(directory, entry)) }
      end
    end
  end
end
