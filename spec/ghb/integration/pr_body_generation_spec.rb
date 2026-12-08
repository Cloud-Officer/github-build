# frozen_string_literal: true

RSpec.describe('PR body check generation') do # rubocop:disable RSpec/DescribeClass
  let(:ruby_version) do
    config = Psych.safe_load_file("#{__dir__}/../../../config/languages.yaml")
    config.dig('ruby', 'setup_options').find { |option| option['name'] == 'ruby-version' }['value']
  end
  let(:argv) do
    %w[--organization test-org --skip_repository_settings --skip_gitignore --skip_slack]
  end
  let(:app) { GHB::Application.new(argv) }

  around do |example|
    Dir.mktmpdir('ghb-pr-body') do |dir|
      Dir.chdir(dir) { example.run } # rubocop:disable ThreadSafety/DirChdir
    end
  end

  before do
    File.write('app.rb', "puts 'hello'\n")
    File.write('Gemfile', "source 'https://rubygems.org'\n")
    File.write('.ruby-version', "#{ruby_version}\n")
    allow($stdout).to(receive(:puts))
  end

  context 'when the repository has a PR template' do
    before do
      FileUtils.mkdir_p('.github')
      File.write('.github/PULL_REQUEST_TEMPLATE.md', "## Summary\n")
    end

    it 'adds the PR body job and requires its check' do # rubocop:disable RSpec/MultipleExpectations
      app.execute

      workflow = Psych.safe_load_file('.github/workflows/build.yml')
      expect(workflow.dig('jobs', 'pr_body', 'steps', 0, 'uses')).to(eq('cloud-officer/ci-actions/pr-body@v3'))
      expect(app.instance_variable_get(:@required_status_checks)).to(include('PR Body Check'))
    end

    it 'keeps pull request body edits as a build trigger' do
      app.execute

      workflow = Psych.safe_load_file('.github/workflows/build.yml')
      expect(workflow.dig('on', 'pull_request', 'types')).to(include('edited', 'opened', 'synchronize'))
    end
  end

  context 'when the repository has no PR template' do
    it 'does not add the PR body job' do
      app.execute

      workflow = Psych.safe_load_file('.github/workflows/build.yml')
      expect(workflow['jobs']).not_to(have_key('pr_body'))
    end
  end
end
