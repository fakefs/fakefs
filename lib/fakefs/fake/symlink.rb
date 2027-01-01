# frozen_string_literal: true

module FakeFS
  # Fake symlink class
  class FakeSymlink
    attr_accessor :name, :target, :parent
    attr_reader :link_metadata

    def initialize(target)
      @target = target
      @link_metadata = FakeFile.new
      @link_metadata.mode = 0o120777
    end

    def inspect
      "symlink(#{name} -> #{target.split('/').last})"
    end

    def entry
      FileSystem.find(File.expand_path(target.to_s, parent.to_s))
    end

    def delete
      @link_metadata.inode.free_inode_num
      parent.delete(self)
    end

    def to_s
      File.join(parent.to_s, name)
    end

    def respond_to_missing?(method, include_private = false)
      entry.respond_to?(method, include_private)
    end

    private

    def method_missing(*args, &block)
      entry.send(*args, &block)
    end
  end
end
