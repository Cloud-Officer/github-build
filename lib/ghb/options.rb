# frozen_string_literal: true

require 'optparse'
require 'shellwords'

require_relative '../ghb'
require_relative 'status'
require_relative 'test_shards'

module GHB
  class Options
    ARGS_COMMENT_PREFIX = '# github-build'
    # Flags that are one-shot in nature and must not be persisted to the generated workflow header.
    EPHEMERAL_FLAGS = %w[--sync_required_status_checks].freeze
    # Flags removed from the CLI that may still linger in a downstream repo's persisted build.yml header.
    REMOVED_FLAGS = %w[--mono_repo --options-elasticsearch --skip_dependabot --only_dependabot --skip_codeql].freeze
    REMOVED_VALUE_FLAGS = %w[--options-elasticsearch].freeze
    ASG_ROLLOUT_ENVIRONMENT = /\A(?:beta|rc|prod)\d+\z/
    ASG_ROLLOUT_INSTANCE = /\A(?:api|grpc|worker|ml)\z/
    private_constant :ARGS_COMMENT_PREFIX
    private_constant :EPHEMERAL_FLAGS
    private_constant :REMOVED_FLAGS
    private_constant :REMOVED_VALUE_FLAGS
    private_constant :ASG_ROLLOUT_ENVIRONMENT
    private_constant :ASG_ROLLOUT_INSTANCE

    def self.checked_list(value, pattern, flag, expected)
      items = value.split(',').map(&:strip)
      items.reject!(&:empty?)
      invalid = items.grep_v(pattern)
      raise(ConfigError, "Invalid #{flag} value '#{invalid.join(', ')}': expected #{expected}") unless invalid.empty? && !items.empty?

      items.uniq
    end

    def initialize(argv = [])
      @application_name = Dir.pwd.split('/').last.split('-').last
      @asg_rollout_environments = []
      @asg_rollout_instances = nil
      @argv = argv.empty? ? args_from_file(DEFAULT_BUILD_FILE) : argv.dup
      @original_argv = @argv.reject { |arg| EPHEMERAL_FLAGS.include?(arg) }
      @build_file = DEFAULT_BUILD_FILE
      @excluded_folders = []
      @force_codedeploy_setup = false
      @gitignore_config_file = DEFAULT_GITIGNORE_CONFIG_FILE
      @ignored_linters = {}
      @languages_config_file = DEFAULT_LANGUAGES_CONFIG_FILE
      @linters_config_file = DEFAULT_LINTERS_CONFIG_FILE
      @options_config_files = SERVICES.to_h { |service| [service, GHB.service_config_file(service)] }
      @organization = Dir.pwd.split('/')[-2]
      @parser = OptionParser.new
      @skip_semgrep = false
      @skip_gitignore = false
      @skip_license_check = false
      @skip_repository_settings = false
      @get_ignored_folders = false
      @skip_slack = false
      @strict_version_check = true
      @relaxed_version_keys = []
      @sync_required_status_checks = false
      @test_shards = {}
      @xcode_cloud_publish = false

      setup_parser
    end

    attr_reader :application_name, :asg_rollout_environments, :build_file, :excluded_folders, :force_codedeploy_setup, :get_ignored_folders, :gitignore_config_file, :ignored_linters, :languages_config_file, :linters_config_file, :options_config_files, :organization, :original_argv, :relaxed_version_keys, :skip_gitignore, :skip_license_check, :skip_repository_settings, :skip_semgrep, :skip_slack, :strict_version_check, :sync_required_status_checks, :test_shards, :xcode_cloud_publish

    def parse
      @parser.parse!(@argv)

      self
    end

    def asg_rollout_instances
      @asg_rollout_instances || [@application_name]
    end

    def strict_version_check_for?(key)
      @strict_version_check && !@relaxed_version_keys.include?(key.to_s)
    end

    def args_comment
      return '' if @original_argv.empty?

      "#{ARGS_COMMENT_PREFIX} #{@original_argv.map { |arg| Shellwords.escape(arg) }
.join(' ')}\n"
    end

    private

    def args_from_file(file)
      return [] unless File.exist?(file)

      first_line = File.foreach(file).first&.strip
      return [] if first_line.nil? || !first_line.start_with?(ARGS_COMMENT_PREFIX)

      args_string = first_line.sub(ARGS_COMMENT_PREFIX, '').strip
      strip_removed_flags(Shellwords.split(args_string), file)
    rescue ArgumentError => e
      raise(ConfigError, "Malformed github-build args in #{file}: #{e.message}")
    end

    def strip_removed_flags(args, file)
      kept = []
      remaining = args.dup

      until remaining.empty?
        arg = remaining.shift
        flag = removed_flag(arg)

        if flag
          warn("Warning: ignoring removed option '#{flag}' from #{file} header; it will be dropped on the next regeneration")
          remaining.shift if arg == flag && REMOVED_VALUE_FLAGS.include?(flag)
        else
          kept << arg
        end
      end

      kept
    end

    def removed_flag(arg)
      REMOVED_FLAGS.find { |flag| arg == flag || arg.start_with?("#{flag}=") }
    end

    def setup_parser
      @parser.banner = 'Usage: github-build options'
      @parser.separator('')
      @parser.separator('options')

      setup_path_options
      setup_behavior_options
      setup_skip_options

      @parser.on_tail('-h', '--help', 'Show this message') do
        puts(@parser)
        exit(Status::SUCCESS_EXIT_CODE)
      end
    end

    # File / config path overrides.
    def setup_path_options
      @parser.on('', '--build_file file', 'Path to build file') do |file|
        @build_file = file
      end

      @parser.on('', '--excluded_folders excluded_folders', 'Comma separated list of folder paths to ignore') do |excluded_folders|
        @excluded_folders = excluded_folders.split(',').reject(&:empty?)
      end

      @parser.on('', '--gitignore_config_file file', 'Path to gitignore config file') do |file|
        @gitignore_config_file = file
      end

      @parser.on('', '--languages_config_file file', 'Path to languages config file') do |file|
        @languages_config_file = file
      end

      @parser.on('', '--linters_config_file file', 'Path to linters config file') do |file|
        @linters_config_file = file
      end

      setup_service_options
    end

    # One --options-<service> path override per SERVICES registry entry.
    def setup_service_options
      SERVICES.each do |service|
        @parser.on('', "--options-#{service} file", "Path to #{GHB.service_display_name(service)} options file") do |file|
          @options_config_files[service] = file
        end
      end
    end

    # Identity and behavior toggles.
    def setup_behavior_options
      @parser.on('', '--application_name application_name', 'Name of the CodeDeploy application') do |application_name|
        @application_name = application_name
      end

      @parser.on('', '--asg_rollout_environments environments', 'After each CodeDeploy deploy, roll out the auto scaling groups of these environments through deploy-runner, e.g. beta1,rc5,prod3') do |environments|
        @asg_rollout_environments = Options.checked_list(environments, ASG_ROLLOUT_ENVIRONMENT, '--asg_rollout_environments', 'beta1, rc5 or prod3')
      end

      @parser.on('', '--asg_rollout_instances instances', 'Instances whose standalone AMI is built and auto scaling group rolled out (default: the CodeDeploy application name)') do |instances|
        @asg_rollout_instances = Options.checked_list(instances, ASG_ROLLOUT_INSTANCE, '--asg_rollout_instances', 'api, grpc, worker or ml')
      end

      @parser.on('', '--organization organization', 'GitHub organization') do |organization|
        @organization = organization
      end

      @parser.on('', '--force_codedeploy_setup', 'Force executing the setup step in CodeDeploy even if not technically required') do
        @force_codedeploy_setup = true
      end

      @parser.on('', '--get_ignored_folders', 'Output ignored folders as JSON and exit') do
        @get_ignored_folders = true
      end

      @parser.on('', '--ignored_linters ignored_linters', 'Ignore linter keys in linter config file') do |ignored_linters|
        ignored_linters.split(',').each do |key|
          @ignored_linters[key.to_sym] = true
        end
      end

      @parser.on('', '--no_strict_version_check [keys]', 'Do not auto-update when VERSION options do not match recommended defaults (a version file still moves to the latest patch of its minor); optionally only for a comma separated list of languages or services, e.g. php,mysql') do |keys|
        if keys.nil?
          @strict_version_check = false
        else
          keys.split(',').each do |key|
            normalized = key.strip.downcase
            @relaxed_version_keys |= [normalized] unless normalized.empty?
          end
        end
      end

      @parser.on('', '--test_shards test_shards', "Split unit tests into parallel jobs, e.g. test=4,test:system=2,jest=3 (keys: #{TestShards::KEYS.join(', ')})") do |test_shards|
        @test_shards = TestShards.parse(test_shards)
      end

      @parser.on('', '--xcode_cloud_publish', 'On a version tag, publish the notarized macOS application Xcode Cloud built to AWS S3') do
        @xcode_cloud_publish = true
      end

      @parser.on('', '--sync_required_status_checks', 'When branch protection requires checks that are no longer generated, overwrite the remote check list with the expected one without asking (useful when renaming jobs/matrix values)') do
        @sync_required_status_checks = true
      end
    end

    # Skip flags.
    def setup_skip_options
      @parser.on('', '--skip_semgrep', 'Skip Semgrep') do
        @skip_semgrep = true
      end

      @parser.on('', '--skip_gitignore', 'Skip update of gitignore file') do
        @skip_gitignore = true
      end

      @parser.on('', '--skip_license_check', 'Skip license check') do
        @skip_license_check = true
      end

      @parser.on('', '--skip_repository_settings', 'Skip check of repository settings') do
        @skip_repository_settings = true
      end

      @parser.on('', '--skip_slack', 'Skip slack') do
        @skip_slack = true
      end
    end
  end
end
