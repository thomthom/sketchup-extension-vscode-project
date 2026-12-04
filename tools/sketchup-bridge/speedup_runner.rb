# The part of the SpeedUp tools (mcp_server.rb) that runs inside SketchUp:
# `find_profile_tests`, `run_profile` and `run_benchmark`. They find, profile
# and benchmark the profile tests of SpeedUp (https://github.com/SketchUp/speedup),
# and `run_profile` also profiles code.
#
# mcp_server.rb `load`s this file through the bridge before every run, so
# changes to it take effect without restarting SketchUp. The result is written
# to $stdout as JSON, and everything else the run prints is captured, so that
# the JSON is the only output the bridge returns.

require 'json'
require 'stringio'

load File.join(__dir__, 'setup_help.rb')
load File.join(__dir__, 'extension_code.rb')
load File.join(__dir__, 'model_guard.rb')

module SketchUpBridge
  module SpeedUpRunner

    # The first version that profiles without opening its results window, and
    # returns the figures of a profile run and the times of a benchmark. Keep
    # it in sync with mcp_server.rb, whose tool descriptions give it.
    SPEEDUP_VERSION = '0.4.0'

    # Profile test files are found by this name, as SpeedUp finds them.
    PROFILE_TEST_FILES = 'PR_*.rb'

    # What to tell whoever uses the tools when SpeedUp or ruby-prof is not
    # loaded in SketchUp. See setup_help.rb.
    module Setup

      SPEEDUP = 'https://github.com/SketchUp/speedup'.freeze

      # SpeedUp's menu is in the Developer menu from SketchUp 2021.1.
      SETUP_MENU = 'SpeedUp > Setup in the Extensions > Developer menu (the Extensions menu before SketchUp ' \
                   '2021.1)'.freeze

      # @param [String] problem what is wrong with SpeedUp in this instance
      def self.speedup(problem)
        <<~TEXT.strip
          #{problem}

          Setup, done once:
          1. Get SpeedUp #{SPEEDUP_VERSION} or newer: clone #{SPEEDUP}.
          2. The clone has to be loaded when SketchUp starts. Recommended: #{SetupHelp::INSTALL}, and add the clone's `src` folder in its dialog.
          3. Restart SketchUp with the bridge.
          4. Choose #{SETUP_MENU}, which installs the ruby-prof that SpeedUp ships for that SketchUp version.

          #{SetupHelp::AGENT}

          #{SetupHelp.workaround("$LOAD_PATH << '<the clone>/src'; require 'speedup'")}
        TEXT
      end

      NOT_LOADED = 'SpeedUp is installed in this SketchUp instance, but not loaded. It may be turned off in ' \
                   'Extension Manager. Ask the user to turn it on, or to restart SketchUp with the bridge.'.freeze

      RUBY_PROF = 'ruby-prof is not loaded in this SketchUp instance, and run_profile needs it. SpeedUp ' \
                  "installs it: choose #{SETUP_MENU}. That item is greyed out while SpeedUp > Develop > Load " \
                  'ruby-prof is switched off, which has to be on. Or run `SpeedUp.setup` with evaluate_ruby, ' \
                  "which does the same and prints what it did. Setup copies files into SketchUp's gems " \
                  'folder, so ask the user first.'.freeze

      PROFILER = 'ruby-prof is loaded in this SketchUp instance, but SpeedUp did not load it, so SpeedUp ' \
                 "didn't load its profiler either. Ask the user to restart SketchUp with the bridge. SpeedUp " \
                 'then loads ruby-prof when it starts, if SpeedUp > Develop > Load ruby-prof is switched on.'.freeze

    end

    # @param [String] action "find", "profile" or "benchmark"
    # @param [Hash] options
    #   "folder" - absolute path of the folder with the profile tests.
    #   "tests" - profile test classes or tests: `PR_Foo`, `PR_Foo#profile_bar`
    #             or `PR_Foo#bar`, with or without their namespace. All of them
    #             when empty.
    #   "code" - Ruby code to profile, in place of profile tests.
    #   "reload" - absolute paths of files or folders to `load` first.
    #   "show_window" - show the results window, for a single profile run.
    #   "repeat" - how many times to run each benchmark.
    #   "discard_model_changes" - run even if the model has unsaved changes.
    #   "accept_switched_model" - run even if the model became the active one
    #                             outside the bridge.
    def self.run(action, options)
      output = StringIO.new
      stdout = $stdout
      stderr = $stderr
      $stdout = output
      $stderr = output
      begin
        result = case action
                 when 'find' then find(options)
                 when 'profile' then profile(options)
                 when 'benchmark' then benchmark(options)
                 else { error: "Unknown action: #{action}" }
                 end
      rescue StandardError, ScriptError => error
        result = { error: "#{error.class}: #{error.message}", backtrace: error.backtrace.first(10) }
      ensure
        $stdout = stdout
        $stderr = stderr
      end
      # A benchmark prints SpeedUp's table of the same times, once for every
      # repeat.
      result[:output] = action == 'benchmark' ? '' : limited(output.string)
      show_outcome(action, result)
      $stdout.write(JSON.generate(result))
      nil
    end

    # The bridge cuts its reply off at 50,000 characters, which would break
    # the JSON. So what a run printed, and the figures of a run, are kept well
    # below that.
    MAX_OUTPUT = 10_000

    # @param [String] text
    def self.limited(text)
      return text if text.length <= MAX_OUTPUT

      "#{text[0, MAX_OUTPUT]}\n... (#{text.length - MAX_OUTPUT} more characters)"
    end

    # Tells the user at SketchUp how it went, on the frame in the viewport.
    def self.show_outcome(action, result)
      # By its full name: a bare `Status` would also find one that another
      # extension defined at top level.
      return unless defined?(SketchUpBridge::Status)

      Status.outcome = result[:outcome] || not_done(action, result)
    rescue StandardError
      # The results matter more than telling the user about them.
      nil
    end

    # What the frame says when the run was refused or failed. The bridge
    # itself only sees code that returned, and would say it finished.
    def self.not_done(action, result)
      return "#{action == 'benchmark' ? 'Benchmarks' : 'Profile tests'} were not run" if result[:refused]

      case action
      when 'find' then 'Finding profile tests failed'
      when 'profile' then 'Profiling failed'
      when 'benchmark' then 'Benchmarking failed'
      else "Unknown action: #{action}"
      end
    end

    def self.find(options)
      error = check_speedup(ruby_prof: false)
      return { error: error } if error

      classes, load_errors = load_tests(options['folder'])
      return { error: load_errors } if classes.nil?

      found = classes.map do |klass|
        { name: klass.name, file: file_of(klass), tests: klass.tests.map(&:to_s) }
      end
      { classes: found, load_errors: load_errors, outcome: "Found #{count(found.size, 'profile test class', 'profile test classes')}" }
    end

    def self.profile(options)
      error = check_speedup(ruby_prof: true) || ExtensionCode.check(options['reload'] || [])
      return { error: error } if error
      return profile_code(options) if options['code']

      refusal = ModelGuard.refusal(Sketchup.active_model, options, 'Profile tests')
      return { refused: refusal } if refusal

      reloaded = ExtensionCode.reload(options['reload'] || [])
      targets, load_errors = targets(options)
      return { error: load_errors } if targets.nil?

      tests = targets.flat_map do |klass, method|
        (method ? [method] : klass.tests).map { |test| [klass, test] }
      end
      single = tests.size == 1
      show = options['show_window'] && single
      runs = tests.map { |klass, test| profile_test(klass, test, show, brief: !single) }
      ModelGuard.track(Sketchup.active_model)
      {
        runs: runs, ruby_prof: RubyProf::VERSION, reloaded_files: reloaded, load_errors: load_errors,
        window: show ? true : false, outcome: profiled(runs)
      }
    end

    # @param [Array<Hash>] runs
    def self.profiled(runs)
      failed = runs.count { |run| run[:error] }
      if runs.size == 1
        return failed.zero? ? "Profiled #{runs.first[:test]}" : "#{runs.first[:test]} failed"
      end

      outcome = "Profiled #{count(runs.size, 'test')}"
      failed.zero? ? outcome : "#{outcome}, #{failed} failed"
    end

    # Code runs at top level, like the code that evaluate_ruby runs, so it can
    # use the local variables of earlier calls, and it is no more guarded than
    # that code. Local variables that it creates stay inside the block.
    #
    # The code is made into a block before profiling starts, so that the
    # profile begins with the code itself, as when SpeedUp.profile is called
    # from the Ruby Console. Evaluated inside the block, it would begin with
    # this method and Binding#eval.
    def self.profile_code(options)
      reloaded = ExtensionCode.reload(options['reload'] || [])
      show = options['show_window'] ? true : false
      # Line 0, so that the code's own lines are numbered from 1.
      block = TOPLEVEL_BINDING.eval("proc {\n#{options['code']}\n}", '(bridge)', 0)
      run = SpeedUp.profile(show_results: show, &block)
      {
        runs: [{ test: nil }.merge(figures(run, brief: false))], ruby_prof: RubyProf::VERSION,
        reloaded_files: reloaded, window: show, outcome: 'Profiled code'
      }
    end

    # @param [Boolean] brief whether only the time and the hot spot are wanted
    def self.profile_test(klass, test, show, brief:)
      name = "#{klass.name}##{test}"
      run = klass.run(test, show_results: show)
      { test: name }.merge(figures(run, brief: brief))
    rescue StandardError, ScriptError => error
      { test: name, error: "#{error.class}: #{error.message}", backtrace: error.backtrace.first(10) }
    end

    # The figures of a profile run take about 5 KB, so that the reply would
    # be cut off after about ten runs. When there are several, the agent only
    # gets the time and the hot spot of each.
    #
    # @param [SpeedUp::ProfileRun] run
    # @param [Boolean] brief whether only the time and the hot spot are wanted
    def self.figures(run, brief:)
      figures = run.to_h
      summary = figures[:summary]
      return figures unless summary

      summary = if brief
                  {
                    measure_mode: summary[:measure_mode], total: summary[:total],
                    hot_path: summary[:hot_path].select { |row| row[:hot] }
                  }
                else
                  summary.merge(hot_path: shorter_hot_path(summary[:hot_path]))
                end
      figures.merge(summary: summary)
    end

    # How much of a long path to the hot spot is kept: the calls at its start,
    # and the calls that lead to the hot spot.
    HOT_PATH_START = 5
    HOT_PATH_END = 25

    # The path to the hot spot has a row for every call on the way, so deep
    # recursion makes it long. The calls in the middle are left out, and a row
    # says how many.
    #
    # @param [Array<Hash>] rows the hot path, and what the hot spot calls
    def self.shorter_hot_path(rows)
      hot = rows.find { |row| row[:hot] }
      return rows unless hot

      skipped = hot[:depth] + 1 - HOT_PATH_START - HOT_PATH_END
      return rows if skipped <= 0

      start = rows.select { |row| row[:depth] < HOT_PATH_START }
      rest = rows.select { |row| row[:depth] >= HOT_PATH_START + skipped }
      rest = rest.map { |row| row.merge(depth: row[:depth] - skipped + 1) }
      start + [{ skipped: skipped, depth: HOT_PATH_START }] + rest
    end

    def self.benchmark(options)
      error = check_speedup(ruby_prof: false) || ExtensionCode.check(options['reload'] || [])
      return { error: error } if error

      refusal = ModelGuard.refusal(Sketchup.active_model, options, 'Benchmarks')
      return { refused: refusal } if refusal

      reloaded = ExtensionCode.reload(options['reload'] || [])
      targets, load_errors = targets(options)
      return { error: load_errors } if targets.nil?

      single = targets.find { |_klass, method| method }
      if single
        return { error: "#{single[0].name}##{single[1]} is a single test. Benchmarks run every test of a " \
                        'profile test class, so give the class name alone.' }
      end

      repeat = [options['repeat'].to_i, 1].max
      results = targets.map { |klass, _method| benchmark_class(klass, repeat) }
      ModelGuard.track(Sketchup.active_model)
      outcome = "Benchmarked #{count(results.size, 'profile test class', 'profile test classes')}"
      failed = results.count { |result| result[:error] }
      outcome += ", #{failed} failed" unless failed.zero?
      {
        benchmarks: results, repeat: repeat, reloaded_files: reloaded, load_errors: load_errors,
        outcome: outcome
      }
    end

    # @return [Hash] The class's `name`, and each test's `seconds`, one for
    #   every time the tests ran, with the `group` and `variant` that the test
    #   was marked with by SpeedUp's `compare`.
    def self.benchmark_class(klass, repeat)
      times = Hash.new { |hash, test| hash[test] = [] }
      repeat.times do
        # To the microsecond, which keeps the reply short with many repeats.
        klass.benchmark.each { |test, seconds| times[test] << seconds.round(6) }
      end
      tests = times.map do |test, seconds|
        # Read after the benchmark, which loads the test file again.
        comparison = klass.respond_to?(:comparison) ? klass.comparison(test) : nil
        { test: test.to_s, seconds: seconds }.merge(comparison || {})
      end
      { name: klass.name, tests: tests }
    rescue StandardError, ScriptError => error
      { name: klass.name, error: "#{error.class}: #{error.message}", backtrace: error.backtrace.first(10) }
    end

    # @return [String, nil] what is missing and how to set it up, or nil
    def self.check_speedup(ruby_prof:)
      unless defined?(::SpeedUp::EXTENSION)
        return Setup.speedup('SpeedUp is not installed in this SketchUp instance, and the SpeedUp tools need it.')
      end

      version = ::SpeedUp::EXTENSION[:version].to_s
      if Gem::Version.new(version) < Gem::Version.new(SPEEDUP_VERSION)
        return Setup.speedup("This SketchUp instance has SpeedUp #{version}, and the SpeedUp tools need " \
                             "#{SPEEDUP_VERSION} or newer.")
      end
      return Setup::NOT_LOADED unless defined?(::SpeedUp::ProfileTest)
      return nil unless ruby_prof
      return Setup::RUBY_PROF unless defined?(::RubyProf)
      # SpeedUp loads its profiler only when it has loaded ruby-prof itself.
      return Setup::PROFILER unless ::SpeedUp.respond_to?(:profile)

      nil
    end

    # Loads the profile test files in a folder and its subfolders again, so
    # that changes to them take effect.
    #
    # @param [String] folder
    # @return [Array] The profile test classes defined in the files, and the
    #   files that failed to load, each with its error. In place of the
    #   classes, nil when there is no such folder or nothing was found, with
    #   why.
    def self.load_tests(folder)
      return [nil, "No such folder: #{folder}"] unless File.directory?(folder.to_s)

      files = Dir.glob(File.join(folder, '**', PROFILE_TEST_FILES)).sort
      return [nil, "No #{PROFILE_TEST_FILES} files in #{folder}"] if files.empty?

      load_errors = []
      verbose = $VERBOSE
      $VERBOSE = nil # Silence warnings about redefined methods and constants.
      begin
        files.each do |file|
          begin
            load(file)
          rescue StandardError, ScriptError => error
            load_errors << { file: file, error: "#{error.class}: #{error.message}" }
          end
        end
      ensure
        $VERBOSE = verbose
      end

      loaded = files.map { |file| ExtensionCode.comparable(file) }
      classes = ObjectSpace.each_object(Class).select do |klass|
        klass < ::SpeedUp::ProfileTest && klass.name && !klass.tests.empty? &&
          loaded.include?(ExtensionCode.comparable(file_of(klass).to_s))
      end
      [classes.sort_by(&:name), load_errors]
    end

    # Tests that the class inherits may be defined in another file, so one of
    # its own comes first.
    #
    # @return [String, nil] The file that defines the class's profile tests.
    def self.file_of(klass)
      own = klass.tests & klass.public_instance_methods(false)
      test = own.first || klass.tests.first
      test && klass.instance_method(test).source_location&.first
    end

    # The classes and tests that options["tests"] names, or every class in the
    # folder when it names none.
    #
    # @return [Array] Each class with the test that was named, or nil for all
    #   of its tests, and the files that failed to load. In place of the
    #   classes, nil when a name matches nothing, with why.
    def self.targets(options)
      classes, load_errors = load_tests(options['folder'])
      return [nil, load_errors] if classes.nil?

      names = options['tests'] || []
      return [classes.map { |klass| [klass, nil] }, load_errors] if names.empty?

      targets = []
      names.each do |name|
        target = resolve(classes, name)
        return [nil, with_load_errors(target, load_errors)] if target.is_a?(String)

        targets << target
      end
      [targets, load_errors]
    end

    # A class that matches nothing may be in a file that failed to load.
    #
    # @param [String] message
    # @param [Array<Hash>] load_errors
    def self.with_load_errors(message, load_errors)
      return message if load_errors.empty?

      errors = load_errors.map { |error| "#{error[:file]}: #{error[:error]}" }
      "#{message}\n\nThese files failed to load:\n#{errors.join("\n")}"
    end

    # @return [Array, String] The class and the test, or nil for all of its
    #   tests. Why it matches nothing, in place of them.
    def self.resolve(classes, name)
      class_name, test_name = name.split('#', 2)
      matches = classes.select { |klass| klass.name == class_name || klass.name.end_with?("::#{class_name}") }
      available = "The profile test classes are: #{classes.map(&:name).join(', ')}."
      return "No profile test class is named #{class_name}. #{available}" if matches.empty?
      return "Several profile test classes are named #{class_name}. #{available}" if matches.size > 1

      klass = matches.first
      return [klass, nil] if test_name.nil? || test_name.empty?

      test = test_name.start_with?('profile_') ? test_name : "profile_#{test_name}"
      return [klass, test.to_sym] if klass.tests.include?(test.to_sym)

      "#{klass.name} has no test named #{test_name}. Its tests are: #{klass.tests.join(', ')}."
    end

    # @param [Integer] number
    # @param [String] noun
    # @param [String] plural
    def self.count(number, noun, plural = "#{noun}s")
      "#{number} #{number == 1 ? noun : plural}"
    end

  end
end
