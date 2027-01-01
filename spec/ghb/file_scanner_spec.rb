# frozen_string_literal: true

RSpec.describe(GHB::FileScanner) do
  let(:test_class) do
    Class.new do
      include GHB::FileScanner

      attr_writer :options

      def initialize
        @file_cache = {}
        @options = Struct.new(:languages_config_file).new('config/languages.yaml')
      end

      public :find_files_matching, :file_contains?, :file_shebang_matches?, :atomic_copy_config, :excluded_dirs_from_config
    end
  end

  let(:scanner) { test_class.new }

  describe '#file_shebang_matches?' do
    let(:temp_dir) { Dir.mktmpdir('ghb-shebang') }
    let(:shell)    { %r{\A\#!.*[/ ](ba|da|k)?sh([[:space:]]|\z)} }

    after { FileUtils.rm_rf(temp_dir) }

    def write(name, contents)
      path = "#{temp_dir}/#{name}"
      File.write(path, contents)
      path
    end

    it 'matches an env-resolved bash shebang' do
      expect(scanner.file_shebang_matches?(write('tool', "#!/usr/bin/env bash\necho hi\n"), shell)).to(be(true))
    end

    it 'matches a plain sh shebang' do
      expect(scanner.file_shebang_matches?(write('tool', "#!/bin/sh\necho hi\n"), shell)).to(be(true))
    end

    it 'matches a shebang carrying flags' do
      expect(scanner.file_shebang_matches?(write('tool', "#!/bin/bash -e\necho hi\n"), shell)).to(be(true))
    end

    it 'rejects a ruby shebang' do
      expect(scanner.file_shebang_matches?(write('tool', "#!/usr/bin/env ruby\nputs 1\n"), shell)).to(be(false))
    end

    it 'rejects a bats shebang' do
      # "bats" must not be mistaken for a shell: ShellCheck cannot parse @test.
      expect(scanner.file_shebang_matches?(write('tool', "#!/usr/bin/env bats\n"), shell)).to(be(false))
    end

    it 'reads only the first line' do
      # A script that merely mentions bash is not a bash script.
      expect(scanner.file_shebang_matches?(write('tool', "#!/usr/bin/env python3\n# install with bash\n"), shell)).to(be(false))
    end

    it 'returns false for a file with no shebang at all' do
      expect(scanner.file_shebang_matches?(write('tool', "@ECHO OFF\n"), shell)).to(be(false))
    end

    it 'returns false for an empty file' do
      expect(scanner.file_shebang_matches?(write('tool', ''), shell)).to(be(false))
    end

    it 'returns false for a missing file' do
      expect(scanner.file_shebang_matches?("#{temp_dir}/absent", shell)).to(be(false))
    end

    it 'returns false for binary content rather than raising' do
      expect(scanner.file_shebang_matches?(write('tool', "\xff\xfe\x00binary"), shell)).to(be(false))
    end
  end

  describe '#find_files_matching' do
    let(:temp_dir) { Dir.mktmpdir('ghb-test') }

    after do
      FileUtils.rm_rf(temp_dir)
    end

    it 'finds files matching a pattern' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      FileUtils.touch("#{temp_dir}/test.rb")
      FileUtils.touch("#{temp_dir}/test.js")
      FileUtils.mkdir_p("#{temp_dir}/lib")
      FileUtils.touch("#{temp_dir}/lib/app.rb")

      pattern = /\.rb$/
      matches = scanner.find_files_matching(temp_dir, pattern, [])

      expect(matches).to(include("#{temp_dir}/test.rb"))
      expect(matches).to(include("#{temp_dir}/lib/app.rb"))
      expect(matches).not_to(include("#{temp_dir}/test.js"))
    end

    it 'excludes specified paths' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      FileUtils.mkdir_p("#{temp_dir}/vendor")
      FileUtils.touch("#{temp_dir}/app.rb")
      FileUtils.touch("#{temp_dir}/vendor/gem.rb")

      pattern = /\.rb$/
      matches = scanner.find_files_matching(temp_dir, pattern, ['vendor'])

      expect(matches).to(include("#{temp_dir}/app.rb"))
      expect(matches).not_to(include("#{temp_dir}/vendor/gem.rb"))
    end

    it 'ignores blank exclusion fragments' do
      FileUtils.mkdir_p("#{temp_dir}/generated")
      FileUtils.touch(["#{temp_dir}/app.rb", "#{temp_dir}/generated/gem.rb"])

      expect(scanner.find_files_matching(temp_dir, /\.rb$/, ['', 'generated'])).to(eq(["#{temp_dir}/app.rb"]))
    end

    it 'excludes nothing when no exclusions are configured' do
      FileUtils.mkdir_p("#{temp_dir}/vendor")
      FileUtils.touch("#{temp_dir}/vendor/gem.rb")
      allow(scanner).to(receive(:excluded_dirs_from_config).and_return([]))

      expect(scanner.find_files_matching(temp_dir, /\.rb$/, [''])).to(eq(["#{temp_dir}/vendor/gem.rb"]))
    end

    it 'does not exclude a directory whose name starts with an excluded fragment' do
      FileUtils.mkdir_p(["#{temp_dir}/app", "#{temp_dir}/application"])
      FileUtils.touch(["#{temp_dir}/app/sub.rb", "#{temp_dir}/application/main.rb"])

      expect(scanner.find_files_matching(temp_dir, /\.rb$/, ['app'])).to(eq(["#{temp_dir}/application/main.rb"]))
    end

    it 'does not exclude a directory that contains an excluded fragment' do
      FileUtils.mkdir_p("#{temp_dir}/mylibraries")
      FileUtils.touch("#{temp_dir}/mylibraries/util.rb")

      expect(scanner.find_files_matching(temp_dir, /\.rb$/, ['lib'])).to(eq(["#{temp_dir}/mylibraries/util.rb"]))
    end

    it 'normalises a leading ./ and trailing slash on excluded fragments' do
      FileUtils.mkdir_p(["#{temp_dir}/generated", "#{temp_dir}/generated_docs"])
      FileUtils.touch(["#{temp_dir}/generated/gem.rb", "#{temp_dir}/generated_docs/doc.rb"])

      expect(scanner.find_files_matching(temp_dir, /\.rb$/, ['./generated/'])).to(eq(["#{temp_dir}/generated_docs/doc.rb"]))
    end

    it 'excludes a multi-segment submodule path and an excluded file' do
      FileUtils.mkdir_p(["#{temp_dir}/modules/shared", "#{temp_dir}/modules/shared_ui", "#{temp_dir}/config"])
      FileUtils.touch(["#{temp_dir}/modules/shared/a.yaml", "#{temp_dir}/modules/shared_ui/b.yaml", "#{temp_dir}/config/linters.yaml", "#{temp_dir}/config/linters.yaml.bak"])

      matches = scanner.find_files_matching(temp_dir, /\.(yaml|bak)$/, ['modules/shared', 'config/linters.yaml'])

      expect(matches).to(contain_exactly("#{temp_dir}/modules/shared_ui/b.yaml", "#{temp_dir}/config/linters.yaml.bak"))
    end

    it 'does not exclude a directory whose name only starts with a configured excluded dir' do
      FileUtils.mkdir_p("#{temp_dir}/vendored_tools")
      FileUtils.touch("#{temp_dir}/vendored_tools/tool.rb")

      expect(scanner.find_files_matching(temp_dir, /\.rb$/, [])).to(eq(["#{temp_dir}/vendored_tools/tool.rb"]))
    end

    it 'excludes node_modules by default' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      FileUtils.mkdir_p("#{temp_dir}/node_modules")
      FileUtils.touch("#{temp_dir}/app.js")
      FileUtils.touch("#{temp_dir}/node_modules/lib.js")

      pattern = /\.js$/
      matches = scanner.find_files_matching(temp_dir, pattern, [])

      expect(matches).to(include("#{temp_dir}/app.js"))
      expect(matches).not_to(include("#{temp_dir}/node_modules/lib.js"))
    end

    it 'excludes vendor by default' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      FileUtils.mkdir_p("#{temp_dir}/vendor")
      FileUtils.touch("#{temp_dir}/app.rb")
      FileUtils.touch("#{temp_dir}/vendor/bundle.rb")

      pattern = /\.rb$/
      matches = scanner.find_files_matching(temp_dir, pattern, [])

      expect(matches).to(include("#{temp_dir}/app.rb"))
      expect(matches).not_to(include("#{temp_dir}/vendor/bundle.rb"))
    end

    it 'respects max_depth option' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      FileUtils.mkdir_p("#{temp_dir}/a/b/c/d/e/f")
      FileUtils.touch("#{temp_dir}/level0.rb")
      FileUtils.touch("#{temp_dir}/a/level1.rb")
      FileUtils.touch("#{temp_dir}/a/b/c/d/e/f/level6.rb")

      pattern = /\.rb$/

      # max_depth limits how deep we traverse from the starting path
      shallow_matches = scanner.find_files_matching(temp_dir, pattern, [], max_depth: 1)
      deep_matches = scanner.find_files_matching(temp_dir, pattern, [], max_depth: 10)

      # Shallow search should find files near the root but not deeply nested ones
      expect(shallow_matches).to(include("#{temp_dir}/level0.rb"))
      expect(shallow_matches).not_to(include("#{temp_dir}/a/b/c/d/e/f/level6.rb"))

      # Deep search should find all files
      expect(deep_matches).to(include("#{temp_dir}/level0.rb"))
      expect(deep_matches).to(include("#{temp_dir}/a/level1.rb"))
      expect(deep_matches).to(include("#{temp_dir}/a/b/c/d/e/f/level6.rb"))
    end

    it 'returns empty array for non-existent path' do
      matches = scanner.find_files_matching('/nonexistent/path/that/does/not/exist', /\.rb$/, [])
      expect(matches).to(eq([]))
    end

    it 'skips files and folders ignored by the repo .gitignore' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      Dir.mktmpdir('ghb-gitignore-test') do |repo|
        system('git', 'init', '--quiet', repo, out: File::NULL, err: File::NULL)
        File.write("#{repo}/.gitignore", ".ruby-lsp/\n")
        FileUtils.mkdir_p("#{repo}/.ruby-lsp")
        File.write("#{repo}/.ruby-lsp/Gemfile", "source 'x'\n")
        File.write("#{repo}/app.rb", "puts 'hi'\n")

        matches = Dir.chdir(repo) { scanner.find_files_matching('.', /(\.rb|Gemfile)$/, []) } # rubocop:disable ThreadSafety/DirChdir

        expect(matches).to(include('./app.rb'))
        expect(matches).not_to(include('./.ruby-lsp/Gemfile'))
      end
    end

    it 'matches ignored paths exactly, also when the scan starts inside an ignored folder' do # rubocop:disable RSpec/ExampleLength
      Dir.mktmpdir('ghb-gitignore-test') do |repo|
        system('git', 'init', '--quiet', repo, out: File::NULL, err: File::NULL)
        File.write("#{repo}/.gitignore", "cache/\nsecret.rb\n")
        FileUtils.mkdir_p(["#{repo}/cache/deep", "#{repo}/cache_store"])
        %w[cache/deep/a.rb cache_store/b.rb secret.rb secret.rb.rb].each { |file| File.write("#{repo}/#{file}", '') }

        matches =
          Dir.chdir(repo) { ['.', 'cache/deep'].map { |path| scanner.find_files_matching(path, /\.rb$/, []) } } # rubocop:disable ThreadSafety/DirChdir

        expect(matches).to(match([contain_exactly('./cache_store/b.rb', './secret.rb.rb'), []]))
      end
    end

    it 'handles permission denied gracefully' do # rubocop:disable RSpec/ExampleLength
      skip 'Cannot test permission denied as root' if Process.uid.zero? # rubocop:disable RSpec/Pending

      restricted_dir = "#{temp_dir}/restricted"
      FileUtils.mkdir_p(restricted_dir)
      FileUtils.chmod(0o000, restricted_dir)

      expect { scanner.find_files_matching(restricted_dir, /.*/, []) }
        .not_to(raise_error)

      FileUtils.chmod(0o755, restricted_dir)
    end
  end

  describe '#file_contains?' do
    let(:temp_file) { Tempfile.new(['test', '.txt']) }

    after do
      temp_file.close
      temp_file.unlink
    end

    it 'returns true when file contains pattern' do
      temp_file.write("gem 'rails'\ngem 'pg'\ngem 'redis'\n")
      temp_file.flush

      expect(scanner.file_contains?(temp_file.path, 'redis')).to(be(true))
    end

    it 'returns false when file does not contain pattern' do
      temp_file.write("gem 'rails'\ngem 'pg'\n")
      temp_file.flush

      expect(scanner.file_contains?(temp_file.path, 'redis')).to(be(false))
    end

    it 'returns false for non-existent file' do
      expect(scanner.file_contains?('/nonexistent/file.txt', 'pattern')).to(be(false))
    end

    it 'handles partial matches' do
      temp_file.write("mongodb-driver\n")
      temp_file.flush

      expect(scanner.file_contains?(temp_file.path, 'mongo')).to(be(true))
    end
  end

  describe 'command injection prevention' do
    let(:temp_dir) { Dir.mktmpdir('ghb-security-test') }

    after do
      FileUtils.rm_rf(temp_dir)
    end

    it 'does not execute shell commands in patterns' do
      pwned_file = File.join(temp_dir, 'pwned')
      malicious_pattern = "$(touch #{pwned_file})"
      FileUtils.rm_f(pwned_file)

      # This should not create the file
      scanner.find_files_matching(temp_dir, Regexp.new(Regexp.escape(malicious_pattern)), [])

      expect(File.exist?(pwned_file)).to(be(false))
    end

    it 'handles regex special characters safely' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      FileUtils.touch("#{temp_dir}/file.rb")
      FileUtils.touch("#{temp_dir}/file[1].rb")

      pattern = /\[1\]\.rb$/
      matches = scanner.find_files_matching(temp_dir, pattern, [])

      expect(matches).to(include("#{temp_dir}/file[1].rb"))
      expect(matches).not_to(include("#{temp_dir}/file.rb"))
    end
  end

  describe '#atomic_copy_config' do
    let(:temp_dir) { Dir.mktmpdir('ghb-atomic-test') }

    after do
      FileUtils.rm_rf(temp_dir)
    end

    it 'copies file to target location' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      source = "#{temp_dir}/source.txt"
      target = "#{temp_dir}/target.txt"
      File.write(source, "original content\n")

      scanner.atomic_copy_config(source, target)

      expect(File.exist?(target)).to(be(true))
      expect(File.read(target)).to(eq("original content\n"))
    end

    it 'applies transformation block to content' do
      source = "#{temp_dir}/source.txt"
      target = "#{temp_dir}/target.txt"
      File.write(source, "hello world\n")

      scanner.atomic_copy_config(source, target, &:upcase)

      expect(File.read(target)).to(eq("HELLO WORLD\n"))
    end

    it 'replaces existing regular file' do # rubocop:disable RSpec/ExampleLength
      source = "#{temp_dir}/source.txt"
      target = "#{temp_dir}/target.txt"
      File.write(source, "new content\n")
      File.write(target, "old content\n")

      scanner.atomic_copy_config(source, target)

      expect(File.read(target)).to(eq("new content\n"))
    end

    it 'replaces existing symlink' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      source = "#{temp_dir}/source.txt"
      target = "#{temp_dir}/target.txt"
      other = "#{temp_dir}/other.txt"
      File.write(source, "new content\n")
      File.write(other, "other content\n")
      FileUtils.ln_s(other, target)

      scanner.atomic_copy_config(source, target)

      expect(File.symlink?(target)).to(be(false))
      expect(File.read(target)).to(eq("new content\n"))
    end

    it 'cleans up temp file on failure' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      source = "#{temp_dir}/source.txt"
      target = "#{temp_dir}/subdir/target.txt"
      File.write(source, "content\n")
      # Don't create subdir - this will cause mv to fail

      expect { scanner.atomic_copy_config(source, target) }
        .to(raise_error(Errno::ENOENT))

      # Verify no temp files left behind
      temp_files = Dir.glob("#{temp_dir}/*.tmp.*")
      expect(temp_files).to(be_empty)
    end

    it 'preserves original file if copy fails' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      source = "#{temp_dir}/nonexistent.txt"
      target = "#{temp_dir}/target.txt"
      File.write(target, "original content\n")

      expect { scanner.atomic_copy_config(source, target) }
        .to(raise_error(Errno::ENOENT))

      # Original file should still exist with original content
      expect(File.read(target)).to(eq("original content\n"))
    end
  end
end
