# frozen_string_literal: true

RSpec.describe(GHB::XcodeCloudJobBuilder) do
  let(:old_workflow) { GHB::Workflow.new('Old')          }
  let(:new_workflow) { GHB::Workflow.new('Test')         }
  let(:enabled)      { true                              }
  let(:job)          { new_workflow.jobs[:macos_publish] }

  before do
    allow($stdout).to(receive(:puts))
    new_workflow.do_job(:variables) { do_name('Prepare Variables') }
  end

  def build
    options = instance_double(GHB::Options, xcode_cloud_publish: enabled)
    described_class.new(context: GHB::BuildContext.new(options: options, old_workflow: old_workflow, new_workflow: new_workflow)).build
  end

  context 'without --xcode_cloud_publish' do
    let(:enabled) { false }

    it 'adds no job' do
      build

      expect(new_workflow.jobs.keys).to(eq([:variables]))
    end
  end

  it 'adds the publish job' do
    build

    expect(job).to(have_attributes(name: 'macOS Publish', runs_on: 'macos-latest', needs: ['variables'], timeout_minutes: 60))
  end

  it 'runs on tags only, once the bucket is set and no other job failed' do
    build

    expect(job.if).to(eq("${{!cancelled() && github.ref_type == 'tag' && vars.XCODE_CLOUD_BUCKET != '' && needs.variables.result != 'failure'}}"))
  end

  it 'uses the publish action' do
    build

    expect(job.steps.map(&:uses)).to(eq(['cloud-officer/ci-actions/xcode-cloud/publish@v3']))
  end

  it 'passes the standard AWS settings and the App Store Connect secrets' do # rubocop:disable RSpec/ExampleLength
    build

    expect(job.steps.first.with).to(
      eq(
        'aws-access-key-id': "${{vars.AWS_ROLE_TO_ASSUME == '' && secrets.AWS_ACCESS_KEY_ID || ''}}",
        'aws-secret-access-key': "${{vars.AWS_ROLE_TO_ASSUME == '' && secrets.AWS_SECRET_ACCESS_KEY || ''}}",
        'aws-region': '${{secrets.AWS_DEFAULT_REGION}}',
        'aws-role-to-assume': '${{vars.AWS_ROLE_TO_ASSUME}}',
        'asc-key-id': '${{secrets.ASC_KEY_ID}}',
        'asc-issuer-id': '${{secrets.ASC_ISSUER_ID}}',
        'asc-private-key': '${{secrets.ASC_PRIVATE_KEY}}',
        'team-id': '${{vars.APPLE_TEAM_ID}}',
        's3-bucket': '${{vars.XCODE_CLOUD_BUCKET}}'
      )
    )
  end

  it 'lets the job assume the AWS role with GitHub OIDC' do
    build
    new_workflow.adopt_aws_role

    expect(job.permissions).to(include('id-token': 'write'))
  end

  it 'keeps the settings of the existing job' do # rubocop:disable RSpec/ExampleLength
    old_workflow.do_job(:macos_publish) do |old_job|
      old_job.do_timeout_minutes(90)
      old_job.do_step('Publish') { |step| step.do_with('s3-prefix': 'gaze') }
    end
    build

    expect([job.timeout_minutes, job.steps.first.with]).to(eq([90, { 's3-prefix': 'gaze' }]))
  end
end
