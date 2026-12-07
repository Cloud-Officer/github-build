# frozen_string_literal: true

require 'active_support/core_ext/hash/keys'
require 'psych'

require_relative '../ghb'

module GHB
  module ConfigLoader
    private

    def cached_file_read(path)
      @file_cache[path] ||= File.read(path)
    end

    def config_path(relative_path)
      File.join(ROOT, relative_path)
    end

    def parse_config(relative_path)
      Psych.safe_load(cached_file_read(config_path(relative_path)), permitted_classes: [Symbol])
    end

    def load_config(relative_path)
      @loaded_configs ||= {}
      return @loaded_configs[relative_path] if @loaded_configs.key?(relative_path)

      @loaded_configs[relative_path] = parse_config(relative_path)&.deep_symbolize_keys
    end
  end
end
