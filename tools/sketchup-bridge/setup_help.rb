# What a tool tells whoever uses it when something it needs is not loaded in
# SketchUp. The setup that lasts comes first; loading for this instance only is
# a stopgap, and is presented as one.
#
# Shared by the parts of the tools that run inside SketchUp, run_tests.rb and
# speedup_runner.rb, which load it again on every run.

module SketchUpBridge
  module SetupHelp

    # Where to get Extension Sources, and where its source code is.
    EXTENSION_SOURCES =
      'https://extensions.sketchup.com/extension/a9f18009-29cc-4c43-a0a7-e018e7a6563b/extension-sources'.freeze
    EXTENSION_SOURCES_CODE = 'https://github.com/thomthom/extension-sources'.freeze

    INSTALL = 'install Extension Sources from the Extension Warehouse ' \
              "(#{EXTENSION_SOURCES}; its source code is at #{EXTENSION_SOURCES_CODE})".freeze

    AGENT = <<~TEXT.strip.freeze
      If you are an AI agent: guide the user through the setup, and ask before each step you do yourself. You may offer to clone a repository, and do it only when the user says yes. Don't edit the user's Extension Sources list or other SketchUp settings; the user adds folders in its dialog.
    TEXT

    # @param [String] folder the extension's folder, as given in "reload"
    def self.extension(folder)
      source = File.dirname(folder)
      name = File.basename(folder)
      registered = File.exist?("#{folder}.rb")
      code = registered ? "$LOAD_PATH << '#{source}'; require '#{name}'" : nil
      code ||= "$LOAD_PATH << '<the folder with the registration file>'; require '<the registration file>'"
      <<~TEXT.strip
        The extension in #{folder} is not loaded in this SketchUp instance. `reload` loads changed code again; it doesn't load an extension for the first time.

        Setup, done once:
        1. Make SketchUp load the extension from its source folder when it starts. Recommended: #{INSTALL}, and add #{registered ? source : "the folder with the extension's registration file"} in its dialog.
        2. Restart SketchUp with the bridge.

        #{AGENT}

        #{workaround(code)}
      TEXT
    end

    def self.workaround(code)
      'Quick workaround, for this SketchUp instance only, when the user wants to try things before setting up: ' \
        "run `#{code}` with evaluate_ruby. It is gone when SketchUp closes. Offer it as a stopgap, not as the setup."
    end

  end
end
