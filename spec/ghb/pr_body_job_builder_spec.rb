# frozen_string_literal: true

require 'tmpdir'

RSpec.describe(GHB::PrBodyJobBuilder) do
  around do |example|
    Dir.mktmpdir('ghb-pr-body') do |dir|
      Dir.chdir(dir) { example.run } # rubocop:disable ThreadSafety/DirChdir
    end
  end

  before { allow($stdout).to(receive(:puts)) }

  def build(old_workflow: GHB::Workflow.new('Old'))
    new_workflow = GHB::Workflow.new('Test')
    described_class.new(context: GHB::BuildContext.new(options: nil, old_workflow: old_workflow, new_workflow: new_workflow)).build
    new_workflow
  end

  def write_template(path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "## Summary\n")
  end

  it 'adds no job when the repository has no PR template' do
    expect(build.jobs).to(be_empty)
  end

  it 'ignores a directory named like the template' do
    FileUtils.mkdir_p('.github/pull_request_template.md')

    expect(build.jobs).to(be_empty)
  end

  ['.github/pull_request_template.md', '.github/PULL_REQUEST_TEMPLATE.md', 'PULL_REQUEST_TEMPLATE.md', 'docs/Pull_Request_Template.md'].each do |path|
    it "adds the job when the template is at #{path}" do
      write_template(path)

      expect(build.jobs).to(have_key(:pr_body))
    end
  end

  it 'runs the pr-body action only on pull_request events, independent of other jobs' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
    write_template('.github/pull_request_template.md')

    job = build.jobs[:pr_body]
    step = job.steps.first

    expect(job.name).to(eq('PR Body Check'))
    expect(job.if).to(eq("${{github.event_name == 'pull_request'}}"))
    expect(job.needs).to(be_nil.or(be_empty))
    expect(job.permissions).to(eq({ contents: 'read', 'pull-requests': 'read' }))
    expect(step.uses).to(eq('cloud-officer/ci-actions/pr-body@v3'))
    expect(step.with).to(eq({ 'github-token': '${{github.token}}' }))
  end

  it 'keeps the runner, permissions and inputs customised in the existing workflow' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
    write_template('.github/pull_request_template.md')
    old_workflow = GHB::Workflow.new('Old')
    old_workflow.do_job(:pr_body) do
      do_name('PR Body Check')
      do_runs_on('ubuntu-24.04')
      do_permissions({ contents: 'read', 'pull-requests': 'write' })
      do_step('PR Body') do
        do_uses('cloud-officer/ci-actions/pr-body@v3')
        do_with({ 'github-token': '${{secrets.CUSTOM_TOKEN}}' })
      end
    end

    job = build(old_workflow: old_workflow).jobs[:pr_body]

    expect(job.runs_on).to(eq('ubuntu-24.04'))
    expect(job.permissions).to(eq({ contents: 'read', 'pull-requests': 'write' }))
    expect(job.steps.first.with[:'github-token']).to(eq('${{secrets.CUSTOM_TOKEN}}'))
  end
end
