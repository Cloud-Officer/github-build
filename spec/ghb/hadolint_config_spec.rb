# frozen_string_literal: true

RSpec.describe('config/linters/.hadolint.yaml') do # rubocop:disable RSpec/DescribeClass
  let(:ignored) { Psych.safe_load(File.read("#{__dir__}/../../config/linters/.hadolint.yaml"))['ignored'] }

  it 'ignores unpinned pecl installs like the other package managers' do
    expect(ignored).to(include('DL3068'))
  end
end
