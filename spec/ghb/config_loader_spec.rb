# frozen_string_literal: true

RSpec.describe(GHB::ConfigLoader) do
  let(:file_cache) { {} }

  let(:test_class) do
    Class.new do
      include GHB::ConfigLoader

      def initialize(file_cache)
        @file_cache = file_cache
      end

      public :cached_file_read, :config_path, :parse_config, :load_config
    end
  end

  let(:loader) { test_class.new(file_cache) }
  let(:temp_dir) { Dir.mktmpdir('ghb-config') }

  before { stub_const('GHB::ROOT', temp_dir) }

  after { FileUtils.rm_rf(temp_dir) }

  def write_config(relative_path, contents)
    path = File.join(temp_dir, relative_path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, contents)
  end

  it 'resolves a relative path against GHB::ROOT' do
    expect(loader.config_path('config/languages.yaml')).to(eq(File.join(temp_dir, 'config/languages.yaml')))
  end

  it 'stores file contents in the shared file cache' do
    write_config('config/a.yaml', "key: value\n")

    loader.cached_file_read(loader.config_path('config/a.yaml'))

    expect(file_cache).to(eq({ File.join(temp_dir, 'config/a.yaml') => "key: value\n" }))
  end

  it 'deep-symbolizes the keys of a loaded config' do
    write_config('config/a.yaml', "ruby:\n  short_name: ruby\n  setup_options:\n    - name: ruby-version\n")

    expect(loader.load_config('config/a.yaml')).to(eq({ ruby: { short_name: 'ruby', setup_options: [{ name: 'ruby-version' }] } }))
  end

  it 'keeps string keys when parsing without symbolizing' do
    write_config('config/a.yaml', "ruby:\n  short_name: ruby\n")

    expect(loader.parse_config('config/a.yaml')).to(eq({ ruby: { short_name: 'ruby' } }.deep_stringify_keys))
  end

  it 'permits Symbol values in both parse_config and load_config', :aggregate_failures do
    write_config('config/a.yaml', "mode: :strict\n")

    expect(loader.parse_config('config/a.yaml')).to(eq({ mode: :strict }.deep_stringify_keys))
    expect(loader.load_config('config/a.yaml')).to(eq({ mode: :strict }))
  end

  it 'rejects classes other than Symbol' do
    write_config('config/a.yaml', "when: !ruby/object:Object {}\n")

    expect { loader.load_config('config/a.yaml') }
      .to(raise_error(Psych::DisallowedClass))
  end

  it 'returns nil for an empty config' do
    write_config('config/empty.yaml', '')

    expect(loader.load_config('config/empty.yaml')).to(be_nil)
  end

  it 'raises when the config file is missing' do
    expect { loader.load_config('config/missing.yaml') }
      .to(raise_error(Errno::ENOENT))
  end

  it 'parses each config only once per instance', :aggregate_failures do
    write_config('config/a.yaml', "key: value\n")
    allow(Psych).to(receive(:safe_load).and_call_original)

    first = loader.load_config('config/a.yaml')

    expect(loader.load_config('config/a.yaml')).to(be(first))
    expect(Psych).to(have_received(:safe_load).once)
  end

  it 'memoizes a nil result without parsing again' do
    write_config('config/empty.yaml', '')
    allow(Psych).to(receive(:safe_load).and_call_original)

    2.times { loader.load_config('config/empty.yaml') }

    expect(Psych).to(have_received(:safe_load).once)
  end

  it 'caches distinct paths separately' do
    write_config('config/a.yaml', "name: a\n")
    write_config('config/b.yaml', "name: b\n")

    expect([loader.load_config('config/a.yaml'), loader.load_config('config/b.yaml')]).to(eq([{ name: 'a' }, { name: 'b' }]))
  end
end
