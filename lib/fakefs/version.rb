# frozen_string_literal: true

module FakeFS
  # Version module
  module Version
    VERSION = '3.3.0'

    def self.to_s
      VERSION
    end
  end
end
