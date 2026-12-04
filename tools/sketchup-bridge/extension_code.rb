# Loads an extension's code again before a tool runs tests or profiles, so
# that they run against the latest source.
#
# Shared by the parts of the tools that run inside SketchUp, run_tests.rb and
# speedup_runner.rb, which load it again on every run.

module SketchUpBridge
  module ExtensionCode

    # The code to reload has to be loaded already. It doesn't matter how it got
    # loaded, so this looks at what Ruby has loaded and not at any particular
    # way of loading extensions.
    #
    # @param [Array<String>] paths absolute paths of files or folders
    # @return [String, nil] what is wrong and how to set it up, or nil
    def self.check(paths)
      missing = paths.find { |path| !File.exist?(path) }
      return "No such file or folder to reload: #{missing}" if missing

      loaded = $LOADED_FEATURES.map { |file| comparable(file) }
      folders = paths.map { |path| File.directory?(path) ? path : File.dirname(path) }
      unloaded = folders.find do |folder|
        prefix = "#{comparable(folder)}/"
        loaded.none? { |file| file.start_with?(prefix) }
      end
      unloaded && SetupHelp.extension(unloaded)
    end

    # File systems on Windows and macOS don't tell upper case from lower case.
    def self.comparable(path)
      File.expand_path(path).downcase
    end

    # Folders are searched recursively for .rb files.
    #
    # @param [Array<String>] paths absolute paths of files or folders
    # @return [Integer] how many files were loaded
    def self.reload(paths)
      files = paths.flat_map do |path|
        File.directory?(path) ? Dir.glob(File.join(path, '**', '*.rb')).sort : [path]
      end
      verbose = $VERBOSE
      $VERBOSE = nil # Silence warnings about redefined methods and constants.
      files.each { |file| load(file) }
      files.size
    ensure
      $VERBOSE = verbose
    end

  end
end
