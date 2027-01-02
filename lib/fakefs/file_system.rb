# frozen_string_literal: true

module FakeFS
  # FileSystem module
  module FileSystem
    extend self

    def dir_levels
      @dir_levels ||= ['/']
    end

    def fs
      @fs ||= FakeDir.new('/')
    end

    def clear
      @dir_levels = nil
      @fs = nil
    end

    def files
      fs.entries
    end

    # Finds files/directories using the exact path, without expanding globs.
    def find(path, dir: nil)
      path = RealFile.path(path)
      return nil if path.empty?

      parts = path_parts(normalize_path(path, dir: dir))
      return fs if parts.empty? # '/'

      find_recurser(fs, parts)
    end

    # Finds files/directories expanding globs.
    def find_with_glob(path, find_flags = 0, gave_char_class = false, dir: nil)
      parts = path_parts(normalize_path(path, dir: dir))
      return fs if parts.empty? # '/'

      entries = Globber.expand(path).flat_map do |pattern|
        parts = path_parts(normalize_path(pattern, dir: dir))
        find_with_glob_recurser(fs, parts, find_flags, gave_char_class).flatten
      end

      case entries.length
      when 0 then nil
      when 1 then entries.first
      else entries
      end
    end

    # Keep the spelling of each match separate from the directory being searched.
    # Expanding the whole pattern first would collapse even "missing/..".
    def glob_with_parent(path, flags, base, sort:)
      glob_from(nil, path, flags, sort, base: base)
    end

    def add(path, object = FakeDir.new)
      parts = path_parts(normalize_path(path))

      d = parts[0...-1].reduce(fs) do |dir, part|
        assert_dir dir[part] if dir[part]
        dir[part] ||= FakeDir.new(part, dir)
        dir[part].entry
      end

      assert_dir d
      # Short-circuit if added path is file system root, to avoid adding nil-name fs entries:
      return fs if parts.empty?

      object.name = parts.last
      object.parent = d
      if object.is_a? FakeDir
        d[parts.last] ||= object
      else
        d[parts.last] = object
      end
    end

    # copies directories and files from the real filesystem
    # into our fake one
    def clone(path, target = nil)
      path    = RealFile.expand_path(path)
      pattern = File.join(path, '**', '*')
      files   = if RealFile.file?(path)
                  [path]
                else
                  [path] + RealDir.glob(pattern, RealFile::FNM_DOTMATCH)
                end

      files.each do |f|
        target_path = target ? f.gsub(path, target) : f

        if RealFile.symlink?(f)
          FileUtils.ln_s(RealFile.readlink(f), target_path)
        elsif RealFile.file?(f)
          FileUtils.mkdir_p(File.dirname(target_path))
          File.open(target_path, File::WRITE_ONLY) do |g|
            g.print RealFile.read(f)
          end
        elsif RealFile.directory?(f)
          FileUtils.mkdir_p(target_path)
        end
      end
    end

    def delete(path)
      return unless (node = FileSystem.find(path))
      node.delete
      true
    end

    def chdir(dir, &blk)
      new_dir = find(dir)

      raise Errno::ENOENT, dir.to_s unless new_dir
      raise Errno::ENOTDIR, dir.to_s unless File.directory? new_dir

      dir_levels.push dir.to_s
      return unless blk

      begin
        yield(dir)
      ensure
        dir_levels.pop
      end
    end

    def path_parts(path)
      Globber.path_components(path)
    end

    def normalize_path(path, dir: nil)
      if Pathname.new(path).absolute?
        RealFile.expand_path(path)
      else
        dir ||= dir_levels
        dir = Array(dir)
        parts = dir + [path]
        RealFile.expand_path(parts.reduce do |base, part|
                               Pathname(base) + part
                             end.to_s)
      end
    end

    def realpath(path, basedir, allow_missing:)
      path = File.path(path)
      raise Errno::ENOENT, path if path.empty? && !allow_missing

      if !basedir.nil? && !path.start_with?('/')
        basedir = File.path(basedir)
        path = File.join(basedir, path) unless allow_missing && basedir.empty?
      end
      path = File.join(Dir.pwd, path) unless path.start_with?('/')

      # Expand links before processing '..', which may refer to a different parent.
      parts = path.split('/', -1)
      node = fs
      links = 0
      while (part = parts.shift)
        next if part.empty? || part == '.'
        if part == '..'
          node = node.parent || fs
          next
        end

        raise Errno::ENOTDIR, path unless node.is_a?(FakeDir)
        entry = node[part]
        return File.join(node.to_s, part) if !entry && allow_missing && parts.empty?
        raise Errno::ENOENT, path unless entry

        if entry.is_a?(FakeSymlink)
          links += 1
          raise Errno::ELOOP, path if links > 40

          target = entry.target.to_s
          node = fs if target.start_with?('/')
          parts.unshift(*target.split('/', -1))
        else
          node = entry
        end
      end
      node.to_s
    end

    def current_dir
      find('.')
    end

    private

    def find_recurser(dir, parts, find_flags = 0, gave_char_class = false)
      return nil unless dir.respond_to? :[]
      head, *parts = parts
      match = dir.entries.find { |e| e.name == head }

      if parts.empty? # we're done recursing
        match
      else
        find_recurser(match, parts, find_flags, gave_char_class)
      end
    end

    def glob_from(dir, path, flags, sort, base: nil, first_match: true)
      # Expand alternatives in order, sorting only within each alternative.
      if (group = path[/\A(?<group>\{(?:[^{}]|\g<group>)*\})/])
        tail = path.delete_prefix(group)
        return Globber.expand(group).flat_map do |choice|
          glob_from(dir, choice + tail, flags, sort, base: base, first_match: first_match)
        end
      end

      if dir.nil?
        return [] if path.empty? && !base
        dir = path.start_with?('/') ? fs : find(base || Dir.pwd)
      end
      dir = find(realpath(dir.to_s, nil, allow_missing: false)) if dir.is_a?(FakeSymlink)
      return [] unless dir.is_a?(FakeDir)

      pattern, separator, rest = path.partition('/')
      if pattern == '**' && !separator.empty?
        return [] if path_parts(rest).include?('..')
        rest = rest.delete_prefix('**/') while rest.start_with?('**/')
        paths = glob_from(dir, rest, flags, sort, first_match: first_match)
        dir.entries.each do |child|
          next unless child.is_a?(FakeDir) && File.fnmatch?('*', child.name, flags)
          glob_from(child, path, flags, sort, first_match: false).each { |name| paths << "#{child.name}/#{name}" }
        end
        return sort ? paths.sort_by { |name| name.split('/') } : paths
      end

      if ['', '.', '..'].include?(pattern)
        target = pattern == '..' ? (dir.parent || fs) : dir
        return [pattern] if separator.empty?
        return glob_from(target, rest, flags, sort, first_match: first_match).map { |name| "#{pattern}/#{name}" }
      end

      names = dir.entries.map(&:name)
      # Only the first wildcard in a pattern can match the current directory.
      names.unshift('.') if first_match
      names.select! { |name| File.fnmatch?(pattern, name, flags | File::FNM_EXTGLOB) }
      names.sort! if sort
      return names if separator.empty?

      literal = first_match && !pattern.match?(/[*?\[]/)
      names.flat_map do |name|
        child = name == '.' ? dir : dir[name]
        glob_from(child, rest, flags, sort, first_match: literal).map { |suffix| "#{name}/#{suffix}" }
      end
    rescue Errno::ENOENT, Errno::ENOTDIR, Errno::ELOOP
      []
    end

    def find_with_glob_recurser(dir, parts, find_flags = 0, gave_char_class = false)
      return [] unless dir.respond_to? :[]
      pattern, *parts = parts
      matches =
        case pattern
        when '**'
          case parts
          when ['*']
            parts = [] # end recursion
            directories_under(dir).map do |d|
              d.entries.select do |f|
                (f.is_a?(FakeFile) || f.is_a?(FakeDir) || f.is_a?(FakeSymlink)) &&
                  f.name.match(/\A(?!\.)/)
              end
            end.flatten.uniq
          when []
            parts = [] # end recursion
            dir.entries.flatten.uniq
          else
            directories_under(dir)
          end
        else
          Globber.expand(pattern).flat_map do |subpattern|
            dir.matches(Globber.regexp(subpattern, find_flags, gave_char_class))
          end
        end

      if parts.empty? # we're done recursing
        matches
      else
        matches.map { |entry| find_with_glob_recurser(entry, parts, find_flags, gave_char_class) }
      end
    end

    def directories_under(dir)
      children = dir.entries.select { |f| f.is_a? FakeDir }
      ([dir] + children + children.map { |c| directories_under(c) })
        .flatten.uniq
    end

    def assert_dir(dir)
      raise Errno::EEXIST, dir.name unless File.directory?(dir)
    end
  end
end
