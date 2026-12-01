# frozen_string_literal: true

require_relative '../ghb'

module GHB
  # Builds the "macOS Publish" job, which publishes what Xcode Cloud built for a tag.
  class XcodeCloudJobBuilder
    PUBLISH_SETTINGS = {
      'asc-key-id': '${{secrets.ASC_KEY_ID}}',
      'asc-issuer-id': '${{secrets.ASC_ISSUER_ID}}',
      'asc-private-key': '${{secrets.ASC_PRIVATE_KEY}}',
      'team-id': '${{vars.APPLE_TEAM_ID}}',
      's3-bucket': '${{vars.XCODE_CLOUD_BUCKET}}'
    }.freeze
    private_constant :PUBLISH_SETTINGS

    # Longer than the action's default wait for the Xcode Cloud build.
    JOB_TIMEOUT_MINUTES = 60
    private_constant :JOB_TIMEOUT_MINUTES

    def initialize(context:)
      @options = context.options
      @old_workflow = context.old_workflow
      @new_workflow = context.new_workflow
    end

    def build
      return unless @options.xcode_cloud_publish

      puts('    Adding xcode cloud publish...')
      needs = @new_workflow.deploy_needs
      if_statement = build_if_statement(needs)

      @new_workflow.carry_job(:macos_publish, from: @old_workflow) do |job|
        job.do_name('macOS Publish')
        job.do_runs_on(DEFAULT_MACOS_VERSION)
        job.do_needs(needs)
        job.do_if(if_statement)
        job.do_timeout_minutes(JOB_TIMEOUT_MINUTES) if job.timeout_minutes.nil?

        job.carry_step('Publish') do |step|
          step.do_uses("cloud-officer/ci-actions/xcode-cloud/publish@#{CI_ACTIONS_VERSION}")
          step.default_with(GHB.secrets(:aws).merge(PUBLISH_SETTINGS))
        end
      end
    end

    private

    def build_if_statement(needs)
      conditions = ['!cancelled()', "github.ref_type == 'tag'", "vars.XCODE_CLOUD_BUCKET != ''"]
      conditions += needs.map { |job| "needs.#{job}.result != 'failure'" }

      "${{#{conditions.join(' && ')}}}"
    end
  end
end
