# frozen_string_literal: true

RSpec.describe(GHB::LanguageJobBuilder) do # rubocop:disable RSpec/MultipleMemoizedHelpers
  let(:file_cache)            { {}                                                       }
  let(:submodules)            { []                                                       }
  let(:old_workflow)          { GHB::Workflow.new('CI')                                  }
  let(:new_workflow)          { GHB::Workflow.new('CI')                                  }
  let(:unit_tests_conditions) { "(needs.variables.outputs.UNIT_TESTS == '1')"            }

  let(:mock_options) do
    instance_double(
      GHB::Options,
      test_shards: {},
      excluded_folders: [],
      skip_license_check: true,
      force_codedeploy_setup: false,
      strict_version_check_for?: true,
      relaxed_version_keys: [],
      languages_config_file: 'config/languages.yaml',
      options_config_files: { apt: 'config/options/apt.yaml', mongodb: 'config/options/mongodb.yaml', mysql: 'config/options/mysql.yaml', redis: 'config/options/redis.yaml', opensearch: 'config/options/opensearch.yaml' }
    )
  end

  let(:builder) do
    described_class.new(
      context: GHB::BuildContext.new(
        options: mock_options,
        submodules: submodules,
        old_workflow: old_workflow,
        new_workflow: new_workflow,
        file_cache: file_cache
      ),
      unit_tests_conditions: unit_tests_conditions
    )
  end

  let(:go_language_config) do
    {
      go: {
        short_name: 'go',
        long_name: 'Go',
        file_extension: 'go',
        version_files: ['.go-version'],
        setup_options: [{ name: 'go-version', value: '1.26.0' }],
        dependencies: [
          {
            dependency_file: 'go.mod',
            mongodb_dependency: 'mongodb',
            mysql_dependency: 'sql',
            redis_dependency: 'redis',
            opensearch_dependency: 'opensearch',
            package_manager_name: 'Go Modules',
            package_manager_default: 'go mod vendor',
            package_manager_update: 'go mod tidy',
            dependabot_ecosystem: 'gomod'
          }
        ],
        unit_test_framework_name: 'Testing',
        unit_test_framework_default: 'go test'
      }
    }
  end

  let(:go_language_yaml) { Psych.dump(go_language_config.deep_stringify_keys) }

  # Mirrors the js entry in config/languages.yaml.
  let(:js_language_config) do
    {
      js: {
        short_name: 'js',
        long_name: 'JavaScript',
        file_extension: 'js',
        version_files: ['.node-version', '.nvmrc'],
        setup_options: [{ name: 'node-version', value: '26.5.1' }, { name: 'node-cache', value: nil }, { name: 'node-cache-dependency-path', value: nil }],
        cache_option: 'node-cache',
        cache_dependency_path_option: 'node-cache-dependency-path',
        dependencies: [
          { dependency_file: 'package-lock.json', cache_name: 'npm', package_manager_name: 'NPM', package_manager_default: 'npm install', dependabot_ecosystem: 'npm' },
          { dependency_file: 'yarn.lock', cache_name: 'yarn', package_manager_name: 'Yarn', package_manager_default: 'yarn install', dependabot_ecosystem: 'npm' }
        ],
        unit_test_framework_name: 'Jest',
        unit_test_framework_default: 'npx jest'
      }
    }
  end

  let(:js_language_yaml)          { Psych.dump(js_language_config.deep_stringify_keys)                                                      }
  let(:apt_config_yaml)           { Psych.dump({ options: [{ name: 'apt-packages', value: nil }] }.deep_stringify_keys)                     }
  let(:mongodb_config_yaml)       { Psych.dump({ options: [{ name: 'mongodb-version', value: '8.0.0' }] }.deep_stringify_keys)              }
  let(:mysql_config_yaml)         { Psych.dump({ options: [{ name: 'mysql-version', value: '8.0' }] }.deep_stringify_keys)                  }
  let(:redis_config_yaml)         { Psych.dump({ options: [{ name: 'redis-version', value: '8.2' }] }.deep_stringify_keys)                  }
  let(:opensearch_config_yaml)    { Psych.dump({ options: [{ name: 'opensearch-version', value: '3.5' }] }.deep_stringify_keys)             }

  let(:swift_only_config) do
    {
      swift: {
        short_name: 'swift',
        long_name: 'Swift',
        dependencies: [{ dependency_file: 'Gemfile', dependabot_ecosystem: 'bundler' }]
      }
    }
  end

  let(:swift_language_yaml) { Psych.dump(swift_only_config.deep_stringify_keys) }

  describe '#build' do # rubocop:disable RSpec/MultipleMemoizedHelpers
    it 'rejects an unknown --no_strict_version_check key' do
      allow(mock_options).to(receive(:relaxed_version_keys).and_return(%w[go mysql phpp]))
      stub_config_file_reads(go_language_yaml)

      expect { builder.build }
        .to(raise_error(GHB::ConfigError, /--no_strict_version_check phpp: unknown key/))
    end

    it 'skips languages with nil file_extension' do
      stub_config_file_reads(swift_language_yaml)

      builder.build

      expect(new_workflow.jobs).to(be_empty)
    end

    it 'skips language when no dependency file exists' do
      stub_config_file_reads(go_language_yaml)

      allow(builder).to(receive(:find_files_matching).and_return(['./main.go']))
      allow(File).to(receive(:file?).with('go.mod').and_return(false))

      builder.build

      expect(new_workflow.jobs).to(be_empty)
    end

    it 'detects language and adds unit test job when files and dependencies exist' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      stub_config_file_reads(go_language_yaml)
      stub_go_language_detection

      builder.build

      expect(new_workflow.jobs).to(have_key(:go_unit_tests))

      job = new_workflow.jobs[:go_unit_tests]
      expect(job.name).to(eq('Go Unit Tests'))
      expect(job.needs).to(eq(%w[variables]))

      step_names = job.steps.map(&:name)
      expect(step_names).to(include('Setup'))
      expect(step_names).to(include('Go Modules'))
      expect(step_names).to(include('Testing'))
    end

    it 'does not grant long-lived AWS keys to the unit-test Setup step by default', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      stub_config_file_reads(go_language_yaml)
      stub_go_language_detection

      builder.build

      setup = new_workflow.jobs[:go_unit_tests].steps.find { |step| step.name == 'Setup' }
      expect(setup.with).not_to(have_key(:'aws-access-key-id'))
      expect(setup.with).not_to(have_key(:'aws-secret-access-key'))
      expect(setup.with).not_to(have_key(:'aws-region'))
      expect(setup.with).to(include(:'ssh-key', :'github-token'))
    end

    it 'preserves AWS keys inherited from a previously generated unit-test Setup step', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      stub_config_file_reads(go_language_yaml)
      stub_go_language_detection

      old_workflow.do_job(:go_unit_tests) do
        do_name('Go Unit Tests')
        do_step('Setup') do
          do_uses('cloud-officer/ci-actions/setup@v3')
          do_with(
            {
              'ssh-key': '${{secrets.SSH_KEY}}',
              'github-token': '${{github.token}}',
              'aws-access-key-id': '${{secrets.AWS_ACCESS_KEY_ID}}',
              'aws-secret-access-key': '${{secrets.AWS_SECRET_ACCESS_KEY}}',
              'aws-region': '${{secrets.AWS_DEFAULT_REGION}}',
              'ruby-bundler-cache': '${{env.RUBY-BUNDLER-CACHE}}'
            }
          )
        end
      end

      builder.build

      setup = new_workflow.jobs[:go_unit_tests].steps.find { |step| step.name == 'Setup' }
      expect(setup.with).to(include(:'aws-access-key-id', :'aws-secret-access-key', :'aws-region'))
      expect(setup.with).to(include(:'ruby-bundler-cache'))
    end

    it 'sets up mongodb options when dependency file contains mongodb string' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      stub_config_file_reads(go_language_yaml)
      stub_go_language_detection
      allow(builder).to(receive(:file_contains?).with('go.mod', 'mongodb').and_return(true))

      builder.build

      expect(new_workflow.jobs).to(have_key(:go_unit_tests))
      expect(new_workflow.env).to(have_key(:'MONGODB-VERSION'))
    end

    it 'sets up mysql options when dependency file contains mysql string' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      stub_config_file_reads(go_language_yaml)
      stub_go_language_detection
      allow(builder).to(receive(:file_contains?).with('go.mod', 'sql').and_return(true))

      builder.build

      expect(new_workflow.jobs).to(have_key(:go_unit_tests))
      expect(new_workflow.env).to(have_key(:'MYSQL-VERSION'))
    end

    it 'sets up redis options when dependency file contains redis string' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      stub_config_file_reads(go_language_yaml)
      stub_go_language_detection
      allow(builder).to(receive(:file_contains?).with('go.mod', 'redis').and_return(true))

      builder.build

      expect(new_workflow.jobs).to(have_key(:go_unit_tests))
      expect(new_workflow.env).to(have_key(:'REDIS-VERSION'))
    end

    it 'sets up opensearch options when dependency file contains opensearch string' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      stub_config_file_reads(go_language_yaml)
      stub_go_language_detection
      allow(builder).to(receive(:file_contains?).with('go.mod', 'opensearch').and_return(true))

      builder.build

      expect(new_workflow.jobs).to(have_key(:go_unit_tests))
      expect(new_workflow.env).to(have_key(:'OPENSEARCH-VERSION'))
    end

    it 'uses version file when it exists instead of setup option value' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      stub_config_file_reads(go_language_yaml)

      allow(builder).to(receive_messages(find_files_matching: ['./main.go'], file_contains?: false))
      allow(File).to(receive(:file?).with('go.mod').and_return(true))
      allow(File).to(receive(:exist?).with('.go-version').and_return(true))
      allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))
      allow(File).to(receive(:read).with('.go-version').and_return("1.26.0\n"))

      builder.build

      expect(new_workflow.jobs).to(have_key(:go_unit_tests))
      expect(new_workflow.env).not_to(have_key(:'GO-VERSION'))
      expect(new_workflow.jobs[:go_unit_tests].steps.first.with).to(include('go-version-file': '.go-version', 'ssh-key': '${{secrets.SSH_KEY}}'))
    end

    it 'replaces a carried version input with the version-file input and keeps the other inputs' do # rubocop:disable RSpec/ExampleLength
      stub_config_file_reads(go_language_yaml)
      old_workflow.do_job(:go_unit_tests) do |job|
        job.do_step('Setup') { |step| step.do_with({ 'ssh-key': '${{secrets.SSH_KEY}}', 'go-version': '${{env.GO-VERSION}}', 'apt-packages': 'curl' }) }
      end

      allow(builder).to(receive_messages(find_files_matching: ['./main.go'], file_contains?: false))
      allow(File).to(receive(:file?).with('go.mod').and_return(true))
      allow(File).to(receive(:exist?).with('.go-version').and_return(true))
      allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))
      allow(File).to(receive(:read).with('.go-version').and_return("1.26.0\n"))

      builder.build

      expect(new_workflow.jobs[:go_unit_tests].steps.first.with).to(eq('ssh-key': '${{secrets.SSH_KEY}}', 'apt-packages': 'curl', 'github-token': '${{github.token}}', 'go-version-file': '.go-version'))
    end

    [
      ['.ruby-version', { 'ruby-version': 'default' }],
      ['.nvmrc', { 'node-version-file': '.nvmrc' }],
      ['.node-version', { 'node-version-file': '.node-version' }],
      ['.python-version', { 'python-version-file': '.python-version' }],
      ['.php-version', { 'php-version-file': '.php-version' }],
      ['.java-version', { 'java-version-file': '.java-version' }],
      ['.go-version', { 'go-version-file': '.go-version' }]
    ].each do |version_file, input|
      it "asks the setup action to install the language from #{version_file}" do
        expect(builder.__send__(:version_file_input, version_file)).to(eq(input))
      end
    end

    it 'does not create any jobs when no language files are found' do
      stub_config_file_reads(go_language_yaml)

      allow(builder).to(receive(:find_files_matching).and_return([]))

      builder.build

      expect(new_workflow.jobs).to(be_empty)
    end

    it 'handles nil config YAML gracefully' do
      nil_yaml = "---\n"

      allow(builder).to(receive(:cached_file_read).and_return(nil_yaml))

      builder.build

      expect(new_workflow.jobs).to(be_empty)
    end

    it 'includes additional_checks in the if condition for swift language' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      swift_full_config = {
        swift: {
          short_name: 'swift',
          long_name: 'Swift',
          file_extension: 'swift',
          version_files: nil,
          setup_options: nil,
          dependencies: [
            {
              dependency_file: 'Package.swift',
              package_manager_name: 'Swift Package Manager',
              package_manager_default: 'swift build',
              package_manager_update: nil,
              dependabot_ecosystem: 'swift'
            }
          ],
          unit_test_framework_name: 'XCTest',
          unit_test_framework_default: 'swift test'
        }
      }

      swift_full_yaml = Psych.dump(swift_full_config.deep_stringify_keys)
      stub_config_file_reads(swift_full_yaml)

      allow(builder).to(receive_messages(find_files_matching: ['./Sources/main.swift'], file_contains?: false))
      allow(File).to(receive(:file?).with('Package.swift').and_return(true))
      allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))
      allow(Dir).to(receive(:exist?).with('ci_scripts').and_return(false))
      allow($stdout).to(receive(:puts))

      builder.build

      expect(new_workflow.jobs).to(have_key(:swift_unit_tests))

      job = new_workflow.jobs[:swift_unit_tests]
      expect(job.if).to(include('DEPLOY_ON_BETA'))
      expect(job.if).to(include('DEPLOY_ON_RC'))
      expect(job.if).to(include('DEPLOY_ON_PROD'))
      expect(job.if).to(include('DEPLOY_MACOS'))
      expect(job.if).to(include('DEPLOY_TVOS'))
    end

    it 'skips the swift unit test job when ci_scripts exists' do # rubocop:disable RSpec/ExampleLength
      swift_full_config = {
        swift: {
          short_name: 'swift',
          long_name: 'Swift',
          file_extension: 'swift',
          'runs-on': 'macos-latest',
          version_files: nil,
          setup_options: nil,
          dependencies: [
            {
              dependency_file: 'Gemfile',
              package_manager_name: 'Bundler',
              package_manager_default: 'bundle install',
              package_manager_update: 'bundle config set frozen false ; bundle update',
              dependabot_ecosystem: 'bundler'
            }
          ],
          unit_test_framework_name: 'XCTest',
          unit_test_framework_default: 'swift test'
        }
      }

      swift_full_yaml = Psych.dump(swift_full_config.deep_stringify_keys)
      stub_config_file_reads(swift_full_yaml)

      allow(builder).to(receive_messages(find_files_matching: ['./Sources/main.swift'], file_contains?: false))
      allow(File).to(receive(:file?).with('Gemfile').and_return(true))
      allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))
      allow(Dir).to(receive(:exist?).with('ci_scripts').and_return(true))
      allow($stdout).to(receive(:puts))

      builder.build

      expect(new_workflow.jobs).not_to(have_key(:swift_unit_tests))
    end

    it 'updates a stale version file when the language has no dependency file' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      stub_config_file_reads(go_language_yaml)

      allow(builder).to(receive_messages(find_files_matching: ['./main.go'], file_contains?: false))
      allow(File).to(receive(:file?).with('go.mod').and_return(false))
      allow(File).to(receive(:exist?).with('.go-version').and_return(true))
      allow(File).to(receive(:read).with('.go-version').and_return("1.25.0\n"))
      allow(File).to(receive(:write))
      allow($stdout).to(receive(:puts))

      builder.build

      expect(File).to(have_received(:write).with('.go-version', "1.26.0\n"))
      expect(new_workflow.jobs).not_to(have_key(:go_unit_tests))
    end

    it 'leaves the version file alone when the language has no dependency file and no source files' do # rubocop:disable RSpec/ExampleLength
      stub_config_file_reads(go_language_yaml)

      allow(builder).to(receive_messages(find_files_matching: [], file_contains?: false))
      allow(File).to(receive(:exist?).with('.go-version').and_return(true))
      allow(File).to(receive(:write))
      allow($stdout).to(receive(:puts))

      builder.build

      expect(File).not_to(have_received(:write))
    end

    it 'prints warning but does not exit when version file mismatches and strict_version_check is false' do # rubocop:disable RSpec/ExampleLength
      non_strict_options = instance_double(
        GHB::Options,
        test_shards: {},
        excluded_folders: [],
        skip_license_check: true,
        force_codedeploy_setup: false,
        strict_version_check_for?: false,
        relaxed_version_keys: [],
        languages_config_file: 'config/languages.yaml',
        options_config_files: { apt: 'config/options/apt.yaml', mongodb: 'config/options/mongodb.yaml', mysql: 'config/options/mysql.yaml', redis: 'config/options/redis.yaml', opensearch: 'config/options/opensearch.yaml' }
      )

      non_strict_builder = described_class.new(
        context: GHB::BuildContext.new(
          options: non_strict_options,
          submodules: submodules,
          old_workflow: old_workflow,
          new_workflow: new_workflow,
          file_cache: {}
        ),
        unit_tests_conditions: unit_tests_conditions
      )

      stub_non_strict_config_file_reads(non_strict_builder, go_language_yaml)

      allow(non_strict_builder).to(receive_messages(find_files_matching: ['./main.go'], file_contains?: false))
      allow(File).to(receive(:file?).with('go.mod').and_return(true))
      allow(File).to(receive(:exist?).with('.go-version').and_return(true))
      allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))
      allow(File).to(receive(:read).with('.go-version').and_return("1.25.0\n"))
      allow($stdout).to(receive(:puts))

      non_strict_builder.build

      expect(new_workflow.jobs).to(have_key(:go_unit_tests))
    end

    it 'populates code_deploy_pre_steps when force_codedeploy_setup is true' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      codedeploy_options = instance_double(
        GHB::Options,
        test_shards: {},
        excluded_folders: [],
        skip_license_check: true,
        force_codedeploy_setup: true,
        strict_version_check_for?: true,
        relaxed_version_keys: [],
        languages_config_file: 'config/languages.yaml',
        options_config_files: { apt: 'config/options/apt.yaml', mongodb: 'config/options/mongodb.yaml', mysql: 'config/options/mysql.yaml', redis: 'config/options/redis.yaml', opensearch: 'config/options/opensearch.yaml' }
      )

      codedeploy_builder = described_class.new(
        context: GHB::BuildContext.new(
          options: codedeploy_options,
          submodules: submodules,
          old_workflow: old_workflow,
          new_workflow: new_workflow,
          file_cache: {}
        ),
        unit_tests_conditions: unit_tests_conditions
      )

      stub_non_strict_config_file_reads(codedeploy_builder, go_language_yaml)

      allow(codedeploy_builder).to(receive_messages(find_files_matching: ['./main.go'], file_contains?: false))
      allow(File).to(receive(:file?).with('go.mod').and_return(true))
      allow(File).to(receive(:exist?).with('.go-version').and_return(false))
      allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))
      allow($stdout).to(receive(:puts))

      codedeploy_builder.build

      expect(new_workflow.jobs).to(have_key(:go_unit_tests))
      expect(codedeploy_builder.code_deploy_pre_steps).not_to(be_empty)

      setup_step = new_workflow.jobs[:go_unit_tests].steps.find { |step| step.name == 'Setup' }
      pre_setup_step = codedeploy_builder.code_deploy_pre_steps.find { |step| step.name == 'Setup' }

      expect(pre_setup_step.to_h).to(eq(setup_step.to_h))
      expect(pre_setup_step).not_to(be(setup_step))
      expect(pre_setup_step.with).not_to(be(setup_step.with))
      expect(pre_setup_step.env).not_to(be(setup_step.env))
    end

    it 'prints warning when existing env value differs from option value' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      non_strict_options = instance_double(
        GHB::Options,
        test_shards: {},
        excluded_folders: [],
        skip_license_check: true,
        force_codedeploy_setup: false,
        strict_version_check_for?: false,
        relaxed_version_keys: [],
        languages_config_file: 'config/languages.yaml',
        options_config_files: { apt: 'config/options/apt.yaml', mongodb: 'config/options/mongodb.yaml', mysql: 'config/options/mysql.yaml', redis: 'config/options/redis.yaml', opensearch: 'config/options/opensearch.yaml' }
      )

      env_mismatch_workflow = GHB::Workflow.new('CI')
      env_mismatch_workflow.env[:'MONGODB-VERSION'] = '7.0'

      env_mismatch_builder = described_class.new(
        context: GHB::BuildContext.new(
          options: non_strict_options,
          submodules: submodules,
          old_workflow: old_workflow,
          new_workflow: env_mismatch_workflow,
          file_cache: {}
        ),
        unit_tests_conditions: unit_tests_conditions
      )

      stub_non_strict_config_file_reads(env_mismatch_builder, go_language_yaml)

      allow(env_mismatch_builder).to(receive_messages(find_files_matching: ['./main.go'], file_contains?: false))
      allow(env_mismatch_builder).to(receive(:file_contains?).with('go.mod', 'mongodb').and_return(true))
      allow(File).to(receive(:file?).with('go.mod').and_return(true))
      allow(File).to(receive(:exist?).with('.go-version').and_return(false))
      allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))
      allow($stdout).to(receive(:puts))

      env_mismatch_builder.build

      expect(env_mismatch_workflow.jobs).to(have_key(:go_unit_tests))
      expect(env_mismatch_workflow.env[:'MONGODB-VERSION']).to(eq('7.0'))
    end

    it 'auto-updates version file when strict_version_check is true and version file mismatches' do # rubocop:disable RSpec/ExampleLength
      stub_config_file_reads(go_language_yaml)

      allow(builder).to(receive_messages(find_files_matching: ['./main.go'], file_contains?: false))
      allow(File).to(receive(:file?).with('go.mod').and_return(true))
      allow(File).to(receive(:exist?).with('.go-version').and_return(true))
      allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))
      allow(File).to(receive(:read).with('.go-version').and_return("1.25.0\n"))
      allow(File).to(receive(:write))
      allow($stdout).to(receive(:puts))

      builder.build

      expect(File).to(have_received(:write).with('.go-version', "1.26.0\n"))
    end

    it 'auto-updates env VERSION value when strict_version_check is true and env VERSION value mismatches' do # rubocop:disable RSpec/ExampleLength
      version_mismatch_workflow = GHB::Workflow.new('CI')
      version_mismatch_workflow.env[:'MONGODB-VERSION'] = '7.0'

      version_mismatch_builder = described_class.new(
        context: GHB::BuildContext.new(
          options: mock_options,
          submodules: submodules,
          old_workflow: old_workflow,
          new_workflow: version_mismatch_workflow,
          file_cache: {}
        ),
        unit_tests_conditions: unit_tests_conditions
      )

      stub_non_strict_config_file_reads(version_mismatch_builder, go_language_yaml)

      allow(version_mismatch_builder).to(receive_messages(find_files_matching: ['./main.go'], file_contains?: false))
      allow(version_mismatch_builder).to(receive(:file_contains?).with('go.mod', 'mongodb').and_return(true))
      allow(File).to(receive(:file?).with('go.mod').and_return(true))
      allow(File).to(receive(:exist?).with('.go-version').and_return(false))
      allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))
      allow($stdout).to(receive(:puts))

      version_mismatch_builder.build

      expect(version_mismatch_workflow.env[:'MONGODB-VERSION']).to(eq('8.0.0'))
    end

    it 'adds Licenses step when Podfile.lock exists and skip_license_check is false' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      license_options = instance_double(
        GHB::Options,
        test_shards: {},
        excluded_folders: [],
        skip_license_check: false,
        force_codedeploy_setup: false,
        strict_version_check_for?: true,
        relaxed_version_keys: [],
        languages_config_file: 'config/languages.yaml',
        options_config_files: { apt: 'config/options/apt.yaml', mongodb: 'config/options/mongodb.yaml', mysql: 'config/options/mysql.yaml', redis: 'config/options/redis.yaml', opensearch: 'config/options/opensearch.yaml' }
      )

      license_builder = described_class.new(
        context: GHB::BuildContext.new(
          options: license_options,
          submodules: submodules,
          old_workflow: old_workflow,
          new_workflow: new_workflow,
          file_cache: {}
        ),
        unit_tests_conditions: unit_tests_conditions
      )

      stub_non_strict_config_file_reads(license_builder, go_language_yaml)

      allow(license_builder).to(receive_messages(find_files_matching: ['./main.go'], file_contains?: false))
      allow(File).to(receive(:file?).with('go.mod').and_return(true))
      allow(File).to(receive(:exist?).with('.go-version').and_return(false))
      allow(File).to(receive(:exist?).with('Podfile.lock').and_return(true))

      license_builder.build

      job = new_workflow.jobs[:go_unit_tests]
      step_names = job.steps.map(&:name)
      expect(step_names).to(include('Licenses'))

      licenses_step = job.steps.find { |s| s.name == 'Licenses' }
      expect(licenses_step.uses).to(include('soup'))
      expect(licenses_step.with).to(have_key(:'ssh-key'))
    end

    it 'detects sub-project dependency files by default and adds per-subdir steps' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      stub_non_strict_config_file_reads(builder, go_language_yaml)

      allow(builder).to(receive_messages(file_contains?: false, find_files_matching: ['./main.go']))
      allow(builder).to(receive(:find_files_matching).with(anything, anything, anything, max_depth: anything).and_return(['./svc-a/go.mod']))
      allow(File).to(receive(:file?).with('go.mod').and_return(false))
      allow(File).to(receive(:exist?).with('.go-version').and_return(false))
      allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))

      builder.build

      job = new_workflow.jobs[:go_unit_tests]
      step_names = job.steps.map(&:name)
      expect(step_names).to(include('Go Modules (svc-a)'))
      expect(step_names).to(include('Testing (svc-a)'))
    end

    it 'scans sub-project dependency files up to two directory levels deep' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      stub_non_strict_config_file_reads(builder, go_language_yaml)

      allow(builder).to(receive_messages(file_contains?: false, find_files_matching: ['./main.go']))
      allow(builder).to(receive(:find_files_matching).with(anything, anything, anything, max_depth: anything).and_return(['./apps/web/go.mod']))
      allow(File).to(receive(:file?).with('go.mod').and_return(false))
      allow(File).to(receive(:exist?).with('.go-version').and_return(false))
      allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))

      builder.build

      # max_depth 3 == repo root + two subdirectory levels (a 2-level path is depth 3).
      expect(builder).to(have_received(:find_files_matching).with('.', anything, anything, max_depth: 3))
      step_names = new_workflow.jobs[:go_unit_tests].steps.map(&:name)
      expect(step_names).to(include('Go Modules (apps/web)'))
      expect(step_names).to(include('Testing (apps/web)'))
    end

    GHB::DETECTABLE_SERVICES.each do |service|
      it "detects #{service} in sub-project dependency files", :aggregate_failures do # rubocop:disable RSpec/ExampleLength
        marker = go_language_config[:go][:dependencies].first[GHB.service_dependency_key(service)]
        stub_non_strict_config_file_reads(builder, go_language_yaml)

        allow(builder).to(receive_messages(file_contains?: false, find_files_matching: ['./main.go']))
        allow(builder).to(receive(:find_files_matching).with(anything, anything, anything, max_depth: anything).and_return(['./svc-a/go.mod']))
        allow(builder).to(receive(:file_contains?).with('svc-a/go.mod', marker).and_return(true))
        allow(File).to(receive(:file?).with('go.mod').and_return(false))
        allow(File).to(receive(:exist?).with('.go-version').and_return(false))
        allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))

        builder.build

        expect(new_workflow.jobs).to(have_key(:go_unit_tests))
        expect(new_workflow.env).to(have_key(:"#{service.to_s.upcase}-VERSION"))
      end
    end

    it 'always applies apt options even when no service dependency matches', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      stub_config_file_reads(go_language_yaml)
      allow(builder).to(receive(:cached_file_read).with(%r{options/apt\.yaml}).and_return(Psych.dump({ options: [{ name: 'apt-packages', value: 'libpq-dev' }] }.deep_stringify_keys)))
      stub_go_language_detection

      builder.build

      expect(new_workflow.env).to(have_key(:'APT-PACKAGES'))
      expect(new_workflow.env).not_to(have_key(:'MONGODB-VERSION'))
      expect(new_workflow.env).not_to(have_key(:'MYSQL-VERSION'))
    end

    describe 'token exposure in generated steps' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      def go_steps
        stub_config_file_reads(go_language_yaml)
        stub_go_language_detection
        builder.build
        new_workflow.jobs[:go_unit_tests].steps
      end

      it 'gives the dependency-install step the ephemeral token, never the PAT', :aggregate_failures do
        install_step = go_steps.find { |step| step.name == 'Go Modules' }

        expect(install_step.env[:GITHUB_TOKEN]).to(eq('${{github.token}}'))
        expect(install_step.env.values).not_to(include('${{secrets.GH_PAT}}'))
      end

      it 'gives the unit-test step no token at all', :aggregate_failures do
        test_step = go_steps.find { |step| step.name == 'Testing' }

        expect(test_step.env).not_to(have_key(:GITHUB_TOKEN))
        expect(test_step.env.values).not_to(include('${{secrets.GH_PAT}}'))
      end

      it 'keeps the PAT out of every run step in the generated job' do
        run_steps = go_steps.reject { |step| step.run.nil? }

        expect(run_steps.flat_map { |step| step.env.values }).not_to(include('${{secrets.GH_PAT}}'))
      end

      it 'passes the run token to the setup action that needs cross-repo rights' do
        setup_step = go_steps.find { |step| step.name == 'Setup' }

        expect(setup_step.with[:'github-token']).to(eq('${{github.token}}'))
      end

      context 'when regenerating a workflow that already carries the injected PAT' do # rubocop:disable RSpec/NestedGroups,RSpec/MultipleMemoizedHelpers
        before do
          old_workflow.do_job(:go_unit_tests) do
            do_name('Go Unit Tests')
            do_step('Testing') { do_env({ GITHUB_TOKEN: '${{secrets.GH_PAT}}' }) }
            do_step('Go Modules') { do_env({ GITHUB_TOKEN: '${{secrets.GH_PAT}}' }) }
          end
        end

        it 'strips the inherited PAT from the unit-test step', :aggregate_failures do
          test_step = go_steps.find { |step| step.name == 'Testing' }

          expect(test_step.env).not_to(have_key(:GITHUB_TOKEN))
          expect(test_step.env.values).not_to(include('${{secrets.GH_PAT}}'))
        end

        it 'downgrades the inherited PAT on the dependency-install step' do
          install_step = go_steps.find { |step| step.name == 'Go Modules' }

          expect(install_step.env[:GITHUB_TOKEN]).to(eq('${{github.token}}'))
        end

        it 'keeps a single Symbol GITHUB_TOKEN key on the dependency-install step' do
          install_step = go_steps.find { |step| step.name == 'Go Modules' }

          expect(install_step.env).to(eq({ GITHUB_TOKEN: '${{github.token}}' }))
        end
      end

      # Only the value this tool injected is stripped; a token the user set on purpose stays.
      context 'when the user set their own token on the unit-test step' do # rubocop:disable RSpec/NestedGroups,RSpec/MultipleMemoizedHelpers
        before do
          old_workflow.do_job(:go_unit_tests) do
            do_name('Go Unit Tests')
            do_step('Testing') { do_env({ GITHUB_TOKEN: '${{secrets.MY_OWN_TOKEN}}' }) }
          end
        end

        it 'leaves a user-chosen token untouched' do
          test_step = go_steps.find { |step| step.name == 'Testing' }

          expect(test_step.env[:GITHUB_TOKEN]).to(eq('${{secrets.MY_OWN_TOKEN}}'))
        end
      end
    end

    it 'does not enable a service the language declares no marker for', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      markerless_config = go_language_config.deep_stringify_keys
      markerless_config['go']['dependencies'].first.delete('mysql_dependency')
      stub_config_file_reads(Psych.dump(markerless_config))

      allow(builder).to(receive_messages(find_files_matching: ['./main.go'], file_contains?: true))
      allow(File).to(receive(:file?).with('go.mod').and_return(true))
      allow(File).to(receive(:exist?).with('.go-version').and_return(false))
      allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))

      builder.build

      expect(new_workflow.env).to(have_key(:'MONGODB-VERSION'))
      expect(new_workflow.env).to(have_key(:'REDIS-VERSION'))
      expect(new_workflow.env).not_to(have_key(:'MYSQL-VERSION'))
    end

    it 'detects shell_script language via .bats files when no .sh files exist' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      shell_script_config = {
        shell_script: {
          short_name: 'shell_script',
          long_name: 'Shell Script',
          file_extension: 'sh|bats',
          dependencies: [
            {
              dependency_file: '.bats',
              package_manager_name: 'Bats Install',
              package_manager_default: 'sudo apt-get update && sudo apt-get install -y bats'
            }
          ],
          unit_test_framework_name: 'Bats',
          unit_test_framework_default: 'bats tests/'
        }
      }

      shell_script_yaml = Psych.dump(shell_script_config.deep_stringify_keys)
      stub_config_file_reads(shell_script_yaml)

      allow(builder).to(receive_messages(find_files_matching: ['./tests/my_test.bats'], file_contains?: false))
      allow(File).to(receive(:file?).with('.bats').and_return(true))
      allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))

      builder.build

      expect(new_workflow.jobs).to(have_key(:shell_script_unit_tests))

      job = new_workflow.jobs[:shell_script_unit_tests]
      expect(job.name).to(eq('Shell Script Unit Tests'))

      step_names = job.steps.map(&:name)
      expect(step_names).to(include('Setup'))
      expect(step_names).to(include('Bats Install'))
      expect(step_names).to(include('Bats'))
    end
  end

  describe 'dependency cache wiring' do # rubocop:disable RSpec/MultipleMemoizedHelpers
    it 'passes the cache and the root lockfile path to the setup step', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      stub_config_file_reads(js_language_yaml)
      stub_js_language_detection

      builder.build

      setup = new_workflow.jobs[:js_unit_tests].steps.find { |step| step.name == 'Setup' }
      expect(setup.with[:'node-cache']).to(eq('${{env.NODE-CACHE}}'))
      expect(setup.with[:'node-cache-dependency-path']).to(eq('package-lock.json'))
      expect(new_workflow.env[:'NODE-CACHE']).to(eq('npm'))
    end

    it 'points the cache at a sub-project lockfile when there is none at the root' do
      stub_config_file_reads(js_language_yaml)
      stub_js_language_detection(root_lockfiles: [], subdir_lockfiles: ['slack/package-lock.json'])

      builder.build

      setup = new_workflow.jobs[:js_unit_tests].steps.find { |step| step.name == 'Setup' }
      expect(setup.with[:'node-cache-dependency-path']).to(eq('slack/package-lock.json'))
    end

    it 'lists every detected lockfile path' do
      stub_config_file_reads(js_language_yaml)
      stub_js_language_detection(subdir_lockfiles: ['slack/package-lock.json'])

      builder.build

      setup = new_workflow.jobs[:js_unit_tests].steps.find { |step| step.name == 'Setup' }
      expect(setup.with[:'node-cache-dependency-path']).to(eq("package-lock.json\nslack/package-lock.json"))
    end

    it 'adds the cache to a Setup step inherited from a previously generated workflow', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      stub_config_file_reads(js_language_yaml)
      stub_js_language_detection

      old_workflow.do_job(:js_unit_tests) do
        do_name('JavaScript Unit Tests')
        do_step('Setup') do
          do_uses('cloud-officer/ci-actions/setup@v3')
          do_with({ 'ssh-key': '${{secrets.SSH_KEY}}', 'github-token': '${{github.token}}', 'node-version': '${{env.NODE-VERSION}}' })
        end
      end

      builder.build

      setup = new_workflow.jobs[:js_unit_tests].steps.find { |step| step.name == 'Setup' }
      expect(setup.with[:'node-cache']).to(eq('${{env.NODE-CACHE}}'))
      expect(setup.with[:'node-cache-dependency-path']).to(eq('package-lock.json'))
      expect(setup.with[:'node-version']).to(eq('${{env.NODE-VERSION}}'))
    end

    it 'leaves an operator-supplied cache value alone' do # rubocop:disable RSpec/ExampleLength
      stub_config_file_reads(js_language_yaml)
      stub_js_language_detection

      old_workflow.do_job(:js_unit_tests) do
        do_name('JavaScript Unit Tests')
        do_step('Setup') do
          do_uses('cloud-officer/ci-actions/setup@v3')
          do_with({ 'ssh-key': '${{secrets.SSH_KEY}}', 'node-cache-dependency-path': 'custom/package-lock.json' })
        end
      end

      builder.build

      setup = new_workflow.jobs[:js_unit_tests].steps.find { |step| step.name == 'Setup' }
      expect(setup.with[:'node-cache-dependency-path']).to(eq('custom/package-lock.json'))
    end

    it 'keeps an existing workflow env value rather than overwriting it with the detected manager' do
      stub_config_file_reads(js_language_yaml)
      stub_js_language_detection
      new_workflow.env[:'NODE-CACHE'] = 'yarn'

      builder.build

      expect(new_workflow.env[:'NODE-CACHE']).to(eq('yarn'))
    end

    it 'selects the detected package manager, not a hardcoded default', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      stub_config_file_reads(js_language_yaml)
      stub_js_language_detection(root_lockfiles: ['yarn.lock'])

      builder.build

      setup = new_workflow.jobs[:js_unit_tests].steps.find { |step| step.name == 'Setup' }
      expect(new_workflow.env[:'NODE-CACHE']).to(eq('yarn'))
      expect(setup.with[:'node-cache-dependency-path']).to(eq('yarn.lock'))
    end

    it 'leaves the cache off when two package managers are detected', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      stub_config_file_reads(js_language_yaml)
      stub_js_language_detection(root_lockfiles: %w[package-lock.json yarn.lock])

      builder.build

      setup = new_workflow.jobs[:js_unit_tests].steps.find { |step| step.name == 'Setup' }
      expect(setup.with).not_to(have_key(:'node-cache'))
      expect(setup.with).not_to(have_key(:'node-cache-dependency-path'))
    end

    it 'adds no cache options for a language that has not opted in', :aggregate_failures do # rubocop:disable RSpec/ExampleLength
      stub_config_file_reads(go_language_yaml)
      stub_go_language_detection

      builder.build

      setup = new_workflow.jobs[:go_unit_tests].steps.find { |step| step.name == 'Setup' }
      expect(setup.with.keys.grep(/cache/)).to(be_empty)
      expect(new_workflow.env.keys.grep(/CACHE/)).to(be_empty)
    end
  end

  describe 'failure artifacts' do # rubocop:disable RSpec/MultipleMemoizedHelpers
    let(:js_artifacts_yaml) do
      config = js_language_config.deep_dup
      config[:js][:failure_artifacts] = [
        { marker: 'playwright.config.{js,ts}', paths: %w[playwright-report test-results] },
        { marker: 'cypress.config.{js,ts}', paths: ['cypress/screenshots', 'test-results'] }
      ]
      Psych.dump(config.deep_stringify_keys)
    end

    let(:present_markers) { ['playwright.config.{js,ts}']                                    }
    let(:js_steps)        { new_workflow.jobs[:js_unit_tests].steps                          }
    let(:artifacts_step)  { js_steps.find { |step| step.name == 'Upload Failure Artifacts' } }

    before do
      allow(File).to(receive(:exist?).and_call_original)
      stub_config_file_reads(js_artifacts_yaml)
      stub_js_language_detection
      allow(Dir).to(receive(:glob).and_call_original)
      allow(Dir).to(receive(:glob).with(/config\./)) { |marker| present_markers.include?(marker) ? [marker] : [] }
      allow($stdout).to(receive(:puts))
    end

    it 'uploads the matched marker paths right after the test step when a test fails', :aggregate_failures do
      builder.build

      expect(js_steps.map(&:name).last(2)).to(eq(['Jest', 'Upload Failure Artifacts']))
      expect(artifacts_step.if).to(eq('failure()'))
      expect(artifacts_step.uses).to(eq(GHB.external_action('actions/upload-artifact')))
      expect(artifacts_step.with).to(eq(name: 'failure-artifacts-${{strategy.job-index}}', path: "playwright-report\ntest-results", 'if-no-files-found': 'ignore'))
    end

    context 'when several markers match' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:present_markers) { ['playwright.config.{js,ts}', 'cypress.config.{js,ts}'] }

      it 'uploads the union of their paths once each' do
        builder.build

        expect(artifacts_step.with[:path]).to(eq("playwright-report\ntest-results\ncypress/screenshots"))
      end
    end

    context 'when no marker matches' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:present_markers) { [] }

      it 'adds no upload step' do
        builder.build

        expect(artifacts_step).to(be_nil)
      end
    end

    it 'adds no upload step for a language that declares no failure artifacts' do
      stub_config_file_reads(go_language_yaml)
      stub_go_language_detection

      builder.build

      expect(new_workflow.jobs[:go_unit_tests].steps.map(&:name)).not_to(include('Upload Failure Artifacts'))
    end

    context 'when regenerating a job the user turned into a matrix' do # rubocop:disable RSpec/MultipleMemoizedHelpers
      let(:matrix) { { 'fail-fast': false, matrix: { suite: %w[unit e2e] } } }

      before do
        job_matrix = matrix

        old_workflow.do_job(:js_unit_tests) do
          do_name('JavaScript Unit Tests')
          do_strategy(job_matrix)
          do_step('Jest') { do_run('npm run test:${{matrix.suite}}') }
          do_step('Upload Failure Artifacts') do
            do_if("failure() && matrix.suite == 'e2e'")
            do_uses('actions/upload-artifact@v4')
            do_with({ name: 'e2e-${{matrix.suite}}', path: 'test-results' })
          end
        end
      end

      it 'keeps the matrix and the leg-aware test command', :aggregate_failures do
        builder.build

        test_step = js_steps.find { |step| step.name == 'Jest' }

        expect(new_workflow.jobs[:js_unit_tests].strategy).to(eq(matrix))
        expect(test_step.run).to(eq('npm run test:${{matrix.suite}}'))
      end

      it 'keeps the customised condition and inputs but refreshes the action version', :aggregate_failures do
        builder.build

        expect(artifacts_step.if).to(eq("failure() && matrix.suite == 'e2e'"))
        expect(artifacts_step.with).to(eq(name: 'e2e-${{matrix.suite}}', path: 'test-results'))
        expect(artifacts_step.uses).to(eq(GHB.external_action('actions/upload-artifact')))
      end
    end

    it 'ships failure artifacts for the languages whose test tools leave them behind' do
      languages = Psych.safe_load_file("#{__dir__}/../../config/languages.yaml", symbolize_names: true)
      declaring = languages.select { |_name, language| language.is_a?(Hash) && language[:failure_artifacts] }

      expect(declaring.keys).to(contain_exactly(:js, :kotlin, :php, :ruby))
    end
  end

  describe '#sync_formula_ruby_versions' do # rubocop:disable RSpec/MultipleMemoizedHelpers
    let(:formula) do
      <<~FORMULA
        class Soup < Formula
          url 'https://example.com/soup.git',
              tag: '1.0.0',
              revision: 'abc'
          license 'MIT'
          depends_on 'ruby@4.0'
          formula_opt_bin("ruby@4.0")
          "\#{HOMEBREW_PREFIX}/opt/ruby@4.0/bin/ruby"
        end
      FORMULA
    end

    let(:updated_formula) { formula.gsub('ruby@4.0', 'ruby@4.1') }

    before { allow($stdout).to(receive(:puts)) }

    around do |example|
      Dir.mktmpdir { |dir| Dir.chdir(dir) { example.run } } # rubocop:disable ThreadSafety/DirChdir
    end

    def sync(version)
      builder.__send__(:sync_ruby_version_files, version)
    end

    %w[soup.rb Formula/s/soup.rb].each do |path|
      it "moves every versioned Ruby in #{path} to the new minor" do
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, formula)
        sync('4.1.0')

        expect(File.read(path)).to(eq(updated_formula))
      end
    end

    [
      ['a formula on the unversioned Ruby', 'soup.rb', "class Soup < Formula\n  license 'MIT'\n  depends_on 'ruby'\nend\n"],
      ['a Ruby file that is not a formula', 'script.rb', "class Soup\n  NAME = 'ruby@4.0'\nend\n"],
      ['a formula already on the minor', 'soup.rb', "class Soup < Formula\n  license 'MIT'\n  depends_on 'ruby@4.1'\nend\n"],
      ['a file that is not valid UTF-8', 'latin.rb', "# caf\xE9\n"]
    ].each do |description, path, content|
      it "leaves #{description} untouched" do
        File.binwrite(path, content)
        sync('4.1.0')

        expect(File.binread(path)).to(eq(content.b))
      end
    end

    it 'skips a broken symlink and a folder named like a Ruby file' do
      File.symlink('missing.rb', 'broken.rb')
      FileUtils.mkdir_p('folder.rb')

      expect { sync('4.1.0') }
        .not_to(raise_error)
    end

    it 'ignores a version without a minor' do
      File.write('soup.rb', formula)
      sync('4')

      expect(File.read('soup.rb')).to(eq(formula))
    end
  end

  describe '#reconcile_version_file' do # rubocop:disable RSpec/MultipleMemoizedHelpers
    let(:ruby_option) { { name: 'ruby-version', value: '4.0.7' }                                         }
    let(:gemfile)     { "source 'https://rubygems.org'\n\nruby '4.0.6'\ngem 'rails'\n"                   }
    let(:lockfile)    { "DEPENDENCIES\n  rails\n\nRUBY VERSION\n  ruby 4.0.6\n\nBUNDLED WITH\n  2.7.0\n" }
    let(:dockerfile)  { "ARG RUBY_VERSION=4.0.6\nFROM ruby:$RUBY_VERSION-slim AS base\n"                 }

    before do
      allow(File).to(receive(:exist?).and_call_original)
      allow(File).to(receive(:exist?).with('Gemfile').and_return(true))
      allow(File).to(receive(:exist?).with('Gemfile.lock').and_return(true))
      allow(File).to(receive(:exist?).with('Dockerfile').and_return(true))
      allow(File).to(receive(:read).with('Gemfile').and_return(gemfile))
      allow(File).to(receive(:read).with('Gemfile.lock').and_return(lockfile))
      allow(File).to(receive(:read).with('Dockerfile').and_return(dockerfile))
      allow(File).to(receive(:write))
      allow($stdout).to(receive(:puts))
    end

    it 'updates the pinned Ruby in Gemfile and Gemfile.lock along with .ruby-version' do # rubocop:disable RSpec/MultipleExpectations
      allow(File).to(receive(:read).with('.ruby-version').and_return("4.0.6\n"))

      builder.__send__(:reconcile_version_file, ruby_option, '.ruby-version', 'ruby')

      expect(File).to(have_received(:write).with('.ruby-version', "4.0.7\n"))
      expect(File).to(have_received(:write).with('Gemfile', gemfile.sub("ruby '4.0.6'", "ruby '4.0.7'")))
      expect(File).to(have_received(:write).with('Gemfile.lock', lockfile.sub('ruby 4.0.6', 'ruby 4.0.7')))
    end

    it 'updates the Ruby pinned in the Dockerfile ARG' do
      allow(File).to(receive(:read).with('.ruby-version').and_return("4.0.6\n"))

      builder.__send__(:reconcile_version_file, ruby_option, '.ruby-version', 'ruby')

      expect(File).to(have_received(:write).with('Dockerfile', dockerfile.sub('4.0.6', '4.0.7')))
    end

    it 'syncs a stale Gemfile even when .ruby-version already matches' do
      allow(File).to(receive(:read).with('.ruby-version').and_return("4.0.7\n"))

      builder.__send__(:reconcile_version_file, ruby_option, '.ruby-version', 'ruby')

      expect(File).to(have_received(:write).with('Gemfile', gemfile.sub("ruby '4.0.6'", "ruby '4.0.7'")))
    end

    it 'leaves a Gemfile that reads the version file untouched' do
      allow(File).to(receive(:read).with('.ruby-version').and_return("4.0.7\n"))
      allow(File).to(receive(:read).with('Gemfile').and_return("ruby file: '.ruby-version'\n"))

      builder.__send__(:reconcile_version_file, ruby_option, '.ruby-version', 'ruby')

      expect(File).not_to(have_received(:write).with('Gemfile', anything))
    end

    it 'syncs the Gemfile when a relaxed .ruby-version moves to the latest patch of its minor' do # rubocop:disable RSpec/MultipleExpectations, RSpec/ExampleLength
      allow(mock_options).to(receive(:strict_version_check_for?).and_return(false))
      allow(File).to(receive(:read).with('.ruby-version').and_return("3.4.1\n"))
      allow(File).to(receive(:read).with('Gemfile').and_return("ruby '3.4.1'\n"))
      builder.instance_variable_set(:@latest_patches, { ruby: %w[3.4.13 4.0.7] })

      builder.__send__(:reconcile_version_file, ruby_option, '.ruby-version', 'ruby')

      expect(File).to(have_received(:write).with('.ruby-version', "3.4.13\n"))
      expect(File).to(have_received(:write).with('Gemfile', "ruby '3.4.13'\n"))
    end

    it 'does not touch the Gemfile when strict_version_check is false' do
      allow(mock_options).to(receive(:strict_version_check_for?).and_return(false))
      allow(File).to(receive(:read).with('.ruby-version').and_return("4.0.6\n"))

      builder.__send__(:reconcile_version_file, ruby_option, '.ruby-version', 'ruby')

      expect(File).not_to(have_received(:write))
    end
  end

  describe '#version_file_mismatch?' do # rubocop:disable RSpec/MultipleMemoizedHelpers
    it 'treats a recommendation that only adds a more specific patch as a match (.php-version 8.5 vs 8.5.6)' do
      expect(builder.__send__(:version_file_mismatch?, '8.5', '8.5.6')).to(be(false))
    end

    it 'treats an identical version as a match' do
      expect(builder.__send__(:version_file_mismatch?, '3.13.13', '3.13.13')).to(be(false))
    end

    it 'flags a real minor-version difference as a mismatch (.python-version 3.13.13 vs 3.14.5)' do
      expect(builder.__send__(:version_file_mismatch?, '3.13.13', '3.14.5')).to(be(true))
    end

    it 'does not treat a numerically adjacent prefix as a match (8.5 vs 8.50.0)' do
      expect(builder.__send__(:version_file_mismatch?, '8.5', '8.50.0')).to(be(true))
    end
  end

  private

  def stub_config_file_reads(languages_yaml)
    allow(builder).to(receive(:cached_file_read).with(/languages\.yaml/).and_return(languages_yaml))
    allow(builder).to(receive(:cached_file_read).with(/apt\.yaml/).and_return(apt_config_yaml))
    allow(builder).to(receive(:cached_file_read).with(/mongodb\.yaml/).and_return(mongodb_config_yaml))
    allow(builder).to(receive(:cached_file_read).with(/mysql\.yaml/).and_return(mysql_config_yaml))
    allow(builder).to(receive(:cached_file_read).with(/redis\.yaml/).and_return(redis_config_yaml))
    allow(builder).to(receive(:cached_file_read).with(/opensearch\.yaml/).and_return(opensearch_config_yaml))
  end

  def stub_go_language_detection
    allow(builder).to(receive_messages(find_files_matching: ['./main.go'], file_contains?: false))
    allow(File).to(receive(:file?).with('go.mod').and_return(true))
    allow(File).to(receive(:exist?).with('.go-version').and_return(false))
    allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))
  end

  # subdir_lockfiles are only reachable through find_subdir_dependencies' depth-limited scan.
  def stub_js_language_detection(root_lockfiles: ['package-lock.json'], subdir_lockfiles: [])
    allow(builder).to(receive(:file_contains?).and_return(false))
    subdir_paths = subdir_lockfiles.map { |path| "./#{path}" }

    allow(builder).to(receive(:find_files_matching)) do |_dir, pattern, _excluded, **kwargs|
      kwargs[:max_depth] ? subdir_paths.grep(pattern) : ['./index.js']
    end

    %w[package-lock.json yarn.lock].each do |lockfile|
      allow(File).to(receive(:file?).with(lockfile).and_return(root_lockfiles.include?(lockfile)))
    end

    allow(File).to(receive(:exist?).with('.node-version').and_return(false))
    allow(File).to(receive(:exist?).with('.nvmrc').and_return(false))
    allow(File).to(receive(:exist?).with('Podfile.lock').and_return(false))
  end

  def stub_non_strict_config_file_reads(target_builder, languages_yaml)
    allow(target_builder).to(receive(:cached_file_read).with(/languages\.yaml/).and_return(languages_yaml))
    allow(target_builder).to(receive(:cached_file_read).with(/apt\.yaml/).and_return(apt_config_yaml))
    allow(target_builder).to(receive(:cached_file_read).with(/mongodb\.yaml/).and_return(mongodb_config_yaml))
    allow(target_builder).to(receive(:cached_file_read).with(/mysql\.yaml/).and_return(mysql_config_yaml))
    allow(target_builder).to(receive(:cached_file_read).with(/redis\.yaml/).and_return(redis_config_yaml))
    allow(target_builder).to(receive(:cached_file_read).with(/opensearch\.yaml/).and_return(opensearch_config_yaml))
  end
end
