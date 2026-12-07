# frozen_string_literal: true

RSpec.describe(GHB::Workflow) do # rubocop:disable RSpec/SpecFilePathFormat
  describe '#initialize' do
    it 'creates a workflow with a name' do
      workflow = described_class.new('Build')
      expect(workflow.name).to(eq('Build'))
    end

    it 'initializes with default empty values' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow = described_class.new('Test')

      expect(workflow.run_name).to(be_nil)
      expect(workflow.on).to(eq({}))
      expect(workflow.permissions).to(eq({}))
      expect(workflow.env).to(eq({}))
      expect(workflow.defaults).to(eq({}))
      expect(workflow.concurrency).to(eq({}))
      expect(workflow.jobs).to(eq({}))
    end
  end

  describe 'do_* methods' do
    let(:workflow) { described_class.new('Test') }

    it '#do_name sets the name' do
      workflow.do_name('New Name')
      expect(workflow.name).to(eq('New Name'))
    end

    it '#do_run_name sets the run name' do
      workflow.do_run_name('Deploy to ${{ github.ref }}')
      expect(workflow.run_name).to(eq('Deploy to ${{ github.ref }}'))
    end

    it '#do_on sets the trigger events' do
      workflow.do_on({ push: { branches: ['main'] }, pull_request: {} })
      expect(workflow.on).to(eq({ push: { branches: ['main'] }, pull_request: {} }))
    end

    it '#do_permissions sets permissions' do
      workflow.do_permissions({ contents: 'read', packages: 'write' })
      expect(workflow.permissions).to(eq({ contents: 'read', packages: 'write' }))
    end

    it '#do_env sets env' do
      workflow.do_env({ NODE_ENV: 'production' })
      expect(workflow.env).to(eq({ NODE_ENV: 'production' }))
    end

    it '#do_defaults sets defaults' do
      workflow.do_defaults({ run: { shell: 'bash', working_directory: 'src' } })
      expect(workflow.defaults).to(eq({ run: { shell: 'bash', working_directory: 'src' } }))
    end

    it '#do_concurrency sets concurrency' do
      workflow.do_concurrency({ group: '${{ github.workflow }}', cancel_in_progress: true })
      expect(workflow.concurrency).to(eq({ group: '${{ github.workflow }}', cancel_in_progress: true }))
    end

    it '#do_on does not change value when nil' do
      workflow.do_on(nil)
      expect(workflow.on).to(eq({}))
    end

    it '#do_permissions does not change value when nil' do
      workflow.do_permissions(nil)
      expect(workflow.permissions).to(eq({}))
    end

    it '#do_env does not change value when nil' do
      workflow.do_env(nil)
      expect(workflow.env).to(eq({}))
    end

    it '#do_defaults does not change value when nil' do
      workflow.do_defaults(nil)
      expect(workflow.defaults).to(eq({}))
    end

    it '#do_concurrency does not change value when nil' do
      workflow.do_concurrency(nil)
      expect(workflow.concurrency).to(eq({}))
    end
  end

  describe '#carry_job' do
    let(:old_workflow) do
      described_class.new('Old').tap do |old|
        old.do_job(:build) { do_runs_on('macos-15') }
      end
    end
    let(:workflow) { described_class.new('Test') }

    it 'carries the same-id job over from the old workflow before the block runs' do # rubocop:disable RSpec/MultipleExpectations
      runs_on_seen = nil

      workflow.carry_job(:build, from: old_workflow) { |job| runs_on_seen = job.runs_on }

      expect(runs_on_seen).to(eq('macos-15'))
      expect(workflow.jobs[:build].carried_from).to(equal(old_workflow.jobs[:build]))
    end

    it 'builds a fresh job when the old workflow has no job with that id' do # rubocop:disable RSpec/MultipleExpectations
      workflow.carry_job(:lint, from: old_workflow) { do_name('Lint') }

      expect(workflow.jobs[:lint].name).to(eq('Lint'))
      expect(workflow.jobs[:lint].carried_from).to(be_nil)
    end
  end

  describe '#do_job' do
    let(:workflow) { described_class.new('Test') }

    it 'adds a job to the workflow' do # rubocop:disable RSpec/MultipleExpectations
      workflow.do_job(:build) { do_name('Build') }
      expect(workflow.jobs).to(have_key(:build))
      expect(workflow.jobs[:build]).to(be_a(GHB::Job))
    end

    it 'executes block on job' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow.do_job(:build) do
        do_name('Build Job')
        do_runs_on('ubuntu-latest')
      end

      job = workflow.jobs[:build]
      expect(job.name).to(eq('Build Job'))
      expect(job.runs_on).to(eq('ubuntu-latest'))
    end

    it 'adds multiple jobs' do
      workflow.do_job(:lint) { do_name('Lint') }
      workflow.do_job(:test) { do_name('Test') }
      workflow.do_job(:deploy) { do_name('Deploy') }

      expect(workflow.jobs.keys).to(eq(%i[lint test deploy]))
    end

    it 'yields the stored job to a block that declares a parameter' do
      yielded = nil

      workflow.do_job(:build) { |job| yielded = job }

      expect(yielded).to(equal(workflow.jobs[:build]))
    end

    it 'keeps the caller as self inside a block that declares a parameter' do
      self_inside = nil

      workflow.do_job(:build) { |_job| self_inside = self }

      expect(self_inside).to(equal(self))
    end

    it 'evaluates a parameterless block with the job as self' do
      self_inside = nil

      workflow.do_job(:build) { self_inside = self }

      expect(self_inside).to(equal(workflow.jobs[:build]))
    end

    it 'adds a job without a block' do
      workflow.do_job(:build)

      expect(workflow.jobs[:build].steps).to(eq([]))
    end
  end

  describe '#read' do
    let(:workflow) { described_class.new('Test') }
    let(:yaml_content) do
      <<~YAML
        name: CI
        run-name: Build ${{ github.sha }}
        "on":
          push:
            branches: [main]
          pull_request:
        permissions:
          contents: read
        env:
          CI: "true"
        defaults:
          run:
            shell: bash
        concurrency:
          group: ci-${{ github.ref }}
          cancel-in-progress: true
        jobs:
          build:
            name: Build
            runs-on: ubuntu-latest
            timeout-minutes: 30
            steps:
              - name: Checkout
                uses: actions/checkout@v4
              - name: Run tests
                run: npm test
      YAML
    end

    before do
      allow(File).to(receive(:read).and_return(yaml_content.dup))
    end

    it 'reads workflow from file' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow.read('build.yml')

      expect(workflow.name).to(eq('CI'))
      expect(workflow.run_name).to(eq('Build ${{ github.sha }}'))
      expect(workflow.on).to(be_a(Hash))
      expect(workflow.on.keys).to(include(:push, :pull_request))
      expect(workflow.permissions).to(eq({ contents: 'read' }))
      expect(workflow.env).to(eq({ CI: 'true' }))
      expect(workflow.concurrency).to(eq({ group: 'ci-${{ github.ref }}', 'cancel-in-progress': true }))
    end

    it 'reads jobs from file' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow.read('build.yml')

      expect(workflow.jobs).to(have_key(:build))
      job = workflow.jobs[:build]
      expect(job.name).to(eq('Build'))
      expect(job.runs_on).to(eq('ubuntu-latest'))
      expect(job.timeout_minutes).to(eq(30))
    end

    it 'reads steps from file' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow.read('build.yml')

      steps = workflow.jobs[:build].steps
      expect(steps.length).to(eq(2))
      expect(steps.first.name).to(eq('Checkout'))
      expect(steps.first.uses).to(eq('actions/checkout@v4'))
      expect(steps[1].name).to(eq('Run tests'))
      expect(steps[1].run).to(eq('npm test'))
    end

    it 'reads reusable workflow job without steps' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      yaml_with_reusable = <<~YAML
        name: CI
        "on":
          push:
        jobs:
          deploy:
            name: Deploy
            uses: org/repo/.github/workflows/deploy.yml@main
            with:
              environment: production
            secrets:
              token: ${{ secrets.GITHUB_TOKEN }}
      YAML

      allow(File).to(receive(:read).and_return(yaml_with_reusable.dup))
      workflow.read('build.yml')

      expect(workflow.jobs).to(have_key(:deploy))
      job = workflow.jobs[:deploy]
      expect(job.name).to(eq('Deploy'))
      expect(job.uses).to(eq('org/repo/.github/workflows/deploy.yml@main'))
      expect(job.steps).to(be_empty)
    end

    it 'converts github_token to github-token' do # rubocop:disable RSpec/ExampleLength
      yaml_with_token = <<~YAML
        name: CI
        "on":
          push:
        jobs:
          build:
            runs-on: ubuntu-latest
            steps:
              - name: Test
                with:
                  github_token: ${{ secrets.GITHUB_TOKEN }}
      YAML

      allow(File).to(receive(:read).and_return(yaml_with_token.dup))
      workflow.read('build.yml')

      # The conversion happens on the raw content, this test verifies it doesn't break
      expect(workflow.jobs[:build].steps.first.name).to(eq('Test'))
    end

    it 'returns early without error when YAML content is empty' do # rubocop:disable RSpec/MultipleExpectations
      allow(File).to(receive(:read).and_return("---\n".dup))
      workflow.read('empty.yml')

      expect(workflow.name).to(eq('Test'))
      expect(workflow.jobs).to(eq({}))
    end

    it 'handles YAML with missing jobs key gracefully' do # rubocop:disable RSpec/MultipleExpectations
      yaml_without_jobs = "name: CI\n\"on\":\n  push:\n"
      allow(File).to(receive(:read).and_return(yaml_without_jobs.dup))
      workflow.read('no-jobs.yml')

      expect(workflow.name).to(eq('CI'))
      expect(workflow.jobs).to(eq({}))
    end

    it 'raises a clear ConfigError on malformed YAML instead of a raw Psych::SyntaxError' do
      allow(File).to(receive(:read).and_return("name: 'unterminated\n".dup))

      expect { workflow.read('broken.yml') }
        .to(raise_error(GHB::ConfigError, /Invalid YAML in broken\.yml/))
    end

    context 'when the workflow uses YAML anchors and aliases' do
      let(:anchored_yaml) do
        <<~YAML
          ---
          jobs:
            build:
              runs-on: &runner ubuntu-latest
              env: &shared_env
                RAILS_ENV: test
              steps:
              - name: Build
                run: make
            test:
              runs-on: *runner
              env: *shared_env
              steps:
              - name: Test
                run: make test
        YAML
      end

      let(:written) do
        content = nil
        allow(FileUtils).to(receive(:mkdir_p))
        allow(File).to(receive(:write)) { |_path, data| content = data }
        workflow.write('/tmp/anchors.yml')
        content
      end

      before do
        allow(File).to(receive(:read).and_return(anchored_yaml.dup))
        workflow.read('anchors.yml')
      end

      it 'resolves an aliased scalar to the anchored value' do
        expect(workflow.jobs[:test].runs_on).to(eq('ubuntu-latest'))
      end

      it 'resolves an aliased mapping to the anchored value' do
        expect(workflow.jobs[:test].env).to(eq({ RAILS_ENV: 'test' }))
      end

      it 'writes the workflow back out without YAML anchors' do
        expect(written).not_to(match(/[&*]\d+/))
      end

      it 'writes each aliased value back out in place' do
        expect(written.scan('RAILS_ENV: test').size).to(eq(2))
      end
    end

    it 'raises a ConfigError naming the file when the YAML holds a type safe_load disallows' do
      allow(File).to(receive(:read).and_return("---\nname: CI\nreleased: 2024-01-01\n".dup))

      expect { workflow.read('dated.yml') }
        .to(raise_error(GHB::ConfigError, /Invalid YAML in dated\.yml: .*Date/))
    end

    it 'raises a clear ConfigError when the document root is not a mapping' do
      allow(File).to(receive(:read).and_return("---\n- 1\n- 2\n".dup))

      expect { workflow.read('list.yml') }
        .to(raise_error(GHB::ConfigError, /expected a mapping at the document root, got Array/))
    end

    it 'raises a clear ConfigError naming the job when a job body is not a mapping' do
      allow(File).to(receive(:read).and_return("---\njobs:\n  orphan:\n".dup))

      expect { workflow.read('orphan.yml') }
        .to(raise_error(GHB::ConfigError, /orphan\.yml: job 'orphan' must be a mapping, got NilClass/))
    end

    it 'raises a clear ConfigError naming the job and index when a step is not a mapping' do
      allow(File).to(receive(:read).and_return("---\njobs:\n  build:\n    steps:\n    - name: ok\n    - echo hi\n".dup))

      expect { workflow.read('steps.yml') }
        .to(raise_error(GHB::ConfigError, /steps\.yml: job 'build' step 1 must be a mapping, got String/))
    end

    it 'keeps scalar permissions and concurrency as written' do
      allow(File).to(receive(:read).and_return("---\npermissions: read-all\nconcurrency: build-${{ github.ref }}\njobs:\n  build:\n    permissions: write-all\n    concurrency: job-group\n".dup))
      workflow.read('scalar.yml')
      job = workflow.jobs[:build]

      expect([workflow.permissions, workflow.concurrency, job.permissions, job.concurrency])
        .to(eq(['read-all', 'build-${{ github.ref }}', 'write-all', 'job-group']))
    end

    it 'raises a clear ConfigError naming the file when the workflow permissions scalar is unknown' do
      allow(File).to(receive(:read).and_return("---\npermissions: read\n".dup))

      expect { workflow.read('perms.yml') }
        .to(raise_error(GHB::ConfigError, /perms\.yml: permissions must be a mapping, 'read-all' or 'write-all', got "read"/))
    end

    it 'raises a clear ConfigError naming the job when its permissions scalar is unknown' do
      allow(File).to(receive(:read).and_return("---\njobs:\n  build:\n    permissions: none\n".dup))

      expect { workflow.read('perms.yml') }
        .to(raise_error(GHB::ConfigError, /perms\.yml: job 'build' permissions must be a mapping, 'read-all' or 'write-all', got "none"/))
    end
  end

  describe '#write' do
    let(:workflow)  { described_class.new('CI') }
    let(:temp_file) { '/tmp/test_workflow.yml'  }

    before do
      allow(FileUtils).to(receive(:mkdir_p))
      allow(File).to(receive(:write))
    end

    it 'creates parent directories' do
      workflow.write(temp_file)
      expect(FileUtils).to(have_received(:mkdir_p).with('/tmp'))
    end

    it 'writes YAML content to file' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow.do_on({ push: {} })
      workflow.do_job(:build) do
        do_runs_on('ubuntu-latest')
      end

      workflow.write(temp_file)

      expect(File).to(have_received(:write)) do |path, content|
        expect(path).to(eq(temp_file))
        expect(content).to(include('name: CI'))
        expect(content).to(include('push:'))
        expect(content).to(include('build:'))
      end
    end

    it 'includes header comment' do # rubocop:disable RSpec/MultipleExpectations
      workflow.write(temp_file, header: "# Generated by github-build\n")

      expect(File).to(have_received(:write)) do |_, content|
        expect(content).to(start_with('# Generated by github-build'))
      end
    end

    it 'converts ${GITHUB_*} to ${{github.*}}' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow.do_env({ SHA: '${GITHUB_SHA}' })
      workflow.write(temp_file)

      expect(File).to(have_received(:write)) do |_, content|
        expect(content).to(include('${{github.sha}}'))
        expect(content).not_to(include('${GITHUB_SHA}'))
      end
    end

    it 'preserves ${GITHUB_*} inside shell run: blocks' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow.do_job(:build) do
        do_runs_on('ubuntu-latest')
        do_step('echo sha') do
          do_run('echo "$GITHUB_SHA ${GITHUB_REF}"')
        end
      end
      workflow.write(temp_file)

      expect(File).to(have_received(:write)) do |_, content|
        expect(content).to(include('${GITHUB_REF}'))
        expect(content).not_to(include('${{github.ref}}'))
      end
    end

    it 'preserves secrets.GITHUB_TOKEN instead of rewriting it to secrets.GH_PAT' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow.do_env({ TOKEN: '${{secrets.GITHUB_TOKEN}}' })
      workflow.write(temp_file)

      expect(File).to(have_received(:write)) do |_, content|
        expect(content).to(include('${{secrets.GITHUB_TOKEN}}'))
        expect(content).not_to(include('${{secrets.GH_PAT}}'))
      end
    end

    it 'rewrites a retired secrets.GH_PAT to the run token' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow.do_env({ TOKEN: '${{secrets.GH_PAT}}' })
      workflow.write(temp_file)

      expect(File).to(have_received(:write)) do |_, content|
        expect(content).to(include('${{github.token}}'))
        expect(content).not_to(include('${{secrets.GH_PAT}}'))
      end
    end

    it 'rewrites a retired secret copied forward into a step with:' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow.do_job(:licenses) do
        do_runs_on('ubuntu-latest')
        do_step('Licenses') do
          do_uses('cloud-officer/ci-actions/soup@v3')
          do_with({ 'github-token': '${{secrets.GH_PAT}}' })
        end
      end
      workflow.write(temp_file)

      expect(File).to(have_received(:write)) do |_, content|
        expect(content).to(include('github-token: "${{github.token}}"'))
        expect(content).not_to(include('${{secrets.GH_PAT}}'))
      end
    end

    it 'rewrites a retired secret inside a run body' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow.do_job(:build) do
        do_runs_on('ubuntu-latest')
        do_step('Clone') { do_run('gh auth login --with-token <<< "${{secrets.GH_PAT}}"') }
      end
      workflow.write(temp_file)

      expect(File).to(have_received(:write)) do |_, content|
        expect(content).to(include('${{github.token}}'))
        expect(content).not_to(include('${{secrets.GH_PAT}}'))
      end
    end

    it 'leaves the live secrets.GH_BOT_PAT untouched' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow.do_env({ GH_TOKEN: '${{secrets.GH_BOT_PAT}}' })
      workflow.write(temp_file)

      expect(File).to(have_received(:write)) do |_, content|
        expect(content).to(include('${{secrets.GH_BOT_PAT}}'))
        expect(content).not_to(include('${{github.token}}'))
      end
    end

    it 'writes the same token regardless of the workflow filename' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow.do_env({ TOKEN: '${{secrets.GITHUB_TOKEN}}' })
      workflow.write('.github/workflows/auto-approve.yml')

      expect(File).to(have_received(:write)) do |_, content|
        expect(content).to(include('${{secrets.GITHUB_TOKEN}}'))
        expect(content).not_to(include('${{secrets.GH_PAT}}'))
      end
    end

    it 'includes run_name, permissions, env, defaults, and concurrency in YAML output when set' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow.do_run_name('Deploy to ${{ github.ref }}')
      workflow.do_on({ push: {}, pull_request: {} })
      workflow.do_permissions({ contents: 'read', packages: 'write' })
      workflow.do_env({ NODE_ENV: 'production', CI: 'true' })
      workflow.do_defaults({ run: { shell: 'bash' } })
      workflow.do_concurrency({ group: 'ci-${{ github.ref }}', 'cancel-in-progress': true })
      workflow.do_job(:build) do
        do_runs_on('ubuntu-latest')
      end

      workflow.write(temp_file)

      expect(File).to(have_received(:write)) do |_, content|
        expect(content).to(include('run-name:'))
        expect(content).to(include('Deploy to ${{ github.ref }}'))
        expect(content).to(include('permissions:'))
        expect(content).to(include('contents: read'))
        expect(content).to(include('env:'))
        expect(content).to(include('NODE_ENV: production'))
        expect(content).to(include('defaults:'))
        expect(content).to(include('shell: bash'))
        expect(content).to(include('concurrency:'))
        expect(content).to(include('cancel-in-progress: true'))
      end
    end
  end

  describe '#to_h' do
    it 'converts workflow to hash' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      workflow = described_class.new('CI')
      workflow.do_run_name('Build')
      workflow.do_on({ push: {}, pull_request: {} })
      workflow.do_permissions({ contents: 'read' })
      workflow.do_env({ CI: 'true' })
      workflow.do_defaults({ run: { shell: 'bash' } })
      workflow.do_concurrency({ group: 'ci' })
      workflow.do_job(:build) do
        do_runs_on('ubuntu-latest')
      end

      hash = workflow.to_h

      expect(hash[:name]).to(eq('CI'))
      expect(hash[:'run-name']).to(eq('Build'))
      expect(hash[:on]).to(be_a(Hash))
      expect(hash[:permissions]).to(eq({ contents: 'read' }))
      expect(hash[:env]).to(eq({ CI: 'true' }))
      expect(hash[:defaults]).to(eq({ run: { shell: 'bash' } }))
      expect(hash[:concurrency]).to(eq({ group: 'ci' }))
      expect(hash[:jobs]).to(have_key(:build))
    end

    it 'sorts on, permissions, env, and defaults' do
      workflow = described_class.new('CI')
      workflow.do_on({ push: {}, pull_request: {} })
      workflow.do_permissions({ packages: 'write', contents: 'read' })

      hash = workflow.to_h

      # Verify keys are sorted (contents before packages)
      expect(hash[:permissions].keys.first).to(eq(:contents))
    end

    it 'emits scalar permissions and concurrency verbatim' do
      workflow = described_class.new('CI')
      workflow.do_permissions('read-all')
      workflow.do_concurrency('build-${{ github.ref }}')

      expect(workflow.to_h).to(include(permissions: 'read-all', concurrency: 'build-${{ github.ref }}'))
    end

    it 'excludes empty values' do # rubocop:disable RSpec/MultipleExpectations
      workflow = described_class.new('Minimal')
      hash = workflow.to_h

      expect(hash).not_to(have_key(:'run-name'))
      expect(hash).not_to(have_key(:permissions))
      expect(hash).not_to(have_key(:env))
    end
  end

  describe '#adopt_aws_role' do
    let(:workflow) { described_class.new('Test') }
    let(:legacy_credentials) do
      {
        'aws-access-key-id': '${{secrets.AWS_ACCESS_KEY_ID}}',
        'aws-secret-access-key': '${{secrets.AWS_SECRET_ACCESS_KEY}}',
        'aws-region': 'eu-west-1',
        'application-name': 'api'
      }
    end

    def add_deploy_job(credentials)
      workflow.do_job(:beta_deploy) do
        do_step('Beta Deploy') { do_with(credentials.dup) }
      end
      workflow.jobs[:beta_deploy]
    end

    # configure-aws-credentials signs AssumeRole with the keys when both are set.
    it 'uses the role variable and blanks the access keys while it is set' do # rubocop:disable RSpec/ExampleLength
      expect(GHB.secrets(:aws)).to(
        include(
          'aws-role-to-assume': '${{vars.AWS_ROLE_TO_ASSUME}}',
          'aws-access-key-id': "${{vars.AWS_ROLE_TO_ASSUME == '' && secrets.AWS_ACCESS_KEY_ID || ''}}",
          'aws-secret-access-key': "${{vars.AWS_ROLE_TO_ASSUME == '' && secrets.AWS_SECRET_ACCESS_KEY || ''}}"
        )
      )
    end

    it 'moves a step carrying the generated access keys onto the role bundle, keeping its other inputs' do
      job = add_deploy_job(legacy_credentials)
      workflow.adopt_aws_role
      expect(job.steps.first.with).to(eq(GHB.secrets(:aws).merge('aws-region': 'eu-west-1', 'application-name': 'api')))
    end

    it 'grants id-token: write on top of the workflow permissions' do
      workflow.do_permissions({ contents: 'write' })
      job = add_deploy_job(GHB.secrets(:aws))
      workflow.adopt_aws_role
      expect(job.permissions).to(eq({ contents: 'write', 'id-token': 'write' }))
    end

    it 'falls back to contents: read when the workflow declares no permissions' do
      job = add_deploy_job(legacy_credentials)
      workflow.adopt_aws_role
      expect(job.permissions).to(eq({ contents: 'read', 'id-token': 'write' }))
    end

    it 'adds id-token: write to the permissions a job already declares' do
      job = add_deploy_job(GHB.secrets(:aws))
      job.do_permissions({ contents: 'read', 'pull-requests': 'write' })
      workflow.adopt_aws_role
      expect(job.permissions).to(eq({ contents: 'read', 'pull-requests': 'write', 'id-token': 'write' }))
    end

    it 'expands inherited read-all permissions before granting id-token: write' do
      workflow.do_permissions('read-all')
      job = add_deploy_job(GHB.secrets(:aws))
      workflow.adopt_aws_role
      expect(job.permissions).to(include(actions: 'read', contents: 'read', statuses: 'read', 'id-token': 'write'))
    end

    it 'expands a job read-all block before granting id-token: write' do
      job = add_deploy_job(GHB.secrets(:aws))
      job.do_permissions('read-all')
      workflow.adopt_aws_role
      expect(job.permissions).to(include(contents: 'read', 'pull-requests': 'read', 'id-token': 'write'))
    end

    it 'keeps write-all, which already grants id-token: write' do
      job = add_deploy_job(GHB.secrets(:aws))
      job.do_permissions('write-all')
      workflow.adopt_aws_role
      expect(job.permissions).to(eq('write-all'))
    end

    it 'leaves customised access keys and their job permissions alone', :aggregate_failures do
      custom = { 'aws-access-key-id': '${{secrets.CUSTOM_KEY}}', 'aws-secret-access-key': '${{secrets.AWS_SECRET_ACCESS_KEY}}' }
      job = add_deploy_job(custom)
      workflow.adopt_aws_role
      expect(job.steps.first.with).to(eq(custom))
      expect(job.permissions).to(be_empty)
    end

    it 'leaves jobs without AWS credentials alone' do
      workflow.do_job(:licenses) { do_step('Licenses') { do_with({ parameters: '--no_prompt' }) } }
      workflow.adopt_aws_role
      expect(workflow.jobs[:licenses].to_h).not_to(have_key(:permissions))
    end

    it 'produces the same workflow when run again' do
      add_deploy_job(legacy_credentials)
      workflow.adopt_aws_role
      expect { workflow.adopt_aws_role }
        .not_to(change(workflow, :to_h))
    end
  end

  describe '#prune_env' do
    let(:workflow) { described_class.new('Test') }

    before do
      workflow.env = { 'NODE-VERSION': '26', 'NODE-VERSION-FILE': '.nvmrc', 'PYTHON-VERSION': '3.15', 'CUSTOM-FLAG': '1' }
      workflow.do_job(:tests) do
        do_step('Setup') { do_with({ 'node-version': '${{env.NODE-VERSION}}' }) }
      end
    end

    it 'drops generated keys no job references' do
      workflow.prune_env(%i[NODE-VERSION NODE-VERSION-FILE PYTHON-VERSION])
      expect(workflow.env).to(eq({ 'NODE-VERSION': '26', 'CUSTOM-FLAG': '1' }))
    end

    it 'keeps keys referenced case-insensitively, by bracket syntax or outside jobs' do # rubocop:disable RSpec/ExampleLength
      workflow.do_job(:lint) do
        do_step('Lint') { do_with({ 'python-version': "${{ ENV['PYTHON-VERSION'] }}" }) }
      end
      workflow.run_name = '${{env.NODE-VERSION-FILE}}'
      workflow.prune_env(%i[NODE-VERSION NODE-VERSION-FILE PYTHON-VERSION])
      expect(workflow.env.keys).to(contain_exactly(:'NODE-VERSION', :'NODE-VERSION-FILE', :'PYTHON-VERSION', :'CUSTOM-FLAG'))
    end

    it 'prunes nothing when a dynamic env lookup is present' do
      workflow.do_job(:dyn) { do_step('Dyn') { do_with({ value: '${{ env[matrix.key] }}' }) } }
      workflow.prune_env(%i[PYTHON-VERSION])
      expect(workflow.env.keys).to(include(:'PYTHON-VERSION'))
    end

    it 'keeps keys outside the given list even when unreferenced' do
      workflow.prune_env([])
      expect(workflow.env.keys).to(include(:'CUSTOM-FLAG', :'PYTHON-VERSION'))
    end
  end
end
